import XCTest
@testable import AgentCore

final class MessageRouterTests: XCTestCase {
    private func scripts(_ list: [(String, MessageTrigger.Kind, [String])]) -> [String: ScriptSettings] {
        var result: [String: ScriptSettings] = [:]
        for (name, kind, words) in list {
            var settings = ScriptSettings()
            settings.message = MessageTrigger(kind: kind, words: words)
            result[name] = settings
        }
        return result
    }

    func testCommandsKeywordsAndEverythingElse() {
        var all = scripts([
            ("备份.sh", .command, ["备份", "/backup"]), ("天气.sh", .keyword, ["天气", "明天天气"]),
            ("空气.sh", .keyword, ["空气"]), ("聊天.sh", .anything, [])
        ])
        func match(_ text: String) -> String? {
            MessageRouter.match(text, in: all).map { "\($0.script)|\($0.command ?? "")|\($0.text)" }
        }
        XCTAssertEqual(match("备份"), "备份.sh|备份|")
        XCTAssertEqual(match("／备份  照片 7"), "备份.sh|备份|照片 7")
        XCTAssertEqual(match("BACKUP x"), "备份.sh|/backup|x")
        // 只是开头几个字一样，不算指令。
        XCTAssertEqual(match("备份了没有"), "聊天.sh||备份了没有")
        XCTAssertEqual(match("今天天气怎么样，空气好吗"), "天气.sh||今天天气怎么样，空气好吗")
        XCTAssertEqual(match("你好"), "聊天.sh||你好")
        // 后面直接跟着时间，没空格也认；别的话不认。
        XCTAssertEqual(match("备份2小时"), "备份.sh|备份|2小时")
        XCTAssertEqual(match("/备份18：30 照片"), "备份.sh|备份|18:30 照片")
        XCTAssertEqual(match("备份3天前的吗"), "聊天.sh||备份3天前的吗")
        // 斜杠开头写错了，不能当成聊天。
        XCTAssertNil(match("/备分"))
        all["聊天.sh"]?.isEnabled = false
        XCTAssertNil(match("你好"))
    }

    func testArguments() {
        let text = ScriptParameter(name: "内容")
        let number = ScriptParameter(name: "数", kind: .number)
        XCTAssertEqual(MessageRouter.arguments(from: "a 'b c' d", for: []), ["a", "b c", "d"])
        XCTAssertEqual(MessageRouter.arguments(from: "没配对的\" x", for: []), ["没配对的\" x"])
        // 最后一个参数是文字时，剩下的整段都给它。
        XCTAssertEqual(MessageRouter.arguments(from: "echo \"a  b\" | wc", for: [text]), ["echo \"a  b\" | wc"])
        XCTAssertEqual(MessageRouter.arguments(from: "3  去 接 孩子", for: [number, text]), ["3", "去 接 孩子"])
        XCTAssertEqual(MessageRouter.arguments(from: "\"整段 引号\"", for: [text]), ["整段 引号"])
        XCTAssertEqual(MessageRouter.arguments(from: "", for: [text]), [])
    }
}

/// 从收到消息到回复，用假的执行。
final class MessageCenterTests: XCTestCase {
    private func harness(_ change: (inout AppSettings) -> Void = { _ in }) throws -> Harness {
        var settings = Harness.settings
        settings.allow([Harness.owner], "备份.sh", words: ["备份"])
        change(&settings)
        let harness = try Harness(settings: settings)
        try harness.add("备份.sh", "#!/bin/bash\n# 备份文稿\n")
        addTeardownBlock { harness.cleanUp() }
        return harness
    }

    func testRunsTheScriptAndSendsItsOutput() async throws {
        let harness = try harness()
        await harness.runner.setResult(ProcessResult(exitCode: 0, output: "备好了\n"))
        await harness.receive("备份 “a b” ; rm")
        let request = await harness.runner.requests.first
        XCTAssertEqual(request?.executable.path, "/bin/bash")
        // 参数原样传给脚本，分号不会被当成命令分隔。
        XCTAssertEqual(request.map { Array($0.arguments.dropFirst()) }, ["a b", ";", "rm"])
        let environment = request?.environment ?? [:]
        XCTAssertEqual(environment["BUBBLE_RUN"], "message")
        XCTAssertEqual(environment["BUBBLE_PERSON"], "我")
        XCTAssertEqual(environment["BUBBLE_MESSAGE"], "备份 “a b” ; rm")
        XCTAssertTrue(environment["PATH"]?.hasPrefix(harness.paths.toolsDirectory.path + ":/custom/bin:") ?? false)
        XCTAssertTrue(environment["PATH"]?.contains("/opt/homebrew/bin") ?? false)
        let sent = await harness.sender.sent
        XCTAssertEqual(sent, [OutgoingMessage(recipient: Harness.owner.handle, chatGUID: "any;-;\(Harness.owner.handle)", text: "备好了")])
        let run = await harness.core.history.runs(of: "备份.sh").first
        XCTAssertEqual(run?.origin, .message)
        XCTAssertEqual(run?.person, "我")
        let messages = await harness.core.history.messages(in: run?.id ?? 0)
        XCTAssertEqual(messages.map(\.text), ["备份 “a b” ; rm", "备好了"])
    }

