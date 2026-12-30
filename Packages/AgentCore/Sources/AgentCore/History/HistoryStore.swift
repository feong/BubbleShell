import Foundation

/// 历史记录，存在本机的一个 SQLite 文件里，重启后还在。只有当前用户能读，不会发往任何地方。
public actor HistoryStore {
    private let database: SQLiteDatabase?
    /// 超过这个大小就从最旧的开始删，不管有没有到保留期限。
    private let maximumBytes: Int64
    private var observer: (@Sendable () -> Void)?
    /// 最近一次读写失败的原因，nil 表示正常。
    public private(set) var problem: String?

    /// file 为 nil 时只存在内存里，测试用。
    public init(file: URL?, maximumBytes: Int64 = 200_000_000) {
        self.maximumBytes = maximumBytes
        do {
            database = try Self.open(file?.path ?? ":memory:")
        } catch {
            database = try? Self.open(":memory:")
            problem = "打不开历史文件，这次的记录在退出后不会保留：\(error.localizedDescription)"
        }
    }

    private static func open(_ path: String) throws -> SQLiteDatabase {
        let manager = FileManager.default
        if path != ":memory:", !manager.fileExists(atPath: path) {
            manager.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let database = try SQLiteDatabase(path: path, mode: .readWrite)
        // 删掉的内容用 0 覆盖，不留在文件里。
        try database.run("PRAGMA secure_delete = ON")
        try database.run("""
        CREATE TABLE IF NOT EXISTS entries (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            date REAL NOT NULL,
            kind TEXT NOT NULL,
            peer TEXT,
            text TEXT NOT NULL,
            detail TEXT,
            outcome TEXT NOT NULL,
            duration REAL
        )
        """)
        try database.run("CREATE INDEX IF NOT EXISTS entries_date ON entries (date)")
        // 上次退出时还在跑的，不会再有结果了。
        try database.run("UPDATE entries SET outcome = 'stopped' WHERE outcome = 'running'")
        return database
    }

    /// 有新内容或内容变化时调用。
    public func setObserver(_ observer: (@Sendable () -> Void)?) { self.observer = observer }

    // MARK: 写

    /// 记一条，返回它的编号。结果要等一会儿才有的，先记成 running，再用 finish 补上。
    @discardableResult
    public func record(
        _ kind: HistoryEntry.Kind, peer: String? = nil, _ text: String, detail: String? = nil,
        outcome: HistoryEntry.Outcome = .noted, duration: TimeInterval? = nil, date: Date = Date()
    ) -> Int64 {
        change(or: 0) { database in
            try database.run(
                "INSERT INTO entries (date, kind, peer, text, detail, outcome, duration) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
                [
                    .real(date.timeIntervalSince1970), .text(kind.rawValue), SQLiteValue(peer), .text(text),
                    SQLiteValue(detail), .text(outcome.rawValue), SQLiteValue(duration)
                ]
            )
            return database.lastInsertedRowID
        }
    }

    public func finish(_ id: Int64, detail: String?, outcome: HistoryEntry.Outcome, duration: TimeInterval? = nil) {
        change(or: ()) { database in
            try database.run(
                "UPDATE entries SET detail = ?2, outcome = ?3, duration = ?4 WHERE id = ?1",
                [.integer(id), SQLiteValue(detail), .text(outcome.rawValue), SQLiteValue(duration)]
            )
        }
    }

    public func delete(_ id: Int64) {
        change(or: ()) { try $0.run("DELETE FROM entries WHERE id = ?1", [.integer(id)]) }
    }

    /// 全部删掉，并把文件缩小。
    public func clear() {
        change(or: ()) { database in
            try database.run("DELETE FROM entries")
            try database.run("VACUUM")
        }
    }

    /// 删掉过期的，再把总大小控制在上限以内。days 为 0 表示不按时间删。
    public func prune(keepingDays days: Int, now: Date = Date()) {
        change(or: ()) { database in
            if days > 0 {
                let cutoff = now.addingTimeInterval(-TimeInterval(days) * 86400).timeIntervalSince1970
                try database.run("DELETE FROM entries WHERE date < ?1", [.real(cutoff)])
            }
            while try Self.usedBytes(database) > maximumBytes, try database.integer("SELECT COUNT(*) FROM entries") > 0 {
                try database.run("DELETE FROM entries WHERE id IN (SELECT id FROM entries ORDER BY id ASC LIMIT 200)")
            }
        }
    }

    private static func usedBytes(_ database: SQLiteDatabase) throws -> Int64 {
        let pages = try database.integer("PRAGMA page_count") - database.integer("PRAGMA freelist_count")
        return try pages * database.integer("PRAGMA page_size")
    }

    private func change<Output>(or fallback: Output, _ body: (SQLiteDatabase) throws -> Output) -> Output {
        guard let database else { return fallback }
        do {
            let output = try body(database)
            observer?()
            return output
        } catch {
            problem = "历史没能保存：\(error.localizedDescription)"
            return fallback
        }
    }

    // MARK: 读

    /// 从新到旧。翻页时把上一页最后一条的编号传给 before。
    public func entries(
        in category: HistoryCategory = .all, matching search: String = "", before id: Int64? = nil, limit: Int = 100
    ) -> [HistoryEntry] {
        guard let database else { return [] }
        var conditions: [String] = []
        var values: [SQLiteValue] = []
        if category != .all {
            values += category.kinds.map { .text($0.rawValue) }
            conditions.append("kind IN (\(category.kinds.map { _ in "?" }.joined(separator: ", ")))")
        }
        if let id {
            values.append(.integer(id))
            conditions.append("id < ?")
        }
        // 每个词都要出现，在哪一栏都行。
        for word in search.split(whereSeparator: \.isWhitespace) {
            let pattern = "%" + Self.escapeForLike(String(word)) + "%"
            values += [.text(pattern), .text(pattern), .text(pattern)]
            conditions.append("(text LIKE ? ESCAPE '\\' OR detail LIKE ? ESCAPE '\\' OR peer LIKE ? ESCAPE '\\')")
        }
        values.append(.integer(Int64(limit)))
        let filter = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        do {
            return try database.all(
                "SELECT id, date, kind, peer, text, detail, outcome, duration FROM entries \(filter) ORDER BY id DESC LIMIT ?", values
            ) { row in
                HistoryEntry(
                    id: row.integer(0),
                    date: Date(timeIntervalSince1970: row.real(1) ?? 0),
                    kind: row.text(2).flatMap(HistoryEntry.Kind.init(rawValue:)) ?? .info,
                    peer: row.text(3),
                    text: row.text(4) ?? "",
                    detail: row.text(5),
                    outcome: row.text(6).flatMap(HistoryEntry.Outcome.init(rawValue:)) ?? .noted,
                    duration: row.real(7)
                )
            }
        } catch {
            problem = "历史读不出来：\(error.localizedDescription)"
            return []
        }
    }

    /// 搜索里的 % 和 _ 就是普通字符。
    static func escapeForLike(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
