import XCTest
@testable import AgentCore

final class RunTests: XCTestCase {
    private let backup = """
    #!/bin/bash
    # 备份
    # @param folder choice 哪个文件夹？ 文稿 照片
    # @param days number 保留几天？ default=7
    # @param note text 备注？
    """

    private func harness(_ change: (inout AppSettings) -> Void = { _ in }) throws -> Harness {
        var settings = Harness.settings
        settings.allow([Harness.owner, Harness.friend], "备份.sh")
        change(&settings)
        let harness = try Harness(settings: settings)
        try harness.add("备份.sh", backup, command: "备份")
        try harness.add("a.sh", command: "清理")
        addTeardownBlock { harness.cleanUp() }
        return harness
    }

    // MARK: 缺参数就问

    func testMissingParametersAreAskedOnThePhone() async throws {
        let harness = try harness()
        let run = Task { await harness.receive("备份", from: Harness.friend) }
        let first = try await harness.nextQuestion()
        XCTAssertEqual(first.handle, Harness.friend.handle)
        await harness.receive("桌面", from: Harness.friend)
        await harness.receive("2", from: Harness.friend)
        _ = try await harness.nextQuestion(after: first.id)
        await harness.receive("$(rm -rf ~); 'x'", from: Harness.friend)
        await run.value

        let requests = await harness.runner.requests
        XCTAssertEqual(requests.count, 1)
        // 回答原样作为一个参数传过去，不会变成命令。
        XCTAssertEqual(requests.first.map { Array($0.arguments.suffix(3)) }, ["照片", "7", "$(rm -rf ~); 'x'"])
        let texts = await harness.sender.texts
        XCTAssertTrue(texts.contains { $0.contains("哪个文件夹？") && $0.contains("2. 照片") })
        XCTAssertTrue(texts.contains { $0.contains("要从这几个里选") })
        XCTAssertEqual(texts.last, "ok")
        let record = await harness.core.history.runs(of: "备份.sh").first
        XCTAssertEqual(record?.outcome, .success)
        XCTAssertTrue(record?.arguments.hasPrefix("照片 7") ?? false)
        let messages = await harness.core.history.messages(in: record?.id ?? 0)
        XCTAssertEqual(messages.map(\.direction), [.received, .question, .answer, .question, .answer, .sent])
    }

    func testGivenArgumentsAreNotAskedAgain() async throws {
        let harness = try harness()
        await harness.receive("备份 1 30 都 要")
        let requests = await harness.runner.requests
        XCTAssertEqual(requests.first.map { Array($0.arguments.suffix(3)) }, ["文稿", "30", "都 要"])
    }

    func testManualRunAsksOnlyOnTheMac() async throws {
        let harness = try harness()
        let run = Task { await harness.core.runs.run(.init(script: "备份", arguments: ["照片", "", ""], origin: .manual)) }
        let question = try await harness.nextQuestion()
        XCTAssertNil(question.handle)
        let isWaiting = await harness.core.runs.active.first?.isWaiting
        XCTAssertEqual(isWaiting, true)
        await harness.core.questions.decline(question.id)
        let report = await run.value
        XCTAssertEqual(report.outcome, .stopped)
        let sent = await harness.sender.sent
        XCTAssertTrue(sent.isEmpty)
        let left = await harness.core.runs.active
        XCTAssertTrue(left.isEmpty)
    }

    func testRemovedContactIsNotWaitedFor() async throws {
        let harness = try harness()
        let run = Task { await harness.receive("备份", from: Harness.friend) }
        _ = try await harness.nextQuestion()
        var settings = Harness.settings
        settings.remove(Harness.friend)
        await harness.core.update(settings)
        await run.value
        let requests = await harness.runner.requests
        XCTAssertTrue(requests.isEmpty)
    }

    // MARK: 先询问

    func testAsksTheOwnerBeforeAutomaticRuns() async throws {
        let schedule = ScriptSchedule(spec: .every(seconds: 3600))
        let harness = try harness {
            $0[script: "a.sh"].asksFirst = true
            $0[script: "a.sh"].schedules = [schedule]
            $0.allow([Harness.friend], "a.sh")
        }
        // 自己点运行就是同意，不再问。
        _ = await harness.core.runs.run(.init(script: "a.sh", origin: .manual))
        var requests = await harness.runner.requests
        XCTAssertEqual(requests.count, 1)

        let refused = Task { await harness.core.runNow(schedule, of: "a.sh") }
        let first = try await harness.nextQuestion()
        XCTAssertEqual(first.kind, .confirm)
        XCTAssertEqual(first.handle, Harness.owner.handle)
        await harness.receive("否")
        await refused.value
        requests = await harness.runner.requests
        XCTAssertEqual(requests.count, 1)
        let stopped = await harness.core.history.runs(of: "a.sh").first
        XCTAssertEqual(stopped?.outcome, .stopped)

        // 别人发的消息触发时，问的也是我，不是他。
        let agreed = Task { await harness.receive("清理", from: Harness.friend) }
        let second = try await harness.nextQuestion(after: first.id)
        XCTAssertEqual(second.handle, Harness.owner.handle)
        await harness.receive("好", from: Harness.friend)
        let stillWaiting = await harness.core.questions.questions.count
        XCTAssertEqual(stillWaiting, 1)
        await harness.receive("可以")
        await agreed.value
        requests = await harness.runner.requests
        XCTAssertEqual(requests.count, 2)
        let last = await harness.sender.sent.last
        XCTAssertEqual(last?.recipient, Harness.friend.handle)
        XCTAssertEqual(last?.text, "ok")
    }

