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
    private var opened: (database: SQLiteDatabase, fileID: UInt64?)?

    public init(path: String = AppPaths.messagesDatabase.path) { self.path = path }

    // MARK: 查询

    public func latestRowID() throws -> Int64 {
        try withDatabase { try $0.integer("SELECT COALESCE(MAX(ROWID), 0) FROM message") }
    }

    public func incomingMessages(after rowID: Int64, limit: Int = 50) throws -> MessageBatch {
        // item_type 不为 0 的是群成员变动等系统记录，associated_message_type 不为 0 的是点赞之类的回应。
        let sql = """
        SELECT m.ROWID, m.guid, m.text, m.attributedBody, m.service, m.date, h.id, c.guid, c.style,
               m.is_from_me, COALESCE(m.item_type, 0), COALESCE(m.associated_message_type, 0)
        FROM message AS m
        LEFT JOIN handle AS h ON h.ROWID = m.handle_id
        LEFT JOIN chat_message_join AS j ON j.message_id = m.ROWID
        LEFT JOIN chat AS c ON c.ROWID = j.chat_id
        WHERE m.ROWID > ?1
        ORDER BY m.ROWID ASC
        LIMIT ?2
        """
        return try withDatabase { database in
            var batch = MessageBatch(messages: [], cursor: rowID)
            try database.forEach(sql, [.integer(rowID), .integer(Int64(limit))]) { row in
                let id = row.integer(0)
                let isOrdinaryIncoming = row.integer(9) == 0 && row.integer(10) == 0 && row.integer(11) == 0
                guard isOrdinaryIncoming else {
                    batch.cursor = id
                    return true
                }

                let date = Self.date(from: row.integer(5))
                let chatGUID = row.text(7)
                let sender = row.text(6)
                // 系统先写消息，再把它挂到会话上。刚写进来还没挂好的，留到下一轮再读。
                if chatGUID == nil || sender == nil, abs(date.timeIntervalSinceNow) < 10 { return false }

                batch.cursor = id
                let text = Self.body(text: row.text(2), attributed: row.blob(3))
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
                        isGroup: row.integer(8) != 45
                    ))
                }
                return true
            }
            return batch
        }
    }

    public func outgoingStatus(after rowID: Int64, recipient: String, text: String) throws -> OutgoingStatus {
        let sql = """
        SELECT m.text, m.attributedBody, m.error, m.is_sent, m.is_delivered, h.id, c.chat_identifier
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
            var status = OutgoingStatus.notFound
            try database.forEach(sql, [.integer(rowID)]) { row in
                guard Self.body(text: row.text(0), attributed: row.blob(1)) == wantedText else { return true }
                let addresses = [row.text(5), row.text(6)].compactMap { $0 }.compactMap(HandleNormalizer.normalize(_:))
                guard addresses.isEmpty || addresses.contains(where: { $0 == wantedRecipient }) else { return true }

                let error = Int(row.integer(2))
                if error != 0 {
                    status = .failed(code: error)
                } else if row.integer(4) != 0 {
                    status = .delivered
                } else {
                    status = row.integer(3) != 0 ? .sent : .pending
                }
                return false
            }
            return status
        }
    }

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
        opened = (database, fileID)
        return database
    }

    // MARK: 取值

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
}
