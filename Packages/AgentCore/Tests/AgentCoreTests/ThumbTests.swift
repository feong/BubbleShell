import XCTest
@testable import AgentCore

/// 用 👍 和 👎 回答提问：点在那条提问上，或者直接发过来。
final class ThumbTests: XCTestCase {
    private let yesNo = ScriptParameter(name: "push", kind: .yesNo, question: "要上传吗？")

    /// 让 备份.sh 去问一句，返回还没回答的问题。
    private func asking(
        _ parameter: String = "push yesno 要上传吗？", change: (inout AppSettings) -> Void = { _ in }
    ) async throws -> (harness: Harness, run: Task<Void, Never>, question: Question) {
        var settings = Harness.settings
        settings.allow([Harness.owner], "备份.sh")
        change(&settings)
        let harness = try Harness(settings: settings)
        addTeardownBlock { harness.cleanUp() }
        try harness.add("备份.sh", "#!/bin/bash\n# @param \(parameter)\n", command: "备份")
        let run = Task { await harness.receive("备份") }
        let question = try await harness.nextQuestion()
        // 发完以后还要一小会儿才记下是哪条消息。
        if question.kind.isYesNo { try await waitUntil { await harness.core.questions.canTap(question.messageText) } }
        return (harness, run, question)
    }

    private func argument(_ harness: Harness) async -> String? { await harness.runner.requests.last?.arguments.last }

    func testOnlyThumbsCount() {
        for text in ["👍", "👍🏻", "👍🏿", " 👍\u{FE0F} ", "👍👍👍"] { XCTAssertEqual(YesNo.read(text), true, text) }
        for text in ["👎", "👎🏽"] { XCTAssertEqual(YesNo.read(text), false, text) }
        for text in ["👌", "❤️", "👍👎", "👍 谢谢", ""] { XCTAssertNil(YesNo.read(text), text) }
    }

    func testTappingTheQuestionAnswersIt() async throws {
        for (thumb, value) in [("👍", "yes"), ("👍🏽", "yes"), ("👎", "no")] {
            let (harness, run, question) = try await asking()
            XCTAssertTrue(question.messageText.contains("👍"))
            await harness.tap(thumb, on: question.messageText.lowercased())
            await run.value
            let passed = await argument(harness)
            XCTAssertEqual(passed, value)
            // 历史里看得出是点赞回答的。
            let messages = await harness.core.history.messages(in: question.run ?? 0)
            XCTAssertEqual(messages.map(\.direction), [.received, .question, .answer, .sent])
            XCTAssertEqual(messages[2].text, thumb)
            XCTAssertEqual(messages[2].via, ChatMessage.tapped)
        }
    }

    func testSendingAThumbAnswersToo() async throws {
        let (harness, run, question) = try await asking()
        await harness.receive("👎🏽")
        await run.value
        let passed = await argument(harness)
        XCTAssertEqual(passed, "no")
        let answer = await harness.core.history.messages(in: question.run ?? 0).first { $0.direction == .answer }
        XCTAssertEqual(answer?.text, "👎🏽")
        XCTAssertNil(answer?.via)
    }

    func testAnswersWhetherToRun() async throws {
        let (harness, run, question) = try await asking { $0[script: "备份.sh"].asksFirst = true }
        XCTAssertEqual(question.kind, .confirm)
        await harness.tap("👎", on: question.messageText)
        await run.value
        let runs = await harness.core.history.runs(of: "备份.sh")
        XCTAssertEqual(runs.map(\.outcome), [.stopped])
        let requests = await harness.runner.requests
        XCTAssertTrue(requests.isEmpty)
    }

