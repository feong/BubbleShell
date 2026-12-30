import XCTest
@testable import AgentCore

final class EngineTests: XCTestCase {
    func testWhitelistedSenderGetsAnswer() async throws {
        let harness = try Harness()
        await harness.engine.handle(Harness.message("/status"))
        let sent = await harness.sender.sent
        XCTAssertEqual(sent, [OutgoingMessage(recipient: Harness.owner, chatGUID: "any;-;\(Harness.owner)", text: "状态正常")])
    }

    func testStrangersSMSAndGroupsAreIgnoredSilently() async throws {
        let harness = try Harness()
        await harness.engine.handle(Harness.message("/sh id", from: "+8613900139000"))
        await harness.engine.handle(Harness.message("/sh id", service: "SMS"))
        await harness.engine.handle(Harness.message("/sh id", service: "RCS"))
        await harness.engine.handle(Harness.message("/sh id", isGroup: true))
        let sent = await harness.sender.sent
        let commands = await harness.runner.requests
        XCTAssertTrue(sent.isEmpty)
        XCTAssertTrue(commands.isEmpty)
        let blocked = await harness.history.entries(in: .problems)
        XCTAssertEqual(blocked.count, 4)
        // 别人发来的内容不留底。
        XCTAssertFalse(blocked.contains { $0.text.contains("/sh id") || $0.detail != nil })
    }

    func testPermissionIsRequired() async throws {
        let harness = try Harness(configuration: Harness.configuration(permissions: [.query, .schedule]))
        await harness.engine.handle(Harness.message("/sh id"))
        await harness.engine.handle(Harness.message("/in 10m /sh id"))
        let commands = await harness.runner.requests
        XCTAssertTrue(commands.isEmpty)
        let texts = await harness.sender.texts
        XCTAssertTrue(texts.allSatisfy { $0.contains("执行命令") })
        let tasks = await harness.scheduler.list()
        XCTAssertTrue(tasks.isEmpty)
    }

    func testNewContactsCannotRunCommandsByDefault() {
        XCTAssertFalse(Contact(name: "a", handle: Harness.owner).permissions.contains(.shell))
    }

    func testShellCommandRunsAndReplies() async throws {
        let harness = try Harness()
        await harness.runner.setResult(ProcessResult(exitCode: 0, output: "hello\n"))
        await harness.engine.handle(Harness.message("/sh echo “hello”"))
        let requests = await harness.runner.requests
        XCTAssertEqual(requests.first?.arguments, ["-l", "-c", "echo \"hello\""])
        let texts = await harness.sender.texts
        XCTAssertEqual(texts, ["hello"])
    }

    func testResultDescriptions() {
        func describe(_ code: Int32, _ output: String, _ ending: ProcessResult.Ending = .exited) -> String {
            AgentEngine.describe(ProcessResult(exitCode: code, output: output, ending: ending), timeout: 5)
        }
        XCTAssertEqual(describe(0, ""), "完成，没有输出。")
        XCTAssertEqual(describe(2, "bad"), "失败，退出码 2。\nbad")
        XCTAssertEqual(describe(15, "", .timedOut), "超过 5 秒，已停止。")
        XCTAssertEqual(describe(15, "一半", .cancelled), "已停止。\n一半")
    }

    func testSameMessageRunsOnce() async throws {
        let harness = try Harness()
        let message = Harness.message("/sh date")
        await harness.engine.handle(message)
        await harness.engine.handle(message)
        let requests = await harness.runner.requests
        XCTAssertEqual(requests.count, 1)
    }

    func testOldMessagesAreNotExecuted() async throws {
        let harness = try Harness()
        for _ in 0..<3 { await harness.engine.handle(Harness.message("/sh reboot", date: Date().addingTimeInterval(-3600))) }
        let requests = await harness.runner.requests
        XCTAssertTrue(requests.isEmpty)
        let texts = await harness.sender.texts
        XCTAssertEqual(texts.count, 1)
    }

    func testMasterSwitch() async throws {
        var configuration = Harness.configuration()
        configuration.remoteControlEnabled = false
        let harness = try Harness(configuration: configuration)
        await harness.engine.handle(Harness.message("/status"))
        let sent = await harness.sender.sent
        XCTAssertTrue(sent.isEmpty)
    }

    func testRateLimit() async throws {
        var configuration = Harness.configuration()
        configuration.commandsPerMinute = 2
        let harness = try Harness(configuration: configuration)
        for _ in 0..<5 { await harness.engine.handle(Harness.message("/status")) }
        let texts = await harness.sender.texts
        XCTAssertEqual(texts.filter { $0 == "状态正常" }.count, 2)
        XCTAssertEqual(texts.count, 3)
    }