    // MARK: 定时

    func testOnlyFailedSchedulesAreReported() async throws {
        let schedule = ScriptSchedule(spec: .every(seconds: 60), arguments: ["x y"])
        let harness = try harness { $0[script: "a.sh"].schedules = [schedule] }
        await harness.core.update(harness.settingsForTests { $0[script: "a.sh"].schedules = [schedule] })
        for task in await harness.core.runDue(now: Date().addingTimeInterval(61)) { await task.value }
        let request = await harness.runner.requests.first
        XCTAssertEqual(request?.arguments.last, "x y")
        XCTAssertEqual(request?.environment?["BUBBLE_RUN"], "schedule")
        var texts = await harness.sender.texts
        XCTAssertEqual(texts, [])
        // 成功的由脚本自己发，失败了脚本说不了，由 app 来说。
        await harness.runner.setResult(ProcessResult(exitCode: 1, output: "", errorOutput: "坏了"))
        await harness.core.runNow(schedule, of: "a.sh")
        texts = await harness.sender.texts
        XCTAssertEqual(texts, ["“a.sh”\n失败，退出码 1。\n坏了"])
        // 错过的记一笔，不补跑。
        for task in await harness.core.runDue(now: Date().addingTimeInterval(100_000)) { await task.value }
        let count = await harness.runner.requests.count
        XCTAssertEqual(count, 2)
        let missed = await harness.core.history.runs(of: "a.sh").first
        XCTAssertEqual(missed?.outcome, .stopped)
        XCTAssertTrue(missed?.output?.contains("错过") ?? false)
    }

    /// 一分钟一次的一直失败，不会每分钟都发一条。
    func testRepeatedFailuresAreReportedOnceInAWhile() async throws {
        let schedule = ScriptSchedule(spec: .every(seconds: 60))
        let harness = try harness { $0[script: "a.sh"].schedules = [schedule] }
        await harness.core.scheduler.update(harness.settingsForTests { $0[script: "a.sh"].schedules = [schedule] })
        await harness.runner.setResult(ProcessResult(exitCode: 1, output: "坏了"))
        let start = Date().addingTimeInterval(61)
        func run(after seconds: Int) async -> Int {
            for task in await harness.core.runDue(now: start.addingTimeInterval(TimeInterval(seconds))) { await task.value }
            return await harness.sender.sent.count
        }
        var counts: [Int] = []
        for minute in 0..<5 { counts.append(await run(after: minute * 60)) }
        XCTAssertEqual(counts, [1, 1, 1, 1, 1])
        // 好了一次，再坏就是新的一次。
        await harness.runner.setResult(ProcessResult(exitCode: 0, output: "好"))
        let fine = await run(after: 300)
        await harness.runner.setResult(ProcessResult(exitCode: 1, output: "又坏了"))
        let again = await run(after: 360)
        XCTAssertEqual([fine, again], [1, 2])
        // 过了半天还是坏的，再说一次。
        var total = 0
        for minute in stride(from: 7, to: 727, by: 4) { total = await run(after: minute * 60) }
        XCTAssertEqual(total, 2)
        total = await run(after: 727 * 60)
        XCTAssertEqual(total, 3)
    }

    func testSlowScheduleIsNotStartedTwiceAndLimitsHold() async throws {
        let harness = try harness { $0.general.maximumRuns = 2 }
        let gate = await harness.runner.hold()
        let first = Task { await harness.core.runs.run(.init(script: "a.sh", origin: .schedule)) }
        try await waitUntil { await !harness.runner.requests.isEmpty }
        let again = await harness.core.runs.run(.init(script: "a.sh", origin: .schedule))
        XCTAssertEqual(again.outcome, .stopped)
        XCTAssertTrue(again.text.contains("还没跑完"))
        // 面板要让着正式运行。
        let panel = await harness.core.runs.runForPanel("a.sh")
        XCTAssertEqual(panel, .busy)
        let second = Task { await harness.core.runs.run(.init(script: "a.sh", origin: .manual)) }
        try await waitUntil { await harness.runner.requests.count == 2 }
        let third = await harness.core.runs.run(.init(script: "a.sh", origin: .manual))
        XCTAssertTrue(third.text.contains("上限"))
        // 停掉其中一个，另一个照常跑完。
        let active = await harness.core.runs.active
        XCTAssertEqual(active.count, 2)
        await harness.core.runs.stop(active[1].id)
        let stopped = await second.value
        XCTAssertEqual(stopped.outcome, .stopped)
        gate.yield()
        let finished = await first.value
        XCTAssertEqual(finished.outcome, .success)
    }

    // MARK: 面板和试运行