    /// 点在别处的、别人点的、不是 iMessage 的、太旧的，都不算回答。
    func testEverythingElseIsNotAnAnswer() async throws {
        let (harness, run, question) = try await asking()
        let before = await harness.core.history.latestMessages()
        await harness.tap("👍", on: "别的一条")
        await harness.tap("👍", on: "别的一条", from: Contact(name: "", handle: "+8613900139000"))
        let after = await harness.core.history.latestMessages()
        XCTAssertEqual(after, before)
        var blocked = await harness.core.history.events([.blocked])
        XCTAssertTrue(blocked.isEmpty)

        await harness.tap("👍", on: question.messageText, from: Harness.friend)
        await harness.tap("👍", on: question.messageText, from: Contact(name: "", handle: "+8613900139000"))
        await harness.core.messages.handle(Harness.message("👍", service: "SMS", tapped: question.messageText))
        await harness.core.messages.handle(Harness.message("👍", isGroup: true, tapped: question.messageText))
        blocked = await harness.core.history.events([.blocked])
        XCTAssertEqual(blocked.count, 3)
        await harness.tap("👍", on: question.messageText, date: Date(timeIntervalSinceNow: -3600))
        let last = await harness.sender.texts.last
        XCTAssertTrue(last?.contains("太旧") ?? false)

        let waiting = await harness.core.questions.questions
        XCTAssertEqual(waiting.map(\.id), [question.id])
        await harness.tap("👍", on: question.messageText)
        await run.value
        let passed = await argument(harness)
        XCTAssertEqual(passed, "yes")
    }

    func testTapsAreLimitedLikeMessages() async throws {
        let (harness, run, question) = try await asking { $0.messaging.messagesPerMinute = 1 }
        await harness.tap("👍", on: question.messageText)
        let last = await harness.sender.texts.last
        XCTAssertTrue(last?.contains("太快") ?? false)
        await harness.core.questions.decline(question.id)
        await run.value
    }

    func testOtherQuestionsNeedWords() async throws {
        let (harness, run, question) = try await asking("name text 叫什么？")
        XCTAssertFalse(question.messageText.contains("👍"))
        await harness.tap("👍", on: question.messageText)
        let waiting = await harness.core.questions.questions
        XCTAssertEqual(waiting.map(\.id), [question.id])
        await harness.receive("小红")
        await run.value
        let passed = await argument(harness)
        XCTAssertEqual(passed, "小红")
    }

    /// 几个问题同时在等，点在哪条上就回答哪条，不用编号。
    func testTheTapAnswersTheQuestionItIsOn() async throws {
        let center = QuestionCenter(file: nil)
        let me = Harness.owner.handle
        let answers = (1...2).map { number in
            Task { await center.ask(.parameter(yesNo), script: "a.sh", run: Int64(number), handle: me, timeout: 10) }
        }
        try await waitUntil { await center.questions.count == 2 }
        let questions = await center.questions
        for question in questions { await center.noteSent(question, as: "guid-\(question.id)") }
        let stranger = await center.receive(thumb: "👍", on: "guid-\(questions[1].id)", from: Harness.friend.handle)
        XCTAssertEqual(stranger, .notAnAnswer)
        let reply = await center.receive(thumb: "👍", on: "GUID-\(questions[1].id)", from: me)
        XCTAssertEqual(reply, .accepted(note: nil, run: questions[1].run))
        let left = await center.questions
        XCTAssertEqual(left.map(\.id), [questions[0].id])
        await center.decline(questions[0].id)
        for answer in answers { _ = await answer.value }
    }

    /// 答过以后再点，不会撤回已经运行的。同样的不用多说，改了主意就说一声。
    func testTappingAgainAfterwards() async throws {
        let (harness, run, question) = try await asking()
        await harness.receive("是")
        await run.value
        let before = await harness.sender.texts
        await harness.tap("👍", on: question.messageText)
        let same = await harness.sender.texts
        XCTAssertEqual(same, before)
        await harness.tap("👎", on: question.messageText)
        let last = await harness.sender.texts.last
        XCTAssertEqual(last, "#\(question.id) 已经不在等回答了。")
        let requests = await harness.runner.requests
        XCTAssertEqual(requests.count, 1)
    }