    func testStrangersSMSAndGroupsAreIgnoredSilently() async throws {
        let harness = try harness()
        await harness.core.messages.handle(Harness.message("备份", from: "+8613900139000"))
        await harness.core.messages.handle(Harness.message("备份", service: "SMS"))
        await harness.core.messages.handle(Harness.message("备份", service: "RCS"))
        await harness.core.messages.handle(Harness.message("备份", isGroup: true))
        let sent = await harness.sender.sent
        let requests = await harness.runner.requests
        XCTAssertTrue(sent.isEmpty && requests.isEmpty)
        let blocked = await harness.core.history.events([.blocked])
        XCTAssertEqual(blocked.count, 4)
        // 别人发来的内容不留底。
        XCTAssertFalse(blocked.contains { $0.text.contains("备份") })
    }

    func testEveryScriptHasItsOwnList() async throws {
        let harness = try harness()
        await harness.receive("备份", from: Harness.friend)
        let requests = await harness.runner.requests
        XCTAssertTrue(requests.isEmpty)
        let texts = await harness.sender.texts
        XCTAssertTrue(texts.first?.contains("你不能用") ?? false)
        // 关掉的脚本等于没有。
        var settings = Harness.settings
        settings.allow([Harness.owner], "备份.sh", words: ["备份"])
        settings[script: "备份.sh"].isEnabled = false
        await harness.core.update(settings)
        await harness.receive("/备份")
        let none = await harness.runner.requests
        XCTAssertTrue(none.isEmpty)
    }

    func testNothingIsReadUntilReceivingIsOn() async throws {
        let harness = try harness { $0.messaging.isReceiving = false }
        await harness.receive("备份")
        let requests = await harness.runner.requests
        XCTAssertTrue(requests.isEmpty)
        await harness.source.add(Harness.message("备份", rowID: 9))
        for task in await harness.core.messages.pollOnce() { await task.value }
        let after = await harness.runner.requests
        XCTAssertTrue(after.isEmpty)
        // 不收消息时照样能发，只是没法确认送达。
        let receipt = await harness.core.messenger.send("x", to: Harness.owner.handle, because: .expected)
        XCTAssertEqual(receipt.status, .unconfirmed)
    }

    func testOnlyMessagesAfterTheFirstLookCount() async throws {
        let harness = try harness()
        await harness.source.add(Harness.message("备份", rowID: 7))
        for task in await harness.core.messages.pollOnce() { await task.value }
        var requests = await harness.runner.requests
        XCTAssertTrue(requests.isEmpty)
        await harness.source.add(Harness.message("备份", rowID: 8))
        for task in await harness.core.messages.pollOnce() { await task.value }
        requests = await harness.runner.requests
        XCTAssertEqual(requests.count, 1)
        // 数据库被重置，编号变小，也不会漏掉或重跑。
        await harness.source.setLatest(3)
        for task in await harness.core.messages.pollOnce() { await task.value }
        await harness.source.add(Harness.message("备份", rowID: 4))
        for task in await harness.core.messages.pollOnce() { await task.value }
        requests = await harness.runner.requests
        XCTAssertEqual(requests.count, 2)
    }

    func testRepeatsOldMessagesAndFloods() async throws {
        let harness = try harness { $0.messaging.messagesPerMinute = 2 }
        let message = Harness.message("备份")
        await harness.core.messages.handle(message)
        await harness.core.messages.handle(message)
        var requests = await harness.runner.requests
        XCTAssertEqual(requests.count, 1)
        for _ in 0..<3 { await harness.core.messages.handle(Harness.message("备份", date: Date().addingTimeInterval(-3600))) }
        for _ in 0..<5 { await harness.receive("备份") }
        requests = await harness.runner.requests
        XCTAssertEqual(requests.count, 2)
        let texts = await harness.sender.texts
        XCTAssertEqual(texts.filter { $0.contains("太旧") }.count, 1)
        XCTAssertEqual(texts.filter { $0.contains("太快") }.count, 1)
    }

    func testOwnMessagesComingBackDoNotTriggerAnything() async throws {
        let harness = try harness { $0.allow([Harness.owner], "聊天.sh", words: [], kind: .anything) }
        try harness.add("聊天.sh")
        await harness.runner.setResult(ProcessResult(exitCode: 0, output: "你好呀"))
        await harness.receive("你好")
        // 和自己聊天时，刚发的回复会再收到一次。
        await harness.receive("你好呀")
        await harness.receive("你好呀 ")
        let requests = await harness.runner.requests
        XCTAssertEqual(requests.count, 1)
    }

