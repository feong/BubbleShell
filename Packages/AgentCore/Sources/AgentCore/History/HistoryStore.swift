import Foundation

/// 运行历史，存在本机的一个 SQLite 文件里，重启后还在。只有当前用户能读，不会发往任何地方。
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
        try database.run("PRAGMA foreign_keys = ON")
        try database.run("""
        CREATE TABLE IF NOT EXISTS runs (
            id INTEGER PRIMARY KEY AUTOINCREMENT, date REAL NOT NULL, script TEXT NOT NULL, origin TEXT NOT NULL,
            person TEXT, arguments TEXT NOT NULL, output TEXT, outcome TEXT NOT NULL, duration REAL
        )
        """)
        try database.run("CREATE INDEX IF NOT EXISTS runs_script ON runs (script, id)")
        try database.run("""
        CREATE TABLE IF NOT EXISTS messages (
            id INTEGER PRIMARY KEY AUTOINCREMENT, run INTEGER NOT NULL REFERENCES runs (id) ON DELETE CASCADE,
            date REAL NOT NULL, direction TEXT NOT NULL, person TEXT NOT NULL, text TEXT NOT NULL, problem TEXT
        )
        """)
        try database.run("CREATE INDEX IF NOT EXISTS messages_run ON messages (run)")
        try database.run("""
        CREATE TABLE IF NOT EXISTS events (
            id INTEGER PRIMARY KEY AUTOINCREMENT, date REAL NOT NULL, kind TEXT NOT NULL, person TEXT, text TEXT NOT NULL
        )
        """)
        // 上次退出时还在跑的，不会再有结果了。
        try database.run("UPDATE runs SET outcome = 'stopped' WHERE outcome IN ('running', 'waiting')")
        return database
    }

    /// 有新内容或内容变化时调用。
    public func setObserver(_ observer: (@Sendable () -> Void)?) { self.observer = observer }

    // MARK: 运行

    /// 记下一次运行，返回它的编号。
    @discardableResult
    public func begin(
        _ script: String, origin: RunRecord.Origin, person: String? = nil, arguments: String = "",
        outcome: RunRecord.Outcome = .running, output: String? = nil, date: Date = Date()
    ) -> Int64 {
        change(or: 0) { database in
            try database.run(
                "INSERT INTO runs (date, script, origin, person, arguments, outcome, output) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
                [
                    .real(date.timeIntervalSince1970), .text(script), .text(origin.rawValue), SQLiteValue(person),
                    .text(arguments), .text(outcome.rawValue), SQLiteValue(output)
                ]
            )
            return database.lastInsertedRowID
        }
    }

    /// 问完了、真正开始运行。这时才知道完整的参数。
    public func start(_ run: Int64, arguments: String) {
        change(or: ()) { database in
            try database.run("UPDATE runs SET arguments = ?2, outcome = 'running' WHERE id = ?1", [.integer(run), .text(arguments)])
        }
    }

    public func finish(_ run: Int64, output: String?, outcome: RunRecord.Outcome, duration: TimeInterval? = nil) {
        change(or: ()) { database in
            try database.run(
                "UPDATE runs SET output = ?2, outcome = ?3, duration = ?4 WHERE id = ?1",
                [.integer(run), SQLiteValue(output), .text(outcome.rawValue), SQLiteValue(duration)]
            )
        }
    }

    public func runs(of script: String, limit: Int = 100) -> [RunRecord] {
        selectRuns("WHERE script = ?1 ORDER BY id DESC LIMIT ?2", [.text(script), .integer(Int64(limit))])
    }

    /// 每个脚本最近的一次运行。
    public func latestRuns() -> [String: RunRecord] {
        let latest = selectRuns("WHERE id IN (SELECT MAX(id) FROM runs GROUP BY script)", [])
        return Dictionary(latest.map { ($0.script, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public func rename(_ script: String, to name: String) {
        change(or: ()) { try $0.run("UPDATE runs SET script = ?2 WHERE script = ?1", [.text(script), .text(name)]) }
    }

    private func selectRuns(_ filter: String, _ values: [SQLiteValue]) -> [RunRecord] {
        read("SELECT id, date, script, origin, person, arguments, output, outcome, duration FROM runs \(filter)", values) { row in
            RunRecord(
                id: row.integer(0),
                date: Date(timeIntervalSince1970: row.real(1) ?? 0),
                script: row.text(2) ?? "",
                origin: row.text(3).flatMap(RunRecord.Origin.init(rawValue:)) ?? .manual,
                person: row.text(4),
                arguments: row.text(5) ?? "",
                output: row.text(6),
                outcome: row.text(7).flatMap(RunRecord.Outcome.init(rawValue:)) ?? .stopped,
                duration: row.real(8)
            )
        }
    }

    // MARK: 运行期间的消息

    public func note(
        _ direction: RunMessage.Direction, _ text: String, person: String, in run: Int64, problem: String? = nil, date: Date = Date()
    ) {
        change(or: ()) { database in
            try database.run(
                "INSERT INTO messages (run, date, direction, person, text, problem) VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
                [
                    .integer(run), .real(date.timeIntervalSince1970), .text(direction.rawValue), .text(person), .text(text), SQLiteValue(problem)
                ]
            )
        }
    }

    /// 记下脚本这边发的一条，发出去了、没发出去，还是因为免打扰没有发。
    public func note(sent text: String, _ receipt: SendReceipt, person: String, in run: Int64) {
        note(receipt.status == .muted ? .muted : .sent, text, person: person, in: run, problem: receipt.problem)
    }

    public func messages(in run: Int64) -> [RunMessage] {
        read("SELECT id, date, direction, person, text, problem FROM messages WHERE run = ?1 ORDER BY id", [.integer(run)]) { row in
            RunMessage(
                id: row.integer(0),
                date: Date(timeIntervalSince1970: row.real(1) ?? 0),
                direction: row.text(2).flatMap(RunMessage.Direction.init(rawValue:)) ?? .sent,
                person: row.text(3) ?? "",
                text: row.text(4) ?? "",
                problem: row.text(5)
            )
        }
    }

    // MARK: 其他事

    public func log(_ kind: AppEvent.Kind, _ text: String, person: String? = nil, date: Date = Date()) {
        change(or: ()) { database in
            try database.run(
                "INSERT INTO events (date, kind, person, text) VALUES (?1, ?2, ?3, ?4)",
                [.real(date.timeIntervalSince1970), .text(kind.rawValue), SQLiteValue(person), .text(text)]
            )
        }
    }

    public func events(_ kinds: [AppEvent.Kind] = AppEvent.Kind.allCases, limit: Int = 100) -> [AppEvent] {
        let marks = kinds.map { _ in "?" }.joined(separator: ", ")
        return read(
            "SELECT id, date, kind, person, text FROM events WHERE kind IN (\(marks)) ORDER BY id DESC LIMIT ?",
            kinds.map { .text($0.rawValue) } + [.integer(Int64(limit))]
        ) { row in
            AppEvent(
                id: row.integer(0),
                date: Date(timeIntervalSince1970: row.real(1) ?? 0),
                kind: row.text(2).flatMap(AppEvent.Kind.init(rawValue:)) ?? .error,
                person: row.text(3),
                text: row.text(4) ?? ""
            )
        }
    }

    // MARK: 清理

    public func clear(runsOf script: String) {
        change(or: ()) { database in
            try database.run("DELETE FROM runs WHERE script = ?1", [.text(script)])
            try database.run("VACUUM")
        }
    }

    public func clearEvents() { change(or: ()) { try $0.run("DELETE FROM events") } }

    /// 全部删掉，并把文件缩小。
    public func clear() {
        change(or: ()) { database in
            try database.run("DELETE FROM runs")
            try database.run("DELETE FROM events")
            try database.run("VACUUM")
        }
    }

    /// 删掉过期的，再把总大小控制在上限以内。days 为 0 表示不按时间删。
    public func prune(keepingDays days: Int, now: Date = Date()) {
        change(or: ()) { database in
            if days > 0 {
                let cutoff = SQLiteValue.real(now.addingTimeInterval(-TimeInterval(days) * 86400).timeIntervalSince1970)
                try database.run("DELETE FROM runs WHERE date < ?1", [cutoff])
                try database.run("DELETE FROM events WHERE date < ?1", [cutoff])
            }
            while try Self.usedBytes(database) > maximumBytes, try database.integer("SELECT COUNT(*) FROM runs") > 0 {
                try database.run("DELETE FROM runs WHERE id IN (SELECT id FROM runs ORDER BY id ASC LIMIT 100)")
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

    private func read<Value>(_ sql: String, _ values: [SQLiteValue], _ row: (SQLiteRow) -> Value) -> [Value] {
        guard let database else { return [] }
        do {
            return try database.all(sql, values, row)
        } catch {
            problem = "历史读不出来：\(error.localizedDescription)"
            return []
        }
    }
}
