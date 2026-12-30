import SQLite3
import XCTest
@testable import AgentCore

final class MessageReadingTests: XCTestCase {
    /// 按真实格式拼一段 typedstream。
    static func typedStream(_ text: String) -> Data {
        var data = Data([0x04, 0x0B]) + Data("streamtyped".utf8)
        data += Data([0x81, 0xE8, 0x03, 0x84, 0x01, 0x40, 0x84, 0x84, 0x84, 0x12]) + Data("NSAttributedString".utf8)
        data += Data([0x00, 0x84, 0x84, 0x08]) + Data("NSObject".utf8)
        data += Data([0x00, 0x85, 0x92, 0x84, 0x84, 0x84, 0x08]) + Data("NSString".utf8)
        data += Data([0x01, 0x94, 0x84, 0x01, 0x2B])
        let body = Data(text.utf8)
        switch body.count {
        case ..<0x80:
            data.append(UInt8(body.count))
        case ..<0x10000:
            data += Data([0x81, UInt8(body.count & 0xFF), UInt8(body.count >> 8)])
        default:
            data.append(0x82)
            for shift in [0, 8, 16, 24] { data.append(UInt8((body.count >> shift) & 0xFF)) }
        }
        return data + body + Data([0x86, 0x84, 0x02]) + Data("iI".utf8)
    }

    func testDecodesShortLongAndHugeText() {
        for text in ["你好", String(repeating: "长", count: 100), String(repeating: "a", count: 40_000), String(repeating: "b", count: 70_000)] {
            XCTAssertEqual(AttributedBodyDecoder.text(from: Self.typedStream(text)), text)
        }
    }

    func testBrokenDataNeverCrashes() {
        let whole = Self.typedStream("一条普通的消息")
        for length in 0..<whole.count { _ = AttributedBodyDecoder.text(from: whole.prefix(length)) }
        XCTAssertNil(AttributedBodyDecoder.text(from: Data()))
        XCTAssertNil(AttributedBodyDecoder.text(from: Data("NSString+".utf8)))
        XCTAssertNil(AttributedBodyDecoder.text(from: Data("NSString".utf8) + Data([0x01, 0x2B, 0x82, 0xFF, 0xFF, 0xFF, 0xFF])))
    }

    // MARK: 数据库

    private var path = ""

