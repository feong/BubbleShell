import XCTest
@testable import AgentCore

/// 真的运行脚本，脚本里真的调用 bubble。只有收发消息和大模型是假的。
final class ToolTests: XCTestCase {
    private var harness: Harness!

    override func setUp() async throws {
        var settings = Harness.settings
        settings.allow([Harness.owner, Harness.friend], "a.sh")
        settings.general.timeoutSeconds = 20
        harness = try Harness(settings: settings, usesRealProcesses: true)
        let tool = Bundle(for: ToolTests.self).bundleURL.deletingLastPathComponent().appendingPathComponent("bubble")
        try harness.paths.installTool(executable: tool)
        try await harness.core.start(settings: settings)
    }

    override func tearDown() async throws {
        await harness.core.stop()
        harness.cleanUp()
    }

    @discardableResult
    private func run(_ text: String, origin: RunRecord.Origin = .manual, arguments: [String] = []) async throws -> RunCenter.Report {
        try harness.add("a.sh", "#!/bin/bash\n" + text, permissions: 0o755)
        return await harness.core.runs.run(.init(script: "a.sh", arguments: arguments, origin: origin))
    }

    /// 像快捷指令或终端那样，从外面调用。
    private func outside(_ arguments: [String], input: String? = nil, environment: [String: String] = [:]) async throws -> ProcessResult {
        var variables = ["BUBBLESHELL_HOME": harness.paths.root.path, "PATH": "/usr/bin:/bin"]
        variables.merge(environment) { _, new in new }
        return try await SystemProcessRunner().run(ProcessRequest(
            executable: harness.paths.toolsDirectory.appendingPathComponent("bubble"), arguments: arguments, environment: variables,
            timeout: 30, maxOutputBytes: 5_000_000, input: input.map { Data($0.utf8) }, separatesErrors: true
        ))
    }

    // MARK: 发消息

    func testSend() async throws {
        let report = try await run("bubble send '备份完成；$(id)' && echo 多行 | bubble send --to 小明 && bubble send -- --to")
        XCTAssertEqual(report.text, "")
        XCTAssertEqual(report.exitCode, 0)
        let sent = await harness.sender.sent
        XCTAssertEqual(sent.map(\.text), ["备份完成；$(id)", "多行", "--to"])
        XCTAssertEqual(sent.map(\.recipient), [Harness.owner.handle, Harness.friend.handle, Harness.owner.handle])
        let messages = await harness.core.history.messages(in: report.run ?? 0)
        XCTAssertEqual(messages.map(\.direction), [.sent, .sent, .sent])
    }

    func testSendGoesBackToWhoeverTriggeredIt() async throws {
        try harness.add("a.sh", "#!/bin/bash\nbubble send \"你好 $BUBBLE_PERSON\"\n", command: "a", permissions: 0o755)
        await harness.receive("a", from: Harness.friend)
        let sent = await harness.sender.sent
        // 脚本自己说过话，就不再补一句"完成"。
        XCTAssertEqual(sent.map(\.text), ["你好 小明"])
        XCTAssertEqual(sent.map(\.recipient), [Harness.friend.handle])
    }

    func testSendIsLimited() async throws {
        let stranger = try await run("bubble send --to +8613900139000 x")
        XCTAssertEqual(stranger.exitCode, 1)
        XCTAssertTrue(stranger.errorOutput.contains("不在白名单里"))
        let typo = try await run("bubble send --too 我 x")
        XCTAssertTrue(typo.errorOutput.contains("不认识 --too"))
        let flood = try await run("for i in $(seq 1 12); do bubble send $i || exit 9; done")
        XCTAssertEqual(flood.exitCode, 9)
        XCTAssertTrue(flood.errorOutput.contains("太快"))
        let count = await harness.sender.sent.count
        XCTAssertLessThanOrEqual(count, 10)
        try harness.add("b.sh", "#!/bin/bash\nbubble send x\n", permissions: 0o755)
        let panel = await harness.core.runs.runForPanel("b.sh")
        guard case .failed(let reason) = panel else { return XCTFail("面板刷新时不能发消息") }
        XCTAssertTrue(reason.contains("面板"))
    }

