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
        try createMessages(in: database)
        try database.run("""
        CREATE TABLE IF NOT EXISTS events (
            id INTEGER PRIMARY KEY AUTOINCREMENT, date REAL NOT NULL, kind TEXT NOT NULL, person TEXT, text TEXT NOT NULL
        )
        """)
        try database.run("""
        CREATE TABLE IF NOT EXISTS edits (
            id INTEGER PRIMARY KEY AUTOINCREMENT, date REAL NOT NULL, script TEXT NOT NULL, author TEXT NOT NULL, previous TEXT
        )
        """)
        // 上次退出时还在跑的，不会再有结果了。
        try database.run("UPDATE runs SET outcome = 'stopped' WHERE outcome IN ('running', 'waiting')")
        return database
    }

    private static func createMessages(in database: SQLiteDatabase) throws {
        // 0.2.0 的消息都属于某次运行，也没有记是和谁的对话。
        let isOld = try database.integer("""
        SELECT EXISTS (SELECT 1 FROM pragma_table_info('messages')) AND NOT EXISTS (SELECT 1 FROM pragma_table_info('messages') WHERE name = 'contact')
        """) == 1
        try database.run("BEGIN IMMEDIATE")
        do {
            if isOld { try database.run("ALTER TABLE messages RENAME TO old_messages") }
            try database.run("""
            CREATE TABLE IF NOT EXISTS messages (
                id INTEGER PRIMARY KEY AUTOINCREMENT, run INTEGER REFERENCES runs (id) ON DELETE CASCADE,
                date REAL NOT NULL, direction TEXT NOT NULL, contact TEXT, person TEXT NOT NULL, text TEXT NOT NULL, via TEXT, problem TEXT,
                guid TEXT, reactions TEXT
            )
            """)
            if isOld {
                try database.run("""
                INSERT INTO messages (id, run, date, direction, person, text, problem)
                SELECT id, run, date, direction, person, text, problem FROM old_messages ORDER BY id
                """)
                try database.run("DROP TABLE old_messages")
            }
            // 0.7.0 和更早的没有记消息在"信息"里的编号，也没有记表情。
            let columns = Set(try database.all("SELECT name FROM pragma_table_info('messages')") { $0.text(0) ?? "" })
            for column in ["guid", "reactions"] where !columns.contains(column) {
                try database.run("ALTER TABLE messages ADD COLUMN \(column) TEXT")
            }
            try database.run("CREATE INDEX IF NOT EXISTS messages_guid ON messages (guid COLLATE NOCASE)")
            try database.run("CREATE INDEX IF NOT EXISTS messages_run ON messages (run)")
            try database.run("CREATE INDEX IF NOT EXISTS messages_contact ON messages (contact, id)")
            try database.run("COMMIT")
        } catch {
            try? database.run("ROLLBACK")
            throw error
        }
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
        change(or: ()) { database in
            try database.run("UPDATE runs SET script = ?2 WHERE script = ?1", [.text(script), .text(name)])
            try database.run("UPDATE edits SET script = ?2 WHERE script = ?1", [.text(script), .text(name)])
        }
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

    // MARK: 消息

    /// 记下一条，返回它的编号。
    @discardableResult
    public func note(
        _ direction: ChatMessage.Direction, _ text: String, with peer: Peer, in run: Int64? = nil, via: String? = nil, problem: String? = nil,
        guid: String? = nil, date: Date = Date()
    ) -> Int64 {
        change(or: 0) { database in
            try database.run(
                "INSERT INTO messages (run, date, direction, contact, person, text, via, problem, guid) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
                [
                    SQLiteValue(run), .real(date.timeIntervalSince1970), .text(direction.rawValue), SQLiteValue(peer.id), .text(peer.name),
                    .text(text), SQLiteValue(via), SQLiteValue(problem), SQLiteValue(guid)
                ]
            )
            return database.lastInsertedRowID
        }
    }

    /// 收到时先记下，弄清楚它触发了哪次运行、或者是在回答哪次运行以后，再归到那里。
    public func assign(_ message: Int64, to run: Int64?, as direction: ChatMessage.Direction = .received) {
        change(or: ()) { database in
            try database.run(
                "UPDATE messages SET run = ?2, direction = ?3 WHERE id = ?1", [.integer(message), SQLiteValue(run), .text(direction.rawValue)]
            )
        }
    }

    /// 没发出去，或者没有处理。
    public func fail(_ message: Int64, _ problem: String) {
        change(or: ()) { try $0.run("UPDATE messages SET problem = ?2 WHERE id = ?1", [.integer(message), .text(problem)]) }
    }

    /// 以前的消息只记了称呼，按称呼归到现在的联系人名下。
    public func adopt(_ contacts: [Contact]) {
        change(or: ()) { database in
            for contact in contacts {
                try database.run(
                    "UPDATE messages SET contact = ?1 WHERE contact IS NULL AND person = ?2", [.text(contact.id.uuidString), .text(contact.name)]
                )
            }
        }
    }

    public func messages(in run: Int64) -> [ChatMessage] { selectMessages("WHERE run = ?1 ORDER BY id", [.integer(run)]) }

    private func selectMessages(_ filter: String, _ values: [SQLiteValue]) -> [ChatMessage] {
        read("SELECT id, run, date, direction, contact, person, text, via, problem, guid, reactions FROM messages \(filter)", values) { row in
            ChatMessage(
                id: row.integer(0),
                run: row.optionalInteger(1),
                date: Date(timeIntervalSince1970: row.real(2) ?? 0),
                direction: row.text(3).flatMap(ChatMessage.Direction.init(rawValue:)) ?? .sent,
                peer: Peer(id: row.text(4), name: row.text(5) ?? ""),
                text: row.text(6) ?? "",
                via: row.text(7),
                problem: row.text(8),
                guid: row.text(9).flatMap { $0.isEmpty ? nil : $0 },
                reactions: row.text(10).flatMap { try? JSONDecoder().decode([Reaction].self, from: Data($0.utf8)) } ?? []
            )
        }
    }

    // MARK: 表情

    /// 发出去以后知道了它在"信息"里的编号。
    public func identify(_ message: Int64, as guid: String) { identify([message: guid]) }

    /// 一起记下好几条的编号。lost 是在"信息"里找不到的，以后不用再找了。
    public func identify(_ found: [Int64: String], lost: [Int64] = []) {
        let guids = found.merging(lost.map { ($0, "") }) { first, _ in first }
        update(guids.map { ("guid", .text($0.value), $0.key) })
    }

    /// 真的在"信息"里来往过，但还不知道编号的，旧的在前。没发出去的、在 Mac 上回答的、点赞回答的都不算。
    public func unidentified(limit: Int = 5000) -> [ChatMessage] {
        selectMessages("""
        WHERE guid IS NULL AND contact IS NOT NULL AND (
            direction IN ('received', 'answer') AND via IS NULL OR direction IN ('sent', 'question') AND problem IS NULL
        ) ORDER BY id DESC LIMIT ?1
        """, [.integer(Int64(limit))]).reversed()
    }

    /// 从 date 起，已经知道的编号。
    public func guids(since date: Date) -> Set<String> {
        Set(read("SELECT guid FROM messages WHERE guid IS NOT NULL AND date >= ?1", [.real(date.timeIntervalSince1970)]) { $0.text(0) ?? "" })
    }

    public func message(as guid: String) -> ChatMessage? {
        guard !guid.isEmpty else { return nil }
        return selectMessages("WHERE guid = ?1 COLLATE NOCASE ORDER BY id DESC LIMIT 1", [.text(guid)]).first
    }

    /// 已经有表情的。app 没开着时可能被取消了，打开后要再看一遍。
    public func reacted() -> [ChatMessage] { selectMessages("WHERE reactions IS NOT NULL", []) }

    public func setReactions(_ reactions: [Int64: [Reaction]]) {
        update(reactions.map { message, all in
            let stored = all.isEmpty ? nil : (try? JSONEncoder().encode(all)).map { String(decoding: $0, as: UTF8.self) }
            return ("reactions", SQLiteValue(stored), message)
        })
    }

    /// 放在一个事务里，几千条也只写一次盘、只通知一次界面。
    private func update(_ changes: [(column: String, value: SQLiteValue, message: Int64)]) {
        guard !changes.isEmpty else { return }
        change(or: ()) { database in
            try database.run("BEGIN IMMEDIATE")
            do {
                for change in changes {
                    try database.run("UPDATE messages SET \(change.column) = ?2 WHERE id = ?1", [.integer(change.message), change.value])
                }
                try database.run("COMMIT")
            } catch {
                try? database.run("ROLLBACK")
                throw error
            }
        }
    }

    /// 最早的一条消息是什么时候的。
    public func firstMessageDate() -> Date? {
        read("SELECT MIN(date) FROM messages", []) { $0.real(0) }.first.flatMap { $0 }.map(Date.init(timeIntervalSince1970:))
    }

    // MARK: 对话

    /// 每个对话最近的一条，新的在前。search 不为空时，只看正文里有它的。
    public func latestMessages(containing search: String = "") -> [ChatMessage] {
        selectMessages(
            "WHERE id IN (SELECT MAX(id) FROM messages WHERE contact IS NOT NULL AND \(Self.contains) GROUP BY contact) ORDER BY id DESC",
            [.text(search)]
        )
    }

    /// 和一个人的对话，旧的在前，只取最近的 limit 条消息。脚本的运行插在触发它的那条后面；自动运行的，插在它发的第一条前面。
    public func chat(with peer: String, containing search: String = "", limit: Int = 100) -> [ChatEntry] {
        let messages = selectMessages(
            "WHERE contact = ?2 AND \(Self.contains) ORDER BY id DESC LIMIT ?3", [.text(search), .text(peer), .integer(Int64(limit))]
        ).reversed()
        let numbers = Set(messages.compactMap(\.run)).map(String.init).joined(separator: ", ")
        var runs = Dictionary(uniqueKeysWithValues: selectRuns("WHERE id IN (\(numbers))", []).map { ($0.id, $0) })
        var entries: [ChatEntry] = []
        for message in messages {
            let run = message.run.flatMap { runs.removeValue(forKey: $0) }.map(ChatEntry.run)
            let pair: [ChatEntry?] = message.direction == .received ? [.message(message), run] : [run, .message(message)]
            entries += pair.compactMap { $0 }
        }
        return entries
    }

    /// 只删消息，脚本的运行记录还在。
    public func clear(chatWith peer: String) {
        change(or: ()) { database in
            try database.run("DELETE FROM messages WHERE contact = ?1", [.text(peer)])
            try database.run("VACUUM")
        }
    }

    /// 正文里有没有第一个参数，不分大小写。空的什么都算有。
    private static let contains = "(?1 = '' OR instr(lower(text), lower(?1)) > 0)"

    // MARK: AI 改过的脚本

    /// 记下 AI 改了哪个脚本，连同改之前的内容。previous 为 nil 表示是新建的。
    public func noteEdit(of script: String, by author: String, previous: String?, date: Date = Date()) {
        change(or: ()) { database in
            try database.run(
                "INSERT INTO edits (date, script, author, previous) VALUES (?1, ?2, ?3, ?4)",
                [.real(date.timeIntervalSince1970), .text(script), .text(author), SQLiteValue(previous)]
            )
            try database.run(
                "DELETE FROM edits WHERE script = ?1 AND id NOT IN (SELECT id FROM edits WHERE script = ?1 ORDER BY id DESC LIMIT \(Self.maximumEdits))",
                [.text(script)]
            )
        }
    }

    /// 最近的在前。script 为 nil 时是所有脚本的。
    public func edits(of script: String? = nil, limit: Int = 100) -> [ScriptEdit] {
        read(
            "SELECT id, date, script, author, previous IS NULL FROM edits WHERE ?1 IS NULL OR script = ?1 ORDER BY id DESC LIMIT ?2",
            [SQLiteValue(script), .integer(Int64(limit))]
        ) { row in
            ScriptEdit(
                id: row.integer(0), date: Date(timeIntervalSince1970: row.real(1) ?? 0), script: row.text(2) ?? "",
                author: row.text(3) ?? "", isNew: row.integer(4) == 1
            )
        }
    }

    /// 那次改之前的内容。
    public func text(before edit: Int64) -> String? {
        read("SELECT previous FROM edits WHERE id = ?1", [.integer(edit)]) { $0.text(0) }.first ?? nil
    }

    /// 每个脚本最多留多少次改之前的内容。
    private static let maximumEdits = 50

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
                kind: row.text(2).flatMap(AppEvent.Kind.init(rawValue:)) ?? .blocked,
                person: row.text(3),
                text: row.text(4) ?? ""
            )
        }
    }

    // MARK: 清理

    public func clear(runsOf script: String) {
        change(or: ()) { database in
            try database.run("DELETE FROM runs WHERE script = ?1", [.text(script)])
            try database.run("DELETE FROM edits WHERE script = ?1", [.text(script)])
            try database.run("VACUUM")
        }
    }

    public func clearEvents() { change(or: ()) { try $0.run("DELETE FROM events") } }

    /// 全部删掉，并把文件缩小。
    public func clear() {
        change(or: ()) { database in
            try database.run("DELETE FROM runs")
            try database.run("DELETE FROM messages")
            try database.run("DELETE FROM events")
            try database.run("DELETE FROM edits")
            try database.run("VACUUM")
        }
    }

    /// 删掉过期的，再把总大小控制在上限以内。days 为 0 表示不按时间删。
    public func prune(keepingDays days: Int, now: Date = Date()) {
        change(or: ()) { database in
            if days > 0 {
                let cutoff = SQLiteValue.real(now.addingTimeInterval(-TimeInterval(days) * 86400).timeIntervalSince1970)
                try database.run("DELETE FROM runs WHERE date < ?1", [cutoff])
                try database.run("DELETE FROM messages WHERE run IS NULL AND date < ?1", [cutoff])
                try database.run("DELETE FROM events WHERE date < ?1", [cutoff])
                try database.run("DELETE FROM edits WHERE date < ?1", [cutoff])
            }
            while try Self.usedBytes(database) > maximumBytes,
                  try database.integer("SELECT EXISTS (SELECT 1 FROM runs) OR EXISTS (SELECT 1 FROM messages)") == 1 {
                try database.run("DELETE FROM runs WHERE id IN (SELECT id FROM runs ORDER BY id ASC LIMIT 100)")
                try database.run("DELETE FROM messages WHERE id IN (SELECT id FROM messages WHERE run IS NULL ORDER BY id ASC LIMIT 100)")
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