    func testLongReplyContinues() async throws {
        let harness = try harness()
        await harness.runner.setResult(ProcessResult(exitCode: 0, output: String(repeating: "x", count: 2000)))
        await harness.receive("备份")
        await harness.receive("更多")
        await harness.receive("更多")
        let texts = await harness.sender.texts
        XCTAssertTrue(texts[0].contains("还有 500 字"))
        XCTAssertEqual(texts[1], String(repeating: "x", count: 500))
        // 发完以后"更多"就是普通消息。
        XCTAssertTrue(texts.last?.contains("能用的指令") ?? false)
    }

    func testHintsForUnknownMessages() async throws {
        let harness = try harness()
        await harness.receive("/没有的")
        await harness.receive("在吗")
        await harness.receive("还在吗")
        // 小明什么都不能用，和他是在正常聊天，不打扰。
        await harness.receive("晚上吃什么", from: Harness.friend)
        let sent = await harness.sender.sent
        XCTAssertEqual(sent.count, 2)
        XCTAssertTrue(sent[0].text.hasPrefix("没有这个指令。"))
        XCTAssertTrue(sent[1].text.contains("备份：备份文稿"))
        XCTAssertTrue(sent.allSatisfy { $0.recipient == Harness.owner.handle })
    }

    func testTheChatHoldsEverythingBothWays() async throws {
        let harness = try harness { $0.messaging.messagesPerMinute = 7 }
        let me = Harness.owner.peer
        func chat(_ peer: Peer = Harness.owner.peer) async -> [String] {
            await harness.core.history.chat(with: peer.id!).map { entry in
                switch entry {
                case .message(let message): return "\(message.direction.rawValue) \(message.text.prefix(6))\(message.problem.map { "（\($0)）" } ?? "")"
                case .run(let run): return "运行 \(run.script)"
                }
            }
        }
        await harness.receive("/没有的")
        await harness.runner.setResult(ProcessResult(exitCode: 0, output: String(repeating: "x", count: 2000)))
        await harness.receive("备份")
        await harness.receive("更多")
        await harness.core.messages.handle(Harness.message("备份", date: Date().addingTimeInterval(-3600)))
        var lines = await chat()
        XCTAssertEqual(lines, [
            "received /没有的", "sent 没有这个指令", "received 备份", "运行 备份.sh", "sent xxxxxx", "received 更多", "sent xxxxxx",
            "received 备份（太旧了，没有处理）", "sent Mac 刚恢"
        ])
        // 记的是实际发出去的样子，长的分成两条。
        let parts = await harness.core.history.chat(with: me.id!).compactMap { entry -> String? in
            guard case .message(let message) = entry, message.text.hasPrefix("x") else { return nil }
            return message.text
        }
        let texts = await harness.sender.texts
        XCTAssertEqual(parts, texts.filter { $0.hasPrefix("x") })

        // 脚本被拿走了，收到的和回复的也都在。
        try FileManager.default.removeItem(at: harness.paths.scriptsDirectory.appendingPathComponent("备份.sh"))
        await harness.sender.fail(with: .noAccount)
        await harness.receive("备份")
        lines = await chat()
        XCTAssertEqual(Array(lines.suffix(3).prefix(2)), ["received 备份", "运行 备份.sh"])
        XCTAssertTrue(lines.last?.contains("没有启用 iMessage 账号") ?? false, lines.last ?? "")

        // 没有允许的人发来的，只在和他的对话里。
        await harness.sender.fail(with: nil)
        await harness.receive("备份", from: Harness.friend)
        lines = await chat(Harness.friend.peer)
        XCTAssertEqual(lines, ["received 备份（没有允许这个人用“备份.sh”）", "sent 你不能用“备"])
        let strangers = await harness.core.history.latestMessages()
        XCTAssertEqual(strangers.count, 2)
    }

    func testCardsAreSentAsText() async throws {
        let harness = try harness()
        let json = "{\"title\": \"磁盘\", \"items\": [{\"type\": \"stat\", \"label\": \"剩余\", \"value\": \"9 GB\"}]}"
        await harness.runner.setResult(ProcessResult(exitCode: 0, output: json, errorOutput: "提醒"))
        await harness.receive("备份")
        let texts = await harness.sender.texts
        XCTAssertEqual(texts, ["磁盘\n剩余：9 GB"])
    }

    func testEmptyAndFailedResults() async throws {
        let harness = try harness()
        await harness.runner.setResult(ProcessResult(exitCode: 0, output: " \n"))
        await harness.receive("备份")
        await harness.runner.setResult(ProcessResult(exitCode: 2, output: "一半", errorOutput: "坏了"))
        await harness.receive("备份")
        let texts = await harness.sender.texts
        XCTAssertEqual(texts, ["完成，没有输出。", "失败，退出码 2。\n一半\n坏了"])
    }
}