    func testMutedScriptsCanTell() async throws {
        await harness.core.quiet.mute(nil, until: nil)
        // 不算发送失败，脚本接着跑。发给别人的不受影响。
        let muted = try await run("set -e\nbubble mute --check\nbubble send x\nbubble send --to 小明 y\necho 接着跑", origin: .schedule)
        XCTAssertEqual(muted.exitCode, 0, muted.text)
        XCTAssertEqual(muted.text, "接着跑")
        let sent = await harness.sender.sent
        XCTAssertEqual(sent.map(\.text), ["y"])
        let messages = await harness.core.history.messages(in: muted.run ?? 0)
        XCTAssertEqual(messages.map(\.direction), [.muted, .sent])
        XCTAssertEqual(messages.first?.text, "x")

        // 我从 iPhone 上发起的，脚本里发给我的、它再运行的脚本发给我的，都是回复。
        try harness.add("b.sh", "#!/bin/bash\nbubble send 里层\n", permissions: 0o755)
        try harness.add("a.sh", "#!/bin/bash\nbubble mute --check && echo 不对\nbubble send 外层\nbubble run b.sh\n", command: "a", permissions: 0o755)
        await harness.receive("a")
        let replies = await harness.sender.texts
        XCTAssertEqual(replies, ["y", "外层", "里层"])

        // 别人发起的，发给我的仍然算打扰。
        try harness.add("a.sh", "#!/bin/bash\nbubble send --to 我 有人找你\nbubble send 好的\n", command: "a", permissions: 0o755)
        await harness.receive("a", from: Harness.friend)
        let last = await harness.sender.sent.last
        XCTAssertEqual(last?.recipient, Harness.friend.handle)
        XCTAssertEqual(last?.text, "好的")
        let count = await harness.sender.sent.count
        XCTAssertEqual(count, 4)
    }

    func testScriptsCanSwitchQuietMode() async throws {
        let on = try await run("bubble mute a 2小时 && bubble mute 30m && bubble mute --list", origin: .schedule)
        XCTAssertEqual(on.exitCode, 0, on.text)
        let state = await harness.core.quiet.current
        XCTAssertNotNil(state.all?.until)
        XCTAssertEqual(state.scripts.keys.map { $0 }, ["a.sh"])
        _ = try await run("bubble send 一", origin: .schedule)
        try harness.add("b.sh", "#!/bin/bash\nbubble send 二\n", permissions: 0o755)
        _ = await harness.core.runs.run(.init(script: "b.sh", origin: .external))
        // 不是从 iPhone 上结束的，汇总另外发一条，不混在脚本的输出里。
        let off = try await run("bubble unmute", origin: .schedule)
        XCTAssertEqual(off.output, "免打扰结束了。\n")
        let texts = await harness.sender.texts
        XCTAssertEqual(texts.count, 1)
        XCTAssertTrue(texts.first?.contains("期间有 2 条没发") ?? false)
        let again = try await run("bubble unmute; bubble mute --check || echo 没有", origin: .schedule)
        XCTAssertEqual(again.output, "现在没有免打扰。\n没有\n")
        let bad = try await run("bubble mute 没有这个", origin: .schedule)
        XCTAssertNotEqual(bad.exitCode, 0)
        try harness.add("b.sh", "#!/bin/bash\nbubble mute\n", permissions: 0o755)
        guard case .failed = await harness.core.runs.runForPanel("b.sh") else { return XCTFail("面板刷新时不能开免打扰") }
    }

    // MARK: 只有自己运行的脚本能用

