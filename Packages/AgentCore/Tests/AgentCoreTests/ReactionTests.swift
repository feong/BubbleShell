import XCTest
@testable import AgentCore

/// 消息上的表情：点上、换掉、取消，只认该认的人，app 没开时的也补上。
final class ReactionTests: XCTestCase {
    private static let owner = Harness.owner
    private var root = URL(fileURLWithPath: "/")
    private var chat = ""
    private var historyFile: URL { root.appendingPathComponent("history.sqlite") }

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/tmp/bs-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try AppPaths(root: root).prepare()
        chat = root.appendingPathComponent("chat.db").path
        try execute(MessageReadingTests.schema)
        try execute("ALTER TABLE message ADD COLUMN associated_message_emoji TEXT")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func execute(_ sql: String) throws { try MessageReadingTests.execute(sql, at: chat) }

    /// 在"信息"的数据库里加一条。chat 1 是和我的一对一，2 是群聊。
    private func store(
        _ guid: String, _ text: String, isMine: Bool = false, ago: TimeInterval = 0, chat: Int = 1, service: String = "iMessage"
    ) throws {
        try execute("""
        INSERT INTO message (guid, text, handle_id, service, date, is_from_me, is_sent)
            VALUES ('\(guid)', '\(text)', 1, '\(service)', \(MessageReadingTests.nanoseconds(ago: ago)), \(isMine ? 1 : 0), 1);
        INSERT INTO chat_message_join SELECT \(chat), ROWID FROM message WHERE guid = '\(guid)';
        """)
    }

    private func tap(
        _ type: Int, on target: String, emoji: String? = nil, isMine: Bool = false, handle: Int = 1, chat: Int = 1, service: String = "iMessage"
    ) throws {
        let guid = UUID().uuidString
        try execute("""
        INSERT INTO message (guid, text, handle_id, service, date, is_from_me, associated_message_type, associated_message_guid, associated_message_emoji)
            VALUES ('\(guid)', '点了一下', \(handle), '\(service)', \(MessageReadingTests.nanoseconds(ago: 0)), \(isMine ? 1 : 0),
                \(type), '\(target)', \(emoji.map { "'\($0)'" } ?? "NULL"));
        INSERT INTO chat_message_join SELECT \(chat), ROWID FROM message WHERE guid = '\(guid)';
        """)
    }

    private func makeCore(_ change: (inout AppSettings) -> Void = { _ in }) -> BubbleCore {
        var settings = Harness.settings
        change(&settings)
        return BubbleCore(settings: settings, dependencies: .init(
            paths: AppPaths(root: root), runner: FakeRunner(), source: ChatDatabase(path: chat), sender: FakeSender(),
            historyFile: historyFile, confirmationTimeout: 0.1, makeLLM: { _ in FakeLLM() }
        ))
    }

    private func reactions(_ core: BubbleCore, on text: String) async -> [Reaction] {
        await core.history.chat(with: Self.owner.peer.id!).compactMap { entry -> ChatMessage? in
            if case .message(let message) = entry, message.text == text { return message } else { return nil }
        }.last?.reactions ?? []
    }

    private func poll(_ core: BubbleCore) async { for task in await core.messages.pollOnce() { await task.value } }

    // MARK: 重放

    func testReplay() {
        func after(_ steps: (Int, String?, Bool)...) -> [String] {
            Reaction.current(after: steps.map { Tapback(type: $0.0, emoji: $0.1, isMine: $0.2) }).map { ($0.isMine ? "我" : "") + ($0.emoji ?? "贴纸") }
        }
        XCTAssertEqual((2000...2005).map { after(($0, nil, false)) }, [["❤️"], ["👍"], ["👎"], ["😂"], ["‼️"], ["❓"]])
        XCTAssertEqual(after((2006, "🎉", false)), ["🎉"])
        // 后点的换掉先点的，各人管各人的。
        XCTAssertEqual(after((2001, nil, false), (2000, nil, false)), ["❤️"])
        XCTAssertEqual(after((2001, nil, false), (2000, nil, true)), ["👍", "我❤️"])
        // 取消的是同一种才算。换的时候，取消旧的那一行可能写在点新的后面。
        XCTAssertEqual(after((2001, nil, false), (3001, nil, false)), [])
        XCTAssertEqual(after((2001, nil, false), (2000, nil, false), (3001, nil, false)), ["❤️"])
        XCTAssertEqual(after((2001, nil, false), (3001, nil, true)), ["👍"])
        XCTAssertEqual(after((2006, "🎉", false), (3006, "👏", false)), ["🎉"])
        XCTAssertEqual(after((2006, "🎉", false), (3006, nil, false)), [])
        XCTAssertEqual(after((3001, nil, false)), [])
        // 贴纸：点上的和表情一样只有一个，放上去的另算。
        XCTAssertEqual(after((1000, nil, false), (2007, nil, false), (2001, nil, false)), ["贴纸", "👍"])
        XCTAssertEqual(after((2007, nil, false), (3007, nil, false)), [])
    }