    func testLongReplyContinuesWithMore() async throws {
        let harness = try Harness()
        await harness.runner.setResult(ProcessResult(exitCode: 0, output: String(repeating: "x", count: 2000)))
        await harness.engine.handle(Harness.message("/sh cat big"))
        await harness.engine.handle(Harness.message("/more"))
        await harness.engine.handle(Harness.message("/more"))
        let texts = await harness.sender.texts
        XCTAssertEqual(texts.count, 3)
        XCTAssertTrue(texts[0].contains("还有 500 字"))
        XCTAssertEqual(texts[1], String(repeating: "x", count: 500))
        XCTAssertEqual(texts[2], "没有更多内容了。")
    }

    func testHistoryIsNotExecutedOnFirstRun() async throws {
        let harness = try Harness()
        await harness.source.add(Harness.message("/sh old", rowID: 7))
        for task in await harness.engine.pollOnce() { await task.value }
        await harness.source.add(Harness.message("/status", rowID: 8))
        for task in await harness.engine.pollOnce() { await task.value }
        let requests = await harness.runner.requests
        XCTAssertTrue(requests.isEmpty)
        let texts = await harness.sender.texts
        XCTAssertEqual(texts, ["状态正常"])
    }

    func testCursorRecoversWhenDatabaseIsReset() async throws {
        let harness = try Harness()
        await harness.source.setLatest(1000)
        _ = await harness.engine.pollOnce()
        await harness.source.setLatest(3)
        _ = await harness.engine.pollOnce()
        await harness.source.add(Harness.message("/status", rowID: 4))
        for task in await harness.engine.pollOnce() { await task.value }
        let texts = await harness.sender.texts
        XCTAssertEqual(texts, ["状态正常"])
    }

    // MARK: 定时任务

    func testReminderAndScheduledCommand() async throws {
        let harness = try Harness()
        await harness.engine.handle(Harness.message("/in 10m 关火"))
        await harness.engine.handle(Harness.message("/every 10m /status"))
        for task in await harness.engine.runDueTasks(now: Date().addingTimeInterval(601)) { await task.value }
        let texts = await harness.sender.texts
        XCTAssertEqual(texts.count, 4)
        XCTAssertTrue(texts.contains("提醒：关火"))
        XCTAssertTrue(texts.contains("定时任务 #2\n状态正常"))
    }

