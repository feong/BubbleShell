import Foundation
import SQLite3

public enum ChatDatabaseError: LocalizedError, Equatable {
    /// 打不开，几乎都是因为没有"完全磁盘访问权限"。
    case cannotOpen(String)
    case queryFailed(String)

    public var errorDescription: String? {
        switch self {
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
    private var handle: OpaquePointer?
    private var openedFileID: UInt64?

    public init(path: String = AppPaths.messagesDatabase.path) { self.path = path }

    deinit {
        if let handle { sqlite3_close_v2(handle) }
    }

    // MARK: 查询

    public func latestRowID() throws -> Int64 {
        try withStatement("SELECT COALESCE(MAX(ROWID), 0) FROM message") { statement in
            guard try step(statement) else { return 0 }
            return sqlite3_column_int64(statement, 0)
        }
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
        return try withStatement(sql) { statement in
            sqlite3_bind_int64(statement, 1, rowID)
            sqlite3_bind_int(statement, 2, Int32(limit))
            var batch = MessageBatch(messages: [], cursor: rowID)
            while try step(statement) {
                let row = sqlite3_column_int64(statement, 0)
                let isOrdinaryIncoming = sqlite3_column_int(statement, 9) == 0
                    && sqlite3_column_int(statement, 10) == 0
                    && sqlite3_column_int(statement, 11) == 0
                guard isOrdinaryIncoming else {
                    batch.cursor = row
                    continue
                }

                let date = Self.date(from: sqlite3_column_int64(statement, 5))
                let chatGUID = Self.string(statement, 7)
                let rawSender = Self.string(statement, 6)
                // 系统先写消息，再把它挂到会话上。刚写进来还没挂好的，留到下一轮再读。
                if chatGUID == nil || rawSender == nil, abs(date.timeIntervalSinceNow) < 10 { break }

                batch.cursor = row
                let stored = Self.string(statement, 2).map(MessageText.clean(_:)) ?? ""
                let decoded = Self.data(statement, 3).flatMap(AttributedBodyDecoder.text(from:)).map(MessageText.clean(_:)) ?? ""
                let text = stored.isEmpty ? decoded : stored
                guard let sender = rawSender, !text.isEmpty else { continue }

                batch.messages.append(IncomingMessage(
                    rowID: row,
                    guid: Self.string(statement, 1) ?? "row-\(row)",
                    text: text,
                    senderHandle: sender,
                    service: Self.string(statement, 4) ?? "",
                    date: date,
                    chatGUID: chatGUID,
                    // style 43 是群聊，45 是一对一。认不出来的按群聊处理，不执行。
                    isGroup: sqlite3_column_int(statement, 8) != 45
                ))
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
        return try withStatement(sql) { statement in
            sqlite3_bind_int64(statement, 1, rowID)
            while try step(statement) {
                let stored = Self.string(statement, 0).map(MessageText.clean(_:)) ?? ""
                let decoded = Self.data(statement, 1).flatMap(AttributedBodyDecoder.text(from:)).map(MessageText.clean(_:)) ?? ""
                guard (stored.isEmpty ? decoded : stored) == wantedText else { continue }

                let addresses = [Self.string(statement, 5), Self.string(statement, 6)]
                    .compactMap { $0 }
                    .compactMap(HandleNormalizer.normalize(_:))
                guard addresses.isEmpty || addresses.contains(where: { $0 == wantedRecipient }) else { continue }

                let error = Int(sqlite3_column_int(statement, 2))
                if error != 0 { return .failed(code: error) }
                if sqlite3_column_int(statement, 4) != 0 { return .delivered }
                return sqlite3_column_int(statement, 3) != 0 ? .sent : .pending
            }
            return .notFound
        }
    }

    // MARK: 连接

    private func openConnection() throws -> OpaquePointer {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let fileID = (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value
        // 数据库文件被换掉时（例如重置"信息"之后）要重新打开。
        if let handle, fileID != nil, fileID == openedFileID { return handle }
        close()

        var pointer: OpaquePointer?
        let status = sqlite3_open_v2(path, &pointer, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        guard status == SQLITE_OK, let opened = pointer else {
            let detail = pointer.map { String(cString: sqlite3_errmsg($0)) } ?? "错误码 \(status)"
            if let pointer { sqlite3_close_v2(pointer) }
            throw ChatDatabaseError.cannotOpen(detail)
        }
        sqlite3_busy_timeout(opened, 2000)
        handle = opened
        openedFileID = fileID
        return opened
    }

    private func close() {
        if let handle { sqlite3_close_v2(handle) }
        handle = nil
        openedFileID = nil
    }

    private func withStatement<Output>(_ sql: String, _ body: (OpaquePointer) throws -> Output) throws -> Output {
        let database = try openConnection()
        var pointer: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &pointer, nil) == SQLITE_OK, let statement = pointer else {
            let detail = String(cString: sqlite3_errmsg(database))
            let code = sqlite3_errcode(database)
            close()
            // 没有权限时，有的系统版本能"打开"文件，到第一次查询才报错。
            if code == SQLITE_CANTOPEN || code == SQLITE_AUTH || code == SQLITE_PERM {
                throw ChatDatabaseError.cannotOpen(detail)
            }
            throw ChatDatabaseError.queryFailed(detail)
        }
        do {
            let output = try body(statement)
            sqlite3_finalize(statement)
            return output
        } catch {
            sqlite3_finalize(statement)
            close()
            throw error
        }
    }

    private func step(_ statement: OpaquePointer) throws -> Bool {
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default:
            let detail = sqlite3_db_handle(statement).map { String(cString: sqlite3_errmsg($0)) } ?? "未知错误"
            throw ChatDatabaseError.queryFailed(detail)
        }
    }

    // MARK: 取值

    private static func string(_ statement: OpaquePointer, _ column: Int32) -> String? {
        guard let pointer = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: pointer)
    }

    private static func data(_ statement: OpaquePointer, _ column: Int32) -> Data? {
        guard let pointer = sqlite3_column_blob(statement, column) else { return nil }
        return Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, column)))
    }

    /// 时间从 2001-01-01 算起，新系统用纳秒，很早的记录用秒。
    static func date(from raw: Int64) -> Date {
        let seconds = raw > 100_000_000_000 ? Double(raw) / 1_000_000_000 : Double(raw)
        return Date(timeIntervalSinceReferenceDate: seconds)
    }
}