    // MARK: 从数据库里走一遍

    /// 收到的、发出的都能贴，换了、取消了都跟着变。表情不会触发脚本，也不会多出一条消息。
    func testFollowsTheMessagesDatabase() async throws {
        let core = makeCore()
        await poll(core)
        try store("IN", "在吗")
        await poll(core)
        try store("OUT", "状态正常", isMine: true)
        await core.messenger.reply("状态正常", to: Self.owner.handle, because: .expected)

        try tap(2000, on: "p:0/IN", isMine: true)
        try tap(2001, on: "p:0/OUT")
        await poll(core)
        var reaction = await reactions(core, on: "在吗")
        XCTAssertEqual(reaction, [Reaction(emoji: "❤️", isMine: true)])
        reaction = await reactions(core, on: "状态正常")
        XCTAssertEqual(reaction, [Reaction(emoji: "👍", isMine: false)])

        try tap(2006, on: "bp:OUT", emoji: "🎉")
        try tap(3000, on: "p:0/IN", isMine: true)
        try tap(2003, on: "OUT", isMine: true)
        await poll(core)
        reaction = await reactions(core, on: "在吗")
        XCTAssertEqual(reaction, [])
        reaction = await reactions(core, on: "状态正常")
        XCTAssertEqual(reaction, [Reaction(emoji: "🎉", isMine: false), Reaction(emoji: "😂", isMine: true)])

        let texts = await core.history.chat(with: Self.owner.peer.id!).count
        let blocked = await core.history.events([.blocked])
        XCTAssertEqual(texts, 2)
        XCTAssertTrue(blocked.isEmpty)
    }

    /// 名单外的人、群聊、短信里点的都不记。
    func testOthersAreIgnored() async throws {
        let core = makeCore()
        await poll(core)
        try execute("INSERT INTO handle VALUES (2, '+8613900139000')")
        try store("IN", "在吗")
        try store("GROUP", "群里的话", chat: 2)
        await poll(core)
        await core.history.note(.sent, "群里的话", with: Self.owner.peer, guid: "GROUP")
        try tap(2001, on: "p:0/IN", handle: 2)
        try tap(2001, on: "p:0/IN", service: "SMS")
        try tap(2001, on: "p:0/GROUP", chat: 2)
        try tap(4000, on: "p:0/IN")
        await poll(core)
        for text in ["在吗", "群里的话"] {
            let none = await reactions(core, on: text)
            XCTAssertEqual(none, [], text)
        }
        // 移出白名单以后不再记，原来有的留着。
        try tap(2001, on: "p:0/IN")
        await poll(core)
        var settings = Harness.settings
        settings.contacts.removeAll { $0.id == Self.owner.id }
        await core.update(settings)
        try tap(3001, on: "p:0/IN")
        try tap(2000, on: "p:0/IN")
        await poll(core)
        let kept = await reactions(core, on: "在吗")
        XCTAssertEqual(kept, [Reaction(emoji: "👍", isMine: false)])
    }