    /// 自己点的、定时的、收到消息的，输出了卡片就上面板。试运行、快捷指令、别的脚本和给了参数的都不算。
    func testCardsGoToThePanelOnlyFromProperRuns() async throws {
        let harness = try harness { $0.allow([Harness.owner], "消息.sh") }
        for name in ["手动.sh", "定时.sh", "试.sh", "外面.sh", "里面.sh", "参数.sh", "没成.sh", "文字.sh"] { try harness.add(name) }
        try harness.add("消息.sh", command: "看")
        try harness.add("默认.sh", "# x\n# @param n number 几？ default=3\n")
        let names = PanelNames()
        await harness.core.panel.setNewcomer { name in Task { await names.add(name) } }
        await harness.runner.setResult(ProcessResult(exitCode: 0, output: "{\"items\": [\"好\"]}\n"))
        func run(_ name: String, _ origin: RunRecord.Origin, _ arguments: [String] = [], draft: Data? = nil) async {
            _ = await harness.core.runs.run(.init(script: name, arguments: arguments, origin: origin, draft: draft))
        }
        await run("手动.sh", .manual)
        await run("定时.sh", .schedule)
        await run("试.sh", .trial, draft: Data("#!/bin/bash\n".utf8))
        await run("外面.sh", .external)
        await run("里面.sh", .script)
        await run("参数.sh", .manual, ["x"])
        await run("默认.sh", .manual)
        await harness.receive("看")
        await harness.runner.setResult(ProcessResult(exitCode: 1, output: "{\"items\": [\"好\"]}"))
        await run("没成.sh", .manual)
        await harness.runner.setResult(ProcessResult(exitCode: 0, output: "好"))
        await run("文字.sh", .manual)
        try await waitUntil { await names.all.count >= 4 }
        let all = await names.all
        XCTAssertEqual(all, ["定时.sh", "手动.sh", "消息.sh", "默认.sh"].reduce(into: Set()) { $0.insert($1) })
        // 回给 iPhone 的照旧是文字。
        let reply = await harness.sender.texts.last
        XCTAssertEqual(reply, "好")
    }

    func testPanelRunsStayOutOfHistory() async throws {
        let harness = try harness()
        try harness.add("b.sh", "# x\n# @param n number 几？ default=3\n")
        let output = await harness.core.runs.runForPanel("b.sh")
        XCTAssertEqual(output, .output("ok"))
        let request = await harness.runner.requests.first
        XCTAssertEqual(request?.arguments.last, "3")
        XCTAssertEqual(request?.environment?["BUBBLE_RUN"], "panel")
        let missing = await harness.core.runs.runForPanel("备份.sh")
        guard case .failed(let reason) = missing else { return XCTFail("缺参数应该报错，不能提问") }
        XCTAssertTrue(reason.contains("default"))
        let runs = await harness.core.history.runs(of: "b.sh")
        XCTAssertTrue(runs.isEmpty)
        await harness.core.runs.recordPanelChange(of: "b.sh", .failed("断网了"))
        let after = await harness.core.history.runs(of: "b.sh")
        XCTAssertEqual(after.map(\.origin), [.panel])
    }

    func testTryingUnsavedContentLeavesTheFileAlone() async throws {
        let harness = try harness()
        let report = await harness.core.runs.run(.init(script: "a.sh", arguments: ["x"], origin: .trial, draft: Data("#!/bin/bash\necho 新的\n".utf8)))
        XCTAssertEqual(report.output, "ok")
        XCTAssertEqual(report.script, "a.sh")
        let request = await harness.runner.requests.first
        let path = try XCTUnwrap(request?.arguments.first)
        XCTAssertTrue(path.hasPrefix(harness.paths.scriptsDirectory.path))
        XCTAssertFalse(path.hasSuffix("/a.sh"))
        let files = try FileManager.default.contentsOfDirectory(atPath: harness.paths.scriptsDirectory.path)
        XCTAssertEqual(files.sorted(), ["a.sh", "备份.sh"])
        let runs = await harness.core.history.runs(of: "a.sh")
        XCTAssertEqual(runs.map(\.origin), [.trial])
        XCTAssertEqual(runs.first?.arguments, "x")
    }

    func testResultDescriptions() {
        func describe(_ code: Int32, _ output: String, _ ending: ProcessResult.Ending = .exited) -> String {
            RunCenter.describe(ProcessResult(exitCode: code, output: output, ending: ending), timeout: 5)
        }
        XCTAssertEqual(describe(0, " \n"), "")
        XCTAssertEqual(describe(2, "bad"), "失败，退出码 2。\nbad")
        XCTAssertEqual(describe(15, "", .timedOut), "超过 5 秒，已停止。")
        XCTAssertEqual(describe(15, "一半", .cancelled), "已停止。\n一半")
    }
}

extension Harness {
    /// 和建好时同样的白名单，再加上改动。
    func settingsForTests(_ change: (inout AppSettings) -> Void) -> AppSettings {
        var settings = Harness.settings
        change(&settings)
        return settings
    }
}

private actor PanelNames {
    private(set) var all: Set<String> = []
    func add(_ name: String) { all.insert(name) }
}