    func testScheduledTaskStopsWhenPermissionIsRevoked() async throws {
        let harness = try Harness()
        await harness.engine.handle(Harness.message("/in 10m /sh id"))
        await harness.engine.update(Harness.configuration(permissions: [.query]))
        for task in await harness.engine.runDueTasks(now: Date().addingTimeInterval(601)) { await task.value }
        let requests = await harness.runner.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testScheduledTaskStopsWhenOwnerIsRemoved() async throws {
        let harness = try Harness()
        await harness.engine.handle(Harness.message("/in 10m /sh id"))
        await harness.engine.update(AgentConfiguration())
        for task in await harness.engine.runDueTasks(now: Date().addingTimeInterval(601)) { await task.value }
        let requests = await harness.runner.requests
        let sent = await harness.sender.sent
        XCTAssertTrue(requests.isEmpty)
        XCTAssertEqual(sent.count, 1)
    }

    func testSavingTaskFromTheWindow() async throws {
        let harness = try Harness(configuration: Harness.configuration(permissions: [.query]))
        let task = try await harness.engine.saveTask(id: nil, owner: Harness.owner, action: "/status", spec: .every(seconds: 60))
        let changed = try await harness.engine.saveTask(id: task.id, owner: Harness.owner, action: "喝水", spec: .every(seconds: 120))
        XCTAssertEqual(changed.id, task.id)
        let tasks = await harness.scheduler.list()
        XCTAssertEqual(tasks.map(\.action), ["喝水"])
        XCTAssertEqual(tasks.map(\.spec), [.every(seconds: 120)])

        for (owner, action) in [(Harness.owner, "/sh id"), ("+8613900139000", "/status"), (Harness.owner, "/nothing"), (Harness.owner, "/help")] {
            do {
                _ = try await harness.engine.saveTask(id: nil, owner: owner, action: action, spec: .every(seconds: 60))
                XCTFail("不该保存成功：\(action)")
            } catch { XCTAssertTrue(error is TaskError) }
        }
    }

    func testRunTaskNowSendsResultAndKeepsSchedule() async throws {
        let harness = try Harness()
        let task = try await harness.engine.saveTask(id: nil, owner: Harness.owner, action: "/status", spec: .every(seconds: 3600))
        await harness.engine.runTaskNow(task)
        let texts = await harness.sender.texts
        XCTAssertEqual(texts, ["定时任务 #1\n状态正常"])
        let tasks = await harness.scheduler.list()
        XCTAssertEqual(tasks, [task])
    }

    // MARK: 窗口里操作

    func testWindowCommandsAnswerInPlaceAndSendNothing() async throws {
        var configuration = Harness.configuration()
        configuration.remoteControlEnabled = false
        let harness = try Harness(configuration: configuration)
        let status = await harness.engine.runFromWindow("/status")
        XCTAssertEqual(status, "状态正常")
        let output = await harness.engine.runFromWindow("/sh id")
        XCTAssertEqual(output, "ok")
        let schedule = await harness.engine.runFromWindow("/in 10m 关火")
        XCTAssertTrue(schedule.contains("“定时任务”页"))
        let sent = await harness.sender.sent
        XCTAssertTrue(sent.isEmpty)
    }

    func testLongWindowOutputIsNotCut() async throws {
        let harness = try Harness()
        await harness.runner.setResult(ProcessResult(exitCode: 0, output: String(repeating: "x", count: 5000)))
        let output = await harness.engine.runFromWindow("/sh cat big")
        XCTAssertEqual(output.count, 5000)
    }

    // MARK: 历史

    func testWindowQueriesAreRecordedOnce() async throws {
        let harness = try Harness()
        _ = await harness.engine.runFromWindow("/status")
        _ = await harness.engine.runFromWindow("/sh id")
        _ = await harness.engine.runFromWindow("/help")
        let entries = await harness.history.entries()
        XCTAssertEqual(entries.map(\.text), ["id", "/status"])
        XCTAssertEqual(entries.last?.detail, "状态正常")
    }

    func testHistoryKeepsFullOutputEvenWhenReplyIsCut() async throws {
        let harness = try Harness()
        await harness.runner.setResult(ProcessResult(exitCode: 0, output: String(repeating: "x", count: 2000)))
        await harness.engine.handle(Harness.message("/sh cat big"))
        let commands = await harness.history.entries(in: .commands)
        XCTAssertEqual(commands.map(\.text), ["cat big"])
        XCTAssertEqual(commands.first?.detail?.count, 2000)
        XCTAssertEqual(commands.first?.outcome, .success)
        XCTAssertEqual(commands.first?.peer, "我")
        let messages = await harness.history.entries(in: .messages)
        XCTAssertEqual(messages.map(\.kind), [.sent, .received])
    }

    func testHistoryRecordsFailuresAndConversations() async throws {
        var configuration = Harness.configuration()
        configuration.llm.enabled = true
        let harness = try Harness(configuration: configuration)
        await harness.runner.setResult(ProcessResult(exitCode: 1, output: "no"))
        await harness.engine.handle(Harness.message("/sh bad"))
        await harness.engine.handle(Harness.message("你好"))
        let command = await harness.history.entries(in: .commands).first
        XCTAssertEqual(command?.outcome, .failed)
        let conversation = await harness.history.entries(in: .ai).first
        XCTAssertEqual(conversation?.text, "你好")
        XCTAssertEqual(conversation?.detail, "回答：你好")
    }

    // MARK: 脚本

    func testScriptsRunByNameOnly() async throws {
        let harness = try Harness()
        let script = harness.scripts.appendingPathComponent("备份.sh")
        try Data("#!/bin/bash\n# 备份文稿\necho done\n".utf8).write(to: script)
        await harness.engine.handle(Harness.message("/scripts"))
        await harness.engine.handle(Harness.message("/run 备份 “a b” ; rm"))
        await harness.engine.handle(Harness.message("/run ../../bin/ls"))
        let requests = await harness.runner.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.executable.path, "/bin/bash")
        // 参数原样传给脚本，分号不会被当成命令分隔。
        XCTAssertEqual(requests.first.map { Array($0.arguments.dropFirst()) }, ["a b", ";", "rm"])
        let texts = await harness.sender.texts
        XCTAssertEqual(texts.first, "· 备份.sh：备份文稿")
        XCTAssertTrue(texts.last?.contains("没有叫") ?? false)
    }

    // MARK: 大模型

    func testConversationKeepsContextUntilReset() async throws {
        var configuration = Harness.configuration()
        configuration.llm.enabled = true
        let harness = try Harness(configuration: configuration)
        await harness.engine.handle(Harness.message("第一句"))
        await harness.engine.handle(Harness.message("/ai 第二句"))
        await harness.engine.handle(Harness.message("/new"))
        await harness.engine.handle(Harness.message("第三句"))
        let received = await harness.llm.received
        XCTAssertEqual(received.map(\.count), [1, 3, 1])
        let texts = await harness.sender.texts
        XCTAssertEqual(texts, ["回答：第一句", "回答：第二句", "已开始新对话。", "回答：第三句"])
    }

    func testPlainTextWithoutModelShowsHint() async throws {
        let harness = try Harness()
        await harness.engine.handle(Harness.message("你好"))
        let texts = await harness.sender.texts
        XCTAssertEqual(texts, ["发 /help 看能用的指令。"])
    }
}