    func testTappingAnExpiredQuestionIsExplained() async throws {
        let center = QuestionCenter(file: nil)
        let me = Harness.owner.handle
        let answer = Task {
            await center.ask(.confirm, script: "a.sh", handle: me, timeout: 0.1) { await center.noteSent($0, as: "guid") }
        }
        let result = await answer.value
        XCTAssertEqual(result, .timedOut)
        let reply = await center.receive(thumb: "👎", on: "guid", from: me)
        XCTAssertEqual(reply, .unclear("#1 已经不在等回答了。"))
    }

    // MARK: 从数据库里走一遍

    /// 像"信息"那样，把发出去的写进数据库。
    private struct DatabaseSender: MessageSending {
        let path: String

        func send(_ message: OutgoingMessage) async throws {
            let database = try SQLiteDatabase(path: path, mode: .readWrite)
            try database.run(
                "INSERT INTO message (guid, text, service, date, is_from_me, is_sent) VALUES (?1, ?2, 'iMessage', ?3, 1, 1)",
                [.text(UUID().uuidString), .text(message.text), .integer(MessageReadingTests.nanoseconds(ago: 0))]
            )
            try database.run("INSERT INTO chat_message_join VALUES (1, ?1)", [.integer(database.lastInsertedRowID)])
        }
    }

    /// 发问、对方点赞、脚本接着运行，中间只靠数据库里的记录对上。
    func testWorksThroughTheMessagesDatabase() async throws {
        var settings = Harness.settings
        settings.allow([Harness.owner], "备份.sh")
        settings[script: "备份.sh"].asksFirst = true
        let paths = AppPaths(root: URL(fileURLWithPath: "/tmp/bs-\(UUID().uuidString.prefix(8))", isDirectory: true))
        try paths.prepare()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        try Data("#!/bin/bash\n# @command 备份\n".utf8).write(to: paths.scriptsDirectory.appendingPathComponent("备份.sh"))
        let path = paths.root.appendingPathComponent("chat.db").path
        try MessageReadingTests.execute(MessageReadingTests.schema, at: path)

        let runner = FakeRunner()
        let core = BubbleCore(settings: settings, dependencies: .init(
            paths: paths, runner: runner, source: ChatDatabase(path: path), sender: DatabaseSender(path: path),
            historyFile: nil, confirmationTimeout: 2, secrets: InMemorySecretStore(), makeLLM: { _ in FakeLLM() }
        ))
        await core.messages.pollOnce()
        let now = MessageReadingTests.nanoseconds(ago: 0)
        try MessageReadingTests.execute("""
        INSERT INTO message (guid, text, handle_id, service, date) VALUES ('ask', '备份', 1, 'iMessage', \(now));
        INSERT INTO chat_message_join SELECT 1, ROWID FROM message WHERE guid = 'ask';
        """, at: path)
        let command = await core.messages.pollOnce()
        XCTAssertEqual(command.count, 1)
        try await waitUntil { await core.questions.questions.count == 1 }

        let database = try SQLiteDatabase(path: path, mode: .readWrite)
        var guid = ""
        try await waitUntil {
            guid = (try? database.all("SELECT guid FROM message WHERE text LIKE '要运行%'", []) { $0.text(0) ?? "" }.first) ?? ""
            return guid.isEmpty ? false : await core.questions.canTap(guid)
        }
        try MessageReadingTests.execute("""
        INSERT INTO message (guid, text, handle_id, service, date, associated_message_type, associated_message_guid)
            VALUES ('tap', '赞了“要运行”', 1, 'iMessage', \(now), 2001, 'p:0/\(guid)');
        INSERT INTO chat_message_join SELECT 1, ROWID FROM message WHERE guid = 'tap';
        """, at: path)
        for task in await core.messages.pollOnce() + command { await task.value }
        let runs = await core.history.runs(of: "备份.sh")
        XCTAssertEqual(runs.map(\.outcome), [.success])
        let sent = await core.history.messages(in: runs.first?.id ?? 0).filter { $0.direction == .sent }
        XCTAssertEqual(sent.map(\.text), ["ok"])
    }
}