    /// app 没开着时点的、取消的，打开后补上；"信息"里已经删掉的消息，表情留着。
    func testCatchesUpAfterALaunch() async throws {
        do {
            let core = makeCore()
            await poll(core)
            for (guid, text) in [("A", "一"), ("B", "二"), ("C", "三")] { try store(guid, text) }
            await poll(core)
            try tap(2001, on: "p:0/A")
            try tap(2001, on: "p:0/C")
            await poll(core)
        }
        try tap(3001, on: "p:0/A")
        try tap(2000, on: "p:0/B")
        try execute("DELETE FROM message WHERE guid = 'C' OR associated_message_guid = 'p:0/C'")
        let core = makeCore()
        await poll(core)
        let all = [await reactions(core, on: "一"), await reactions(core, on: "二"), await reactions(core, on: "三")]
        XCTAssertEqual(all, [[], [Reaction(emoji: "❤️", isMine: false)], [Reaction(emoji: "👍", isMine: false)]])
    }

    /// 关着收消息时读不到，重新打开后补上，那时候发出去的也对得上。
    func testCatchesUpAfterReceivingIsTurnedOn() async throws {
        let core = makeCore { $0.messaging.isReceiving = false }
        await core.messenger.reply("好了", to: Self.owner.handle, because: .expected)
        try store("OUT", "好了", isMine: true)
        try tap(2004, on: "p:0/OUT")
        var found = await reactions(core, on: "好了")
        XCTAssertEqual(found, [])
        await core.update(Harness.settings)
        await poll(core)
        found = await reactions(core, on: "好了")
        XCTAssertEqual(found, [Reaction(emoji: "‼️", isMine: false)])
    }

    /// 点得比发送确认还快：先记着，等知道编号以后再贴上。
    func testWaitsForMessagesThatAreNotKnownYet() async throws {
        let history = HistoryStore(file: nil)
        let keeper = ReactionKeeper(source: ChatDatabase(path: chat), history: history, settings: Harness.settings)
        try tap(2001, on: "p:0/LATE")
        await keeper.refresh(["LATE"])
        try store("LATE", "晚一点", isMine: true)
        let entry = await history.note(.sent, "晚一点", with: Self.owner.peer)
        await keeper.refresh([])
        let message = await history.message(as: "late")
        XCTAssertEqual(message?.id, entry)
        XCTAssertEqual(message?.reactions, [Reaction(emoji: "👍", isMine: false)])
    }

    // MARK: 更新前的旧消息

    /// 0.7.0 的历史没有编号，也没有表情，更新后按人、方向、文字和时间找回来。
    func testFindsOldMessages() async throws {
        let now = Date().timeIntervalSince1970
        let me = Self.owner.peer.id!
        let old = try SQLiteDatabase(path: historyFile.path, mode: .readWrite)
        try old.run("""
        CREATE TABLE runs (
            id INTEGER PRIMARY KEY AUTOINCREMENT, date REAL NOT NULL, script TEXT NOT NULL, origin TEXT NOT NULL,
            person TEXT, arguments TEXT NOT NULL, output TEXT, outcome TEXT NOT NULL, duration REAL
        )
        """)
        try old.run("""
        CREATE TABLE messages (
            id INTEGER PRIMARY KEY AUTOINCREMENT, run INTEGER REFERENCES runs (id) ON DELETE CASCADE,
            date REAL NOT NULL, direction TEXT NOT NULL, contact TEXT, person TEXT NOT NULL, text TEXT NOT NULL, via TEXT, problem TEXT
        )
        """)
        func note(_ direction: String, _ text: String, ago: Double, via: String = "NULL", problem: String = "NULL") throws {
            try old.run("""
            INSERT INTO messages (date, direction, contact, person, text, via, problem)
                VALUES (\(now - ago), '\(direction)', '\(me)', '我', '\(text)', \(via), \(problem))
            """)
        }
        // 同样的话说过两次，各归各的。
        try note("received", "状态", ago: 7200)
        try note("sent", "一切正常", ago: 7199)
        try note("received", "状态", ago: 3600)
        try note("sent", "一切正常", ago: 3599)
        try note("sent", "没发出去的", ago: 3000, problem: "'没有网络'")
        try note("muted", "拦下的", ago: 2000)
        try note("answer", "👍", ago: 1000, via: "'点赞'")
        try store("R1", "状态", ago: 7202)
        try store("S1", "一切正常", isMine: true, ago: 7198)
        try store("R2", "状态", ago: 3601)
        try store("S2", "一切正常", isMine: true, ago: 3598)
        try store("X", "没发出去的", isMine: true, ago: 2999)
        try tap(2001, on: "p:0/S1")
        try tap(2002, on: "p:0/R2", isMine: true)

        let core = makeCore()
        await poll(core)
        let problem = await core.history.problem
        XCTAssertNil(problem)
        let messages = await core.history.chat(with: me).compactMap { entry -> ChatMessage? in
            if case .message(let message) = entry { return message } else { return nil }
        }
        XCTAssertEqual(messages.map(\.guid), ["R1", "S1", "R2", "S2", nil, nil, nil])
        XCTAssertEqual(messages.map(\.reactions), [
            [], [Reaction(emoji: "👍", isMine: false)], [Reaction(emoji: "👎", isMine: true)], [], [], [], []
        ])
    }

