import Foundation
import SQLite3

public enum ChatDatabaseError: LocalizedError, Equatable {
    /// 系统不让读，要用户授权。
    case noPermission
    /// 文件不存在，这台 Mac 还没用过"信息"。
    case notFound
    case cannotOpen(String)
    case queryFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noPermission: return "系统还不允许 BubbleShell 读取“信息”。"
        case .notFound: return "这台 Mac 上还没有“信息”的记录。请先打开“信息”，登录给这台 Mac 用的账号。"
        case .cannotOpen(let detail): return "打不开“信息”的数据库：\(detail)"
        case .queryFailed(let detail): return "读取“信息”的数据库出错：\(detail)"
        }
    }
}

/// 以只读方式读取"信息"的本机数据库（~/Library/Messages/chat.db）。
///
/// 用定时查询而不是文件变化通知：后台程序收到的文件通知可能被系统推迟几分钟，
/// 而按 ROWID 查询一次只要很短的时间。
public actor ChatDatabase: MessageSource {
    private let path: String
    private var opened: (database: SQLiteDatabase, fileID: UInt64?, emojiColumn: String)?

    public init(path: String = AppPaths.messagesDatabase.path) { self.path = path }

    // MARK: 查询

    public func latestRowID() throws -> Int64 {
        try withDatabase { try $0.integer("SELECT COALESCE(MAX(ROWID), 0) FROM message") }
    }

    public func incomingMessages(after rowID: Int64, limit: Int = 50) throws -> MessageBatch {
        try withDatabase { database in
            // item_type 不为 0 的是群成员变动等系统记录，associated_message_type 不为 0 的是点赞之类的回应。
            let sql = """
            SELECT m.ROWID, m.guid, m.text, m.attributedBody, m.service, m.date, h.id, c.guid, c.style,
                   m.is_from_me, COALESCE(m.item_type, 0), COALESCE(m.associated_message_type, 0),
                   m.associated_message_guid, \(opened?.emojiColumn ?? "NULL")
            FROM message AS m
            LEFT JOIN handle AS h ON h.ROWID = m.handle_id
            LEFT JOIN chat_message_join AS j ON j.message_id = m.ROWID
            LEFT JOIN chat AS c ON c.ROWID = j.chat_id
            WHERE m.ROWID > ?1
            ORDER BY m.ROWID ASC
            LIMIT ?2
            """
            var batch = MessageBatch(messages: [], cursor: rowID)
            try database.forEach(sql, [.integer(rowID), .integer(Int64(limit))]) { row in
                let id = row.integer(0)
                let type = row.integer(11)
                // 那条上现在有什么表情由 ReactionKeeper 去查，这里只说哪些变了。
                if Tapback.types.contains(Int(type)), let target = row.text(12) { batch.tapped.append(Self.target(target)) }
                let thumb = Self.thumb(type: type, emoji: row.text(13))
                guard row.integer(9) == 0, row.integer(10) == 0, type == 0 || thumb != nil else {
                    batch.cursor = id
                    return true
                }

                let date = Self.date(from: row.integer(5))
                let chatGUID = row.text(7)
                let sender = row.text(6)
                // 系统先写消息，再把它挂到会话上。刚写进来还没挂好的，留到下一轮再读。
                if chatGUID == nil || sender == nil, abs(date.timeIntervalSinceNow) < 10 { return false }

                batch.cursor = id
                let text = thumb ?? Self.body(text: row.text(2), attributed: row.blob(3))
                if let senderHandle = sender, !text.isEmpty {
                    batch.messages.append(IncomingMessage(
                        rowID: id,
                        guid: row.text(1) ?? "row-\(id)",
                        text: text,
                        senderHandle: senderHandle,
                        service: row.text(4) ?? "",
                        date: date,
                        chatGUID: chatGUID,
                        // style 43 是群聊，45 是一对一。认不出来的按群聊处理，不执行。
                        isGroup: row.integer(8) != 45,
                        tapped: thumb == nil ? nil : row.text(12).map(Self.target) ?? ""
                    ))
                }
                return true
            }
            return batch
        }
    }

    public func outgoingRecord(after rowID: Int64, recipient: String, text: String) throws -> OutgoingRecord {
        let sql = """
        SELECT m.text, m.attributedBody, m.error, m.is_sent, m.is_delivered, h.id, c.chat_identifier, m.guid
        FROM message AS m
        LEFT JOIN handle AS h ON h.ROWID = m.handle_id
        LEFT JOIN chat_message_join AS j ON j.message_id = m.ROWID
        LEFT JOIN chat AS c ON c.ROWID = j.chat_id
        WHERE m.ROWID > ?1 AND m.is_from_me = 1
        ORDER BY m.ROWID DESC
        LIMIT 20
        """
        let wantedText = MessageText.clean(text)
        let wantedRecipient = HandleNormalizer.normalize(recipient)
        return try withDatabase { database in
            var record = OutgoingRecord(status: .notFound)
            try database.forEach(sql, [.integer(rowID)]) { row in
                guard Self.body(text: row.text(0), attributed: row.blob(1)) == wantedText else { return true }
                let addresses = [row.text(5), row.text(6)].compactMap { $0 }.compactMap(HandleNormalizer.normalize(_:))
                guard addresses.isEmpty || addresses.contains(where: { $0 == wantedRecipient }) else { return true }

                record.guid = row.text(7)
                let error = Int(row.integer(2))
                if error != 0 {
                    record.status = .failed(code: error)
                } else if row.integer(4) != 0 {
                    record.status = .delivered
                } else {
                    record.status = row.integer(3) != 0 ? .sent : .pending
                }
                return false
            }
            return record
        }
    }

    // MARK: 表情

    public func tapbacks(on guids: [String]) throws -> [String: [Tapback]] {
        try withDatabase { database in
            let marks = (1...Self.targetForms("").count).map { "?\($0)" }.joined(separator: ", ")
            let sql = """
            SELECT m.associated_message_type, \(opened?.emojiColumn ?? "NULL"), m.is_from_me, h.id
            FROM message AS m
            LEFT JOIN handle AS h ON h.ROWID = m.handle_id
            WHERE m.associated_message_guid IN (\(marks)) AND m.associated_message_type IN (\(Self.tapbackTypes))
              AND lower(m.service) = 'imessage'
            ORDER BY m.ROWID
            """
            var result: [String: [Tapback]] = [:]
            for guid in guids {
                let isDirect = try database.integer("""
                SELECT EXISTS (
                    SELECT 1 FROM message AS m
                    JOIN chat_message_join AS j ON j.message_id = m.ROWID
                    JOIN chat AS c ON c.ROWID = j.chat_id
                    WHERE m.guid = ?1 AND c.style = 45
                )
                """, [.text(guid)]) == 1
                guard isDirect else { continue }
                result[guid] = try database.all(sql, Self.targetForms(guid).map(SQLiteValue.text)) { row in
                    Tapback(type: Int(row.integer(0)), emoji: row.text(1), isMine: row.integer(2) == 1, sender: row.text(3))
                }
            }
            return result
        }
    }

    public func tappedMessages(since date: Date) throws -> [String] {
        try withDatabase { database in
            let sql = """
            SELECT DISTINCT associated_message_guid FROM message
            WHERE associated_message_type IN (\(Self.tapbackTypes)) AND associated_message_guid IS NOT NULL AND date >= ?1
            """
            return Array(Set(try database.all(sql, [.integer(Self.raw(from: date))]) { Self.target($0.text(0) ?? "") }))
        }
    }

    public func conversation(with handle: String, since date: Date) throws -> [StoredMessage] {
        let wanted = HandleNormalizer.normalize(handle)
        return try withDatabase { database in
            // 会话的标识一般以对方的地址结尾，例如 any;-;+8613800138000，不是的话看里面的消息是谁发的。
            let all = try database.all("""
            SELECT DISTINCT c.ROWID, c.guid, h.id
            FROM chat AS c
            JOIN chat_message_join AS j ON j.chat_id = c.ROWID
            JOIN message AS m ON m.ROWID = j.message_id
            LEFT JOIN handle AS h ON h.ROWID = m.handle_id
            WHERE c.style = 45 AND m.date >= ?1
            """, [.integer(Self.raw(from: date))]) { row in
                (id: row.integer(0), addresses: [row.text(1)?.split(separator: ";").last.map(String.init), row.text(2)])
            }
            let found = all.filter { $0.addresses.compactMap { $0 }.contains { HandleNormalizer.normalize($0) == wanted } }
            let chats = Set(found.map { String($0.id) })
            guard wanted != nil, !chats.isEmpty else { return [] }
            let sql = """
            SELECT m.guid, m.text, m.attributedBody, m.is_from_me, m.date
            FROM chat_message_join AS j
            JOIN message AS m ON m.ROWID = j.message_id
            WHERE j.chat_id IN (\(chats.joined(separator: ", "))) AND m.date >= ?1 AND m.guid IS NOT NULL
              AND COALESCE(m.item_type, 0) = 0 AND COALESCE(m.associated_message_type, 0) = 0
            ORDER BY m.ROWID
            """
            return try database.all(sql, [.integer(Self.raw(from: date))]) { row in
                StoredMessage(
                    guid: row.text(0) ?? "", text: Self.body(text: row.text(1), attributed: row.blob(2)),
                    isMine: row.integer(3) == 1, date: Self.date(from: row.integer(4))
                )
            }
        }
    }

    private static let tapbackTypes = Tapback.types.map(String.init).joined(separator: ", ")

    /// 点在这条上，数据库里可能写成的每一种样子。逐个列出来才用得上索引。数字是消息里的第几段，带附件的才有好几段。
    private static func targetForms(_ guid: String) -> [String] { [guid, "bp:\(guid)"] + (0..<10).map { "p:\($0)/\(guid)" } }

    // MARK: 连接

    private func withDatabase<Output>(_ body: (SQLiteDatabase) throws -> Output) throws -> Output {
        do {
            return try body(database())
        } catch let error as SQLiteError {
            // 下次重新打开，免得一直用着坏掉的连接。
            opened = nil
            // 没有权限时，有的系统版本能"打开"文件，到第一次查询才报错。
            if [SQLITE_CANTOPEN, SQLITE_AUTH, SQLITE_PERM].contains(error.code) {
                switch FileAccess.check(path) {
                case .denied: throw ChatDatabaseError.noPermission
                case .missing: throw ChatDatabaseError.notFound
                case .readable, .failed: throw ChatDatabaseError.cannotOpen(error.message)
                }
            }
            throw ChatDatabaseError.queryFailed(error.message)
        }
    }

    private func database() throws -> SQLiteDatabase {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let fileID = (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value
        // 数据库文件被换掉时（例如重置"信息"之后）要重新打开。
        if let current = opened, fileID != nil, fileID == current.fileID { return current.database }
        let database = try SQLiteDatabase(path: path, mode: .readOnly)
        // macOS 15 起才有自选表情这一列，查没有的列会让整条查询失败。
        let hasEmoji = try database.integer("SELECT EXISTS (SELECT 1 FROM pragma_table_info('message') WHERE name = 'associated_message_emoji')") == 1
        opened = (database, fileID, hasEmoji ? "m.associated_message_emoji" : "NULL")
        return database
    }

    // MARK: 取值

    /// 点上的 👍 或 👎。别的表情、贴纸，还有取消点赞（3000 起的），都不管。
    private static func thumb(type: Int64, emoji: String?) -> String? {
        switch type {
        case 2001: return "👍"
        case 2002: return "👎"
        // 自选的表情，带肤色的 👍 也是这样记的。
        case 2006: return emoji.flatMap { YesNo.thumb($0) == nil ? nil : $0 }
        default: return nil
        }
    }

    /// 点在哪条上，写成 p:0/编号、bp:编号，或者只有编号。
    private static func target(_ raw: String) -> String {
        let last = raw.split(separator: "/").last.map(String.init) ?? raw
        return last.hasPrefix("bp:") ? String(last.dropFirst(3)) : last
    }

    private static func body(text: String?, attributed: Data?) -> String {
        let stored = text.map(MessageText.clean(_:)) ?? ""
        guard stored.isEmpty else { return stored }
        return attributed.flatMap(AttributedBodyDecoder.text(from:)).map(MessageText.clean(_:)) ?? ""
    }

    /// 时间从 2001-01-01 算起，新系统用纳秒，很早的记录用秒。
    static func date(from raw: Int64) -> Date {
        let seconds = raw > 100_000_000_000 ? Double(raw) / 1_000_000_000 : Double(raw)
        return Date(timeIntervalSinceReferenceDate: seconds)
    }

    private static func raw(from date: Date) -> Int64 { Int64(max(0, date.timeIntervalSinceReferenceDate) * 1_000_000_000) }
}