    func testOutsidersCannotUseIt() async throws {
        for arguments in [["send", "x"], ["ask", "x"], ["ai", "x"], ["remind", "10m", "x"], ["commands"], ["mute"], ["unmute"]] {
            let result = try await outside(arguments)
            XCTAssertNotEqual(result.exitCode, 0, arguments[0])
        }
        // 就算拿到了令牌，不是那次运行里的进程也不行。
        try harness.add("a.sh", "#!/bin/bash\necho $BUBBLE_TOKEN > \"$1\"\nsleep 3\n", permissions: 0o755)
        let file = harness.paths.root.appendingPathComponent("token")
        let running = Task { await self.harness.core.runs.run(.init(script: "a.sh", arguments: [file.path], origin: .manual)) }
        var token = ""
        for _ in 0..<200 where token.isEmpty {
            try await Task.sleep(nanoseconds: 20_000_000)
            token = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        XCTAssertFalse(token.isEmpty)
        let stolen = try await outside(["send", "x"], environment: ["BUBBLE_TOKEN": token])
        XCTAssertNotEqual(stolen.exitCode, 0)
        XCTAssertTrue(stolen.errorOutput.contains("不是由 BubbleShell 启动的"))
        _ = await running.value
        let sent = await harness.sender.sent
        XCTAssertTrue(sent.isEmpty)
        // 密钥和 app 自己的变量不会传给脚本。
        let environment = try await run("env")
        XCTAssertFalse(environment.output.contains("BUBBLESHELL_"))
    }

    func testNestedProgramsStillCount() async throws {
        let report = try await run("python3 - <<'X'\nimport subprocess\nsubprocess.run(['sh', '-c', 'bubble send 里层'], check=True)\nX\n( bubble send 子壳 )\n")
        XCTAssertEqual(report.exitCode, 0, report.text)
        let texts = await harness.sender.texts
        XCTAssertEqual(texts, ["里层", "子壳"])
    }

    // MARK: 提问

    func testAskWaitsForTheRightAnswer() async throws {
        try harness.add("a.sh", """
        #!/bin/bash
        dir=$(bubble ask "备份哪个文件夹？" 文稿 照片) || exit 7
        days=$(bubble ask --number 几天？)
        if bubble confirm "开始吗？"; then echo "$dir $days"; else echo 不做了; fi
        """, command: "a", permissions: 0o755)
        let running = Task { await self.harness.receive("a", from: Harness.friend) }
        let first = try await harness.nextQuestion()
        XCTAssertEqual(first.handle, Harness.friend.handle)
        await harness.receive("2", from: Harness.friend)
        let second = try await harness.nextQuestion(after: first.id)
        await harness.receive("三", from: Harness.friend)
        await harness.receive("3", from: Harness.friend)
        _ = try await harness.nextQuestion(after: second.id)
        await harness.receive("好", from: Harness.friend)
        await running.value
        let texts = await harness.sender.texts
        XCTAssertEqual(texts.last, "照片 3")
    }

    func testAskTimesOutAndCancels() async throws {
        let late = Task { try await self.run("bubble ask --timeout 5 在吗？; echo $?") }
        let question = try await harness.nextQuestion()
        // 手动运行时人就在 Mac 前面，不往 iPhone 上发。
        XCTAssertNil(question.handle)
        let timedOut = try await late.value
        XCTAssertEqual(timedOut.output, "2\n")
        let refused = Task { try await self.run("bubble confirm 继续？ || echo 否") }
        let next = try await harness.nextQuestion(after: question.id)
        await harness.core.questions.decline(next.id)
        let no = try await refused.value
        XCTAssertEqual(no.output, "否\n")
    }

    func testStoppingTheRunDropsItsQuestion() async throws {
        let running = Task { try await self.run("bubble ask 在吗？") }
        _ = try await harness.nextQuestion()
        let active = await harness.core.runs.active
        let id = try XCTUnwrap(active.first?.id)
        await harness.core.runs.stop(id)
        let report = try await running.value
        XCTAssertEqual(report.outcome, .stopped)
        try await waitUntil { await harness.core.questions.questions.isEmpty }
        let left = await harness.core.questions.questions
        XCTAssertTrue(left.isEmpty)
    }

    // MARK: 大模型和提醒

    func testAI() async throws {
        let report = try await run("echo 日志内容 | bubble ai 总结一下\nbubble ai --chat 第一句\nbubble ai --chat 第二句\nbubble ai --forget\nbubble ai --chat 第三句")
        XCTAssertEqual(report.exitCode, 0, report.text)
        XCTAssertTrue(report.output.hasPrefix("回答：总结一下\n\n日志内容\n"))
        let received = await harness.llm.received
        XCTAssertEqual(received.map(\.count), [1, 1, 3, 1])
        var settings = harness.settingsForTests { $0.llm.isEnabled = false }
        settings.general.timeoutSeconds = 20
        await harness.core.update(settings)
        let off = try await run("bubble ai x")
        XCTAssertEqual(off.exitCode, 1)
        XCTAssertTrue(off.errorOutput.contains("没有打开"))
    }

    func testReminders() async throws {
        let report = try await run("bubble remind 10m 关火 && bubble remind --list | grep -c 关火; bubble remind 关火 || echo 看不懂")
        XCTAssertTrue(report.output.contains("提醒：关火"))
        XCTAssertTrue(report.output.hasSuffix("1\n看不懂\n"))
        for task in await harness.core.runDue(now: Date().addingTimeInterval(601)) { await task.value }
        let texts = await harness.sender.texts
        XCTAssertEqual(texts, ["提醒：关火"])
    }

    // MARK: 推迟下一次

    func testNextPostponesTheSchedule() async throws {
        let schedule = ScriptSchedule(spec: .every(seconds: 60))
        var settings = Harness.settings
        settings.general.timeoutSeconds = 20
        settings[script: "a.sh"].schedules = [schedule]
        try harness.add("a.sh", "#!/bin/bash\nbubble next 5m && echo \"$BUBBLE_RUN\"\n", permissions: 0o755)
        await harness.core.update(settings)
        let first = await harness.core.scheduler.nextRuns[schedule.id]
        let planned = try XCTUnwrap(first).date
        for task in await harness.core.runDue(now: planned) { await task.value }
        let postponed = NextRun(planned.addingTimeInterval(300), original: planned.addingTimeInterval(60))
        var next = await harness.core.scheduler.nextRuns[schedule.id]
        XCTAssertEqual(next, postponed)
        // 什么都不打印，免得混进脚本的输出里。
        let record = await harness.core.history.runs(of: "a.sh").first
        XCTAssertEqual(record?.output, "schedule")

        // 别的方式运行的没有下一次可推，不报错，也不影响定时。
        let manual = try await run("bubble next 1小时 && echo 好")
        XCTAssertEqual(manual.output, "好\n")
        await harness.core.runNow(schedule, of: "a.sh")
        next = await harness.core.scheduler.nextRuns[schedule.id]
        XCTAssertEqual(next, postponed)
        let bad = try await run("bubble next || bubble next 明天")
        XCTAssertEqual(bad.exitCode, 1)
        XCTAssertTrue(bad.errorOutput.contains("例如 bubble next 5m"), bad.errorOutput)
    }

    func testCommandsAreListedForTheSender() async throws {
        try harness.add("a.sh", "#!/bin/bash\n# 看能用什么\nbubble commands\n", command: "a", permissions: 0o755)
        await harness.receive("a", from: Harness.friend)
        let texts = await harness.sender.texts
        XCTAssertEqual(texts, ["能用的命令：\na：看能用什么"])
    }

    // MARK: 从快捷指令和终端运行

    func testRunFromOutside() async throws {
        try harness.add("a.sh", "#!/bin/bash\necho \"$1|$2|$BUBBLE_RUN\"\ncat\necho 警告 >&2\nexit 4\n", permissions: 0o755)
        let big = String(repeating: "一行内容\n", count: 40_000)
        let result = try await outside(["run", "--stdin", "a", "$(id)", "x y"], input: big)
        XCTAssertEqual(result.exitCode, 4)
        XCTAssertEqual(result.output, "$(id)|x y|external\n" + big)
        XCTAssertEqual(result.errorOutput, "警告\n")
        let record = await harness.core.history.runs(of: "a.sh").first
        XCTAssertEqual(record?.origin, .external)

        try harness.add("b.sh", "#!/bin/bash\n# @param n number 几？\n", permissions: 0o755)
        let missing = try await outside(["run", "b"])
        XCTAssertEqual(missing.exitCode, ExternalResult.couldNotRun)
        XCTAssertTrue(missing.errorOutput.contains("缺少参数“n”"))
        let unknown = try await outside(["run", "没有"])
        XCTAssertEqual(unknown.exitCode, ExternalResult.couldNotRun)
        var settings = Harness.settings
        settings[script: "b.sh"].isEnabled = false
        await harness.core.update(settings)
        let disabled = try await outside(["run", "b", "1"])
        XCTAssertEqual(disabled.exitCode, ExternalResult.couldNotRun)
        XCTAssertTrue(disabled.errorOutput.contains("已经关掉了"))
        let list = try await outside(["scripts"])
        XCTAssertEqual(list.output, "a.sh\nb.sh\n")
        let mode = try FileManager.default.attributesOfItem(atPath: harness.paths.socketFile.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
    }

    func testScriptsCanRunEachOther() async throws {
        try harness.add("b.sh", "#!/bin/bash\necho \"里面 $1\"\n", permissions: 0o755)
        let report = try await run("bubble run b 参数 | tr 里 外")
        XCTAssertEqual(report.output, "外面 参数\n")
        let inner = await harness.core.history.runs(of: "b.sh").first
        XCTAssertEqual(inner?.origin, .script)
    }

    func testStoppingTheCallerStopsTheScript() async throws {
        try harness.add("a.sh", "#!/bin/bash\nsleep 30\n", permissions: 0o755)
        let caller = Task { try await self.outside(["run", "a"]) }
        try await waitUntil { await !harness.core.runs.active.isEmpty }
        caller.cancel()
        _ = try await caller.value
        try await waitUntil { await harness.core.runs.active.isEmpty }
        let record = await harness.core.history.runs(of: "a.sh").first
        XCTAssertEqual(record?.outcome, .stopped)
    }

    func testAppIsOpenedWhenNeeded() async throws {
        let root = URL(fileURLWithPath: "/tmp/bs-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let launched = expectation(description: "打开 app")
        let output = Pipe()
        DispatchQueue.global().async {
            let tool = CommandLineTool(paths: AppPaths(root: root), environment: [:], patience: 0.5) { launched.fulfill() }
            XCTAssertEqual(tool.run(["run", "a"], output: output.fileHandleForWriting, error: output.fileHandleForWriting), ExternalResult.couldNotRun)
        }
        await fulfillment(of: [launched], timeout: 5)
        XCTAssertTrue(CommandLineTool.handles(["/x/bubble", "send"]))
        XCTAssertTrue(CommandLineTool.handles(["/x/BubbleShell", "run", "a"]))
        XCTAssertFalse(CommandLineTool.handles(["/x/BubbleShell"]))
        XCTAssertFalse(CommandLineTool.handles(["/x/BubbleShell", "-NSDocumentRevisionsDebugMode", "YES"]))
    }
}