    /// 一对一的会话按地址认，标识里没有地址时看是谁发的。
    func testConversationWithOnePerson() async throws {
        try execute("""
        INSERT INTO handle VALUES (2, 'xiaoming@example.com');
        INSERT INTO chat VALUES (3, 'any;-;0A1B2C', 45, '0A1B2C');
        INSERT INTO chat VALUES (4, 'any;-;xiaoming@example.com', 45, 'xiaoming@example.com');
        """)
        try store("OLD", "很早", ago: 7200)
        try store("A", "一", ago: 30)
        try store("B", "二", isMine: true, ago: 20, chat: 3)
        try store("C", "三", ago: 10, chat: 3)
        try store("D", "群里", chat: 2)
        try execute("INSERT INTO message (guid, text, handle_id, service, date) VALUES ('E', '小明说的', 2, 'iMessage', \(MessageReadingTests.nanoseconds(ago: 5)))")
        try execute("INSERT INTO chat_message_join SELECT 4, ROWID FROM message WHERE guid = 'E'")
        try tap(2001, on: "p:0/A")
        let messages = try await ChatDatabase(path: chat).conversation(with: Self.owner.handle, since: Date(timeIntervalSinceNow: -3600))
        XCTAssertEqual(messages.map(\.guid), ["A", "B", "C"])
        XCTAssertEqual(messages.map(\.isMine), [false, true, false])
        let friend = try await ChatDatabase(path: chat).conversation(with: "XiaoMing@example.com", since: .distantPast)
        XCTAssertEqual(friend.map(\.text), ["小明说的"])
    }

    func testMessagesThatCannotBeFoundAreNotSearchedForever() async throws {
        let history = HistoryStore(file: nil)
        let now = Date()
        await history.note(.received, "很久以前", with: Self.owner.peer, date: now.addingTimeInterval(-3600))
        await history.note(.received, "刚刚", with: Self.owner.peer, date: now)
        let keeper = ReactionKeeper(source: ChatDatabase(path: chat), history: history, settings: Harness.settings)
        await keeper.refresh([], now: now)
        let left = await history.unidentified()
        XCTAssertEqual(left.map(\.text), ["刚刚"])
    }

    /// 回答提问的那个赞，提问上也看得到；回答本身照旧记着。
    func testAnswersShowOnTheQuestion() async throws {
        var settings = Harness.settings
        settings.allow([Harness.owner], "备份.sh")
        settings[script: "备份.sh"].asksFirst = true
        let harness = try Harness(settings: settings)
        addTeardownBlock { harness.cleanUp() }
        try harness.add("备份.sh", command: "备份")
        let run = Task { await harness.receive("备份") }
        let question = try await harness.nextQuestion()
        try await waitUntil { await harness.core.questions.canTap(question.messageText) }
        await harness.source.add(Tapback(type: 2001, isMine: false, sender: Harness.owner.handle), on: question.messageText)
        await harness.core.messages.pollOnce()
        await harness.tap("👍", on: question.messageText)
        await run.value
        let messages = await harness.core.history.messages(in: question.run ?? 0)
        XCTAssertEqual(messages.map(\.direction), [.received, .question, .answer, .sent])
        XCTAssertEqual(messages.map(\.reactions), [[], [Reaction(emoji: "👍", isMine: false)], [], []])
    }
}