    override func setUpWithError() throws {
        path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).db").path
        try execute("""
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, guid TEXT, text TEXT, attributedBody BLOB,
            handle_id INTEGER DEFAULT 0, service TEXT, date INTEGER, is_from_me INTEGER DEFAULT 0, item_type INTEGER DEFAULT 0,
            associated_message_type INTEGER DEFAULT 0, error INTEGER DEFAULT 0, is_sent INTEGER DEFAULT 0, is_delivered INTEGER DEFAULT 0);
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT, style INTEGER, chat_identifier TEXT);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
        INSERT INTO handle VALUES (1, '+8613800138000');
        INSERT INTO chat VALUES (1, 'any;-;+8613800138000', 45, '+8613800138000');
        INSERT INTO chat VALUES (2, 'any;+;chat123', 43, 'chat123');
        """)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: path) }

    private func execute(_ sql: String) throws {
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        var error: UnsafeMutablePointer<CChar>?
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, &error), SQLITE_OK, error.map { String(cString: $0) } ?? "")
    }

    private func nanoseconds(ago seconds: TimeInterval) -> Int64 {
        Int64((Date().timeIntervalSinceReferenceDate - seconds) * 1_000_000_000)
    }

    private func hex(_ data: Data) -> String { "x'" + data.map { String(format: "%02x", $0) }.joined() + "'" }

    func testReadsTextFromEitherColumn() async throws {
        let old = nanoseconds(ago: 60)
        try execute("""
        INSERT INTO message (guid, text, handle_id, service, date) VALUES ('a', '/status', 1, 'iMessage', \(old));
        INSERT INTO message (guid, attributedBody, handle_id, service, date)
            VALUES ('b', \(hex(Self.typedStream("/sh ls"))), 1, 'iMessage', \(old));
        INSERT INTO message (guid, text, handle_id, service, date) VALUES ('c', '群里的话', 1, 'iMessage', \(old));
        INSERT INTO chat_message_join VALUES (1, 1), (1, 2), (2, 3);
        """)
        let batch = try await ChatDatabase(path: path).incomingMessages(after: 0)
        XCTAssertEqual(batch.messages.map(\.text), ["/status", "/sh ls", "群里的话"])
        XCTAssertEqual(batch.messages.map(\.isGroup), [false, false, true])
        XCTAssertEqual(batch.messages.first?.senderHandle, "+8613800138000")
        XCTAssertEqual(batch.messages.first?.chatGUID, "any;-;+8613800138000")
        XCTAssertEqual(batch.cursor, 3)
        XCTAssertEqual(try XCTUnwrap(batch.messages.first).date.timeIntervalSinceNow, -60, accuracy: 5)
    }

    func testSkipsOwnMessagesReactionsAndSystemRows() async throws {
        let old = nanoseconds(ago: 60)
        try execute("""
        INSERT INTO message (guid, text, service, date, is_from_me) VALUES ('a', '我发的', 'iMessage', \(old), 1);
        INSERT INTO message (guid, text, handle_id, service, date, associated_message_type) VALUES ('b', '赞了', 1, 'iMessage', \(old), 2001);
        INSERT INTO message (guid, text, handle_id, service, date, item_type) VALUES ('c', '改了群名', 1, 'iMessage', \(old), 2);
        INSERT INTO chat_message_join VALUES (1, 1), (1, 2), (1, 3);
        """)
        let batch = try await ChatDatabase(path: path).incomingMessages(after: 0)
        XCTAssertTrue(batch.messages.isEmpty)
        XCTAssertEqual(batch.cursor, 3)
    }

    func testWaitsForMessageThatIsNotJoinedToAChatYet() async throws {
        try execute("INSERT INTO message (guid, text, handle_id, service, date) VALUES ('a', '/status', 1, 'iMessage', \(nanoseconds(ago: 0)))")
        let database = ChatDatabase(path: path)
        let early = try await database.incomingMessages(after: 0)
        XCTAssertEqual(early, MessageBatch(messages: [], cursor: 0))
        try execute("INSERT INTO chat_message_join VALUES (1, 1)")
        let later = try await database.incomingMessages(after: 0)
        XCTAssertEqual(later.messages.map(\.text), ["/status"])
    }

    func testOutgoingStatus() async throws {
        let database = ChatDatabase(path: path)
        let recipient = "+8613800138000"
        func status(_ text: String) async throws -> OutgoingStatus {
            try await database.outgoingStatus(after: 0, recipient: recipient, text: text)
        }
        try execute("""
        INSERT INTO message (guid, text, service, date, is_from_me, is_sent) VALUES ('a', '已发', 'iMessage', 1, 1, 1);
        INSERT INTO message (guid, text, service, date, is_from_me, is_sent, is_delivered) VALUES ('b', '已到', 'iMessage', 1, 1, 1, 1);
        INSERT INTO message (guid, text, service, date, is_from_me, error) VALUES ('c', '失败', 'iMessage', 1, 1, 22);
        INSERT INTO message (guid, text, service, date, is_from_me) VALUES ('d', '途中', 'iMessage', 1, 1);
        INSERT INTO message (guid, text, service, date, is_from_me, is_sent) VALUES ('e', '发给群', 'iMessage', 1, 1, 1);
        INSERT INTO chat_message_join VALUES (1, 1), (1, 2), (1, 3), (1, 4);
        """)
        let results = [try await status("已发"), try await status("已到"), try await status("失败"), try await status("途中"), try await status("没有")]
        XCTAssertEqual(results, [.sent, .delivered, .failed(code: 22), .pending, .notFound])
    }

    func testMissingDatabaseGivesReadableError() async {
        do {
            _ = try await ChatDatabase(path: "/nonexistent/chat.db").latestRowID()
            XCTFail("应该报错")
        } catch {
            XCTAssertEqual(error as? ChatDatabaseError, .notFound)
        }
    }

    /// 给了权限后，同一个连接下一次就能读到，不用重新打开 app。
    func testPermissionIsNoticedWhenItChanges() async throws {
        let path = NSTemporaryDirectory() + UUID().uuidString + ".db"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let writer = try SQLiteDatabase(path: path, mode: .readWrite)
        try writer.run("CREATE TABLE message (id INTEGER)")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        XCTAssertEqual(FileAccess.check(path), .denied)
        let database = ChatDatabase(path: path)
        do {
            _ = try await database.latestRowID()
            XCTFail("应该读不到")
        } catch {
            XCTAssertEqual(error as? ChatDatabaseError, .noPermission)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        let latest = try await database.latestRowID()
        XCTAssertEqual(latest, 0)
    }
}
