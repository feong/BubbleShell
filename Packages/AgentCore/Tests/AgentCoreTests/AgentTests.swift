import XCTest
@testable import AgentCore

/// AI 工具通过 MCP 读写和试运行脚本。真的启动 bubble mcp，在标准输入输出上说话。
final class AgentTests: XCTestCase {
    private static let docs = URL(fileURLWithPath: #filePath).appendingPathComponent("../../../../../docs").standardizedFileURL

    private var harness: Harness!
    private var client: MCPProcess!

    override func setUp() async throws {
        var settings = Harness.settings
        settings.agent.isEnabled = true
        settings.general.timeoutSeconds = 20
        settings.allow([Harness.friend], "旧的.sh")
        settings[script: "旧的.sh"].schedules = [ScriptSchedule(spec: .every(seconds: 3600))]
        harness = try Harness(settings: settings, usesRealProcesses: true)
        let tool = Bundle(for: AgentTests.self).bundleURL.deletingLastPathComponent().appendingPathComponent("bubble")
        try harness.paths.installTool(executable: tool)
        try harness.add("旧的.sh", "#!/bin/bash\n# 以前写的\necho 旧\n", command: "旧", permissions: 0o755)
        try await harness.core.start(settings: settings)
        // 路径里有空格和中文也要能启动。
        let folder = harness.paths.root.appendingPathComponent("我的 工具", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let link = folder.appendingPathComponent("Bubble Shell")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: tool)
        client = try MCPProcess(link, home: harness.paths.root)
    }

    override func tearDown() async throws {
        client.close()
        await harness.core.stop()
        harness.cleanUp()
    }

    private func call(_ tool: String, _ arguments: [String: Any] = [:]) async throws -> (text: String, isError: Bool) {
        try await client.call(tool, arguments)
    }

    private func version(in text: String) throws -> String {
        let line = try XCTUnwrap(text.split(separator: "\n").first { $0.hasPrefix("版本：") })
        return String(line.dropFirst("版本：".count))
    }

    // MARK: 从头到尾走一遍

    func testWritingAScriptFromScratch() async throws {
        let hello = try await client.initialize()
        XCTAssertEqual(hello["protocolVersion"] as? String, "2025-06-18")
        XCTAssertTrue(try XCTUnwrap(hello["instructions"] as? String).contains("try_script"))

        let guide = try await call("read_guide")
        XCTAssertTrue(guide.text.contains("bubble send"))
        XCTAssertTrue(guide.text.contains("（测试 版）"))

        let draft = "#!/bin/bash\n# 说一声\n# @param 名字 text 叫什么？\necho \"你好 $1，$BUBBLE_RUN\"\nbubble send --to 小明 \"$1 来了\"\n"
        let trial = try await call("try_script", ["name": "打招呼.sh", "content": draft, "arguments": ["小红 小蓝"]])
        XCTAssertFalse(trial.isError)
        XCTAssertTrue(trial.text.contains("退出码：0"), trial.text)
        XCTAssertTrue(trial.text.contains("你好 小红 小蓝，trial"), trial.text)
        XCTAssertTrue(trial.text.contains("发消息给“小明”：小红 小蓝 来了"), trial.text)
        // 只是试一下，没有保存，也没有真的发。
        XCTAssertThrowsError(try harness.core.library.find("打招呼.sh"))
        let sent = await harness.sender.texts
        XCTAssertEqual(sent, [])

        let created = try await call("create_script", ["name": "打招呼.sh", "content": draft])
        XCTAssertFalse(created.isError)
        XCTAssertEqual(try harness.core.library.find("打招呼").summary, "说一声")
        let again = try await call("create_script", ["name": "打招呼.sh", "content": "#!/bin/bash\n"])
        XCTAssertTrue(again.isError)

        let read = try await call("read_script", ["name": "打招呼.sh"])
        XCTAssertTrue(read.text.hasSuffix("下面是完整内容：\n" + draft), read.text)
        let changed = try await call("update_script", [
            "name": "打招呼.sh", "content": draft.replacingOccurrences(of: "说一声", with: "打个招呼"), "version": try version(in: read.text)
        ])
        XCTAssertFalse(changed.isError, changed.text)
        XCTAssertNotEqual(try version(in: changed.text), try version(in: read.text))
        let list = try await call("list_scripts")
        XCTAssertTrue(list.text.contains("- 打招呼.sh：打个招呼；参数：名字（文字）"), list.text)

        // 历史里看得到是谁改的，改之前的内容还在。
        let edits = await harness.core.history.edits(of: "打招呼.sh")
        XCTAssertEqual(edits.map(\.isNew), [false, true])
        XCTAssertEqual(edits.map(\.author), ["Test Client", "Test Client"])
        let previous = await harness.core.history.text(before: edits[0].id)
        XCTAssertEqual(previous, draft)

        let runs = try await call("recent_runs", ["name": "打招呼.sh"])
        XCTAssertTrue(runs.text.contains("AI 试运行，成功"), runs.text)
    }

    func testNewestProtocolNeedsNoHandshake() async throws {
        let meta: [String: Any] = [
            "io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [String: Any](),
            "io.modelcontextprotocol/clientInfo": ["name": "new-client", "version": "1"]
        ]
        let found = try await client.request("server/discover", ["_meta": meta])
        XCTAssertEqual((found["supportedVersions"] as? [String])?.first, "2026-07-28")
        XCTAssertEqual(found["resultType"] as? String, "complete")
        XCTAssertNotNil(found["ttlMs"])
        let tools = try await client.request("tools/list", ["_meta": meta])
        XCTAssertEqual((tools["tools"] as? [[String: Any]])?.count, AgentTool.all.count)
        XCTAssertEqual(tools["cacheScope"] as? String, "public")
        let made = try await client.request("tools/call", [
            "_meta": meta, "name": "create_script", "arguments": ["name": "新.sh", "content": "#!/bin/bash\n# 新的\necho 1\n"]
        ])
        XCTAssertEqual(made["isError"] as? Bool, false)
        XCTAssertNotNil((made["_meta"] as? [String: Any])?["io.modelcontextprotocol/serverInfo"])
        let edits = await harness.core.history.edits()
        XCTAssertEqual(edits.map(\.author), ["new-client"])

        var old = meta
        old["io.modelcontextprotocol/protocolVersion"] = "2099-01-01"
        await assertError(-32022) { _ = try await self.client.request("tools/list", ["_meta": old]) }
        var incomplete = meta
        incomplete["io.modelcontextprotocol/clientCapabilities"] = nil
        await assertError(-32602) { _ = try await self.client.request("tools/list", ["_meta": incomplete]) }
    }

    func testMistakesAreExplained() async throws {
        _ = try await client.initialize()
        await assertError(-32601) { _ = try await self.client.request("resources/list") }
        await assertError(-32602) { _ = try await self.client.request("tools/call", ["name": "delete_everything"]) }
        try client.write(Data("这不是 JSON\n".utf8))
        let failure = try await client.next()
        XCTAssertEqual((failure["error"] as? [String: Any])?["code"] as? Int, -32700)

        let missing = try await call("read_script")
        XCTAssertTrue(missing.isError)
        XCTAssertTrue(missing.text.contains("缺少参数 name"))
        let unknown = try await call("list_scripts", ["path": "/etc"])
        XCTAssertTrue(unknown.isError)
        let wrong = try await call("recent_runs", ["name": "旧的.sh", "limit": 1000])
        XCTAssertTrue(wrong.isError)

        // 旧的协议可以一次发几条。
        try client.write(Data(#"[{"jsonrpc":"2.0","id":"a","method":"ping"},{"jsonrpc":"2.0","method":"notifications/initialized"}]"#.utf8) + Data("\n".utf8))
        let line = try await client.line()
        XCTAssertEqual(String(decoding: line, as: UTF8.self), #"[{"id":"a","jsonrpc":"2.0","result":{}}]"#)
    }

    // MARK: 碰不到的

    func testNamesCannotLeaveTheFolder() async throws {
        _ = try await client.initialize()
        let outside = harness.paths.root.appendingPathComponent("外面.sh")
        try Data("#!/bin/bash\necho 秘密\n".utf8).write(to: outside)
        for name in ["../外面.sh", "..", "/etc/hosts", ".隐藏.sh", "a/b.sh", "~/x.sh", "a\nb.sh", ""] {
            let read = try await call("read_script", ["name": name])
            XCTAssertTrue(read.isError, name)
            let create = try await call("create_script", ["name": name, "content": "#!/bin/bash\n"])
            XCTAssertTrue(create.isError, name)
            let trial = try await call("try_script", ["name": name, "content": "#!/bin/bash\necho 跑了\n"])
            XCTAssertTrue(trial.isError, name)
        }
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "#!/bin/bash\necho 秘密\n")
        XCTAssertEqual(harness.core.library.list().map(\.fileName), ["旧的.sh"])
    }

    func testDoesNotOverwriteWhatChangedMeanwhile() async throws {
        _ = try await client.initialize()
        let old = try version(in: try await call("read_script", ["name": "旧的.sh"]).text)
        try harness.add("旧的.sh", "#!/bin/bash\necho 我自己改的\n", permissions: 0o755)
        let result = try await call("update_script", ["name": "旧的.sh", "content": "#!/bin/bash\necho AI\n", "version": old])
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.text.contains("改过"))
        let content = try String(contentsOf: harness.core.library.find("旧的.sh").url, encoding: .utf8)
        XCTAssertTrue(content.contains("我自己改的"))
        let edits = await harness.core.history.edits()
        XCTAssertEqual(edits, [])
    }

    func testAutomaticScriptsArePointedOut() async throws {
        _ = try await client.initialize()
        let read = try await call("read_script", ["name": "旧的.sh"])
        XCTAssertTrue(read.text.contains("会自动运行：定时"))
        XCTAssertTrue(read.text.contains("收到消息时"))
        XCTAssertFalse(read.text.contains("小明"))
        let changed = try await call("update_script", ["name": "旧的.sh", "content": "#!/bin/bash\n# 新的\necho 新\n", "version": try version(in: read.text)])
        XCTAssertTrue(changed.text.contains("改动已经生效"), changed.text)
        let mode = try FileManager.default.attributesOfItem(atPath: harness.core.library.find("旧的.sh").url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o755)
    }

    /// 声明的命令和别的脚本重复时，AI 马上就知道归了谁。打开收 iMessage 只能由用户来。
    func testRepeatedCommandsArePointedOut() async throws {
        _ = try await client.initialize()
        let read = try await call("read_script", ["name": "旧的.sh"])
        XCTAssertTrue(read.text.contains("命令：旧\n"), read.text)
        let made = try await call("create_script", ["name": "新的.sh", "content": "#!/bin/bash\n# 新的\n# @command 旧\n# @command 新\n"])
        XCTAssertTrue(made.text.contains("旧（“旧的.sh”先用了"), made.text)
        XCTAssertTrue(made.text.contains("、新，但收 iMessage 的开关没打开"), made.text)
    }

    func testMessagesStayPrivate() async throws {
        try harness.add("旧的.sh", "#!/bin/bash\necho \"收到 $BUBBLE_MESSAGE\"\n", command: "旧", permissions: 0o755)
        await harness.receive("旧 我的密码是 1234", from: Harness.friend)
        _ = await harness.core.runs.run(.init(script: "旧的.sh", arguments: ["公开"], origin: .schedule))
        _ = try await client.initialize()
        let runs = try await call("recent_runs", ["name": "旧的.sh"])
        XCTAssertTrue(runs.text.contains("iMessage，成功"), runs.text)
        XCTAssertTrue(runs.text.contains("参数：公开"), runs.text)
        XCTAssertFalse(runs.text.contains("1234"))
        XCTAssertFalse(runs.text.contains("小明"))
        // 从接口来的没有谁的消息，只是记着对方的地址。
        var request = RunCenter.Request(script: "旧的.sh", arguments: ["叫醒"], origin: .api)
        request.caller = "Home Assistant · 192.168.1.5"
        _ = await harness.core.runs.run(request)
        let called = try await call("recent_runs", ["name": "旧的.sh", "limit": 1])
        XCTAssertTrue(called.text.contains("外部接口，成功"), called.text)
        XCTAssertTrue(called.text.contains("参数：叫醒"), called.text)
    }

    func testOnlyWorksWhenTurnedOn() async throws {
        var settings = Harness.settings
        settings.agent.isEnabled = false
        await harness.core.update(settings)
        _ = try await client.initialize()
        let result = try await call("list_scripts")
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.text.contains("设置"))
        XCTAssertFalse(result.text.contains("旧的"))
    }

    // MARK: 试运行

    func testTrialDoesNotReachAnyone() async throws {
        _ = try await client.initialize()
        try harness.add("里面.sh", "#!/bin/bash\nbubble send 里面发的\n", permissions: 0o755)
        let script = """
        #!/bin/bash
        a=$(bubble ask 备份哪个？ 文稿 照片); echo "选了 $a"
        bubble confirm 开始吗？ && echo 开始
        bubble ask --number 几天？ || echo "没答 $?"
        bubble remind 10m 关火
        bubble mute 2小时
        bubble next 1m monitor
        bubble next clear
        bubble run 里面
        bubble ai 你好
        """
        let trial = try await call("try_script", ["name": "全试.sh", "content": script, "answers": [2, "是"] as [Any]])
        XCTAssertTrue(trial.text.contains("选了 照片\n开始\n没答 2\n"), trial.text)
        XCTAssertTrue(trial.text.contains("回答：你好"), trial.text)
        for note in ["发消息给", "里面发的", "几天？", "设提醒给", "关火", "打开免打扰：2小时", "过 1 分钟再运行一次，参数 monitor", "取消约好的"] { XCTAssertTrue(trial.text.contains(note), note) }
        let sent = await harness.sender.texts
        XCTAssertEqual(sent, [])
        let reminders = await harness.core.reminders.list(for: Harness.owner.handle)
        XCTAssertEqual(reminders, [])
        let quiet = await harness.core.quiet.current
        XCTAssertNil(quiet.all)
        let bookings = await harness.core.scheduler.upcoming.bookings
        XCTAssertEqual(bookings, [:])
        let questions = await harness.core.questions.questions
        XCTAssertEqual(questions, [])
    }

    func testAsksOnTheMacWhenToldTo() async throws {
        var settings = Harness.settings
        settings.agent.isEnabled = true
        settings[script: "旧的.sh"].asksFirst = true
        await harness.core.update(settings)
        _ = try await client.initialize()
        let trial = Task { try await self.call("try_script", ["name": "旧的.sh"]) }
        let question = try await harness.nextQuestion()
        XCTAssertEqual(question.kind, .confirmTrial(secrets: []))
        // 只在 Mac 上问，不发到 iPhone。
        XCTAssertNil(question.handle)
        _ = await harness.core.questions.decline(question.id)
        let refused = try await trial.value
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("选了不运行"), refused.text)
    }

    func testTrialReportsFailuresAndCards() async throws {
        _ = try await client.initialize()
        let failed = try await call("try_script", ["name": "a.sh", "content": "#!/bin/bash\necho 一半\necho 坏了 >&2\nexit 3\n"])
        XCTAssertFalse(failed.isError)
        XCTAssertTrue(failed.text.contains("退出码：3"))
        XCTAssertTrue(failed.text.contains("错误输出：\n坏了"))
        let slow = try await call("try_script", ["name": "a.sh", "content": "#!/bin/bash\nsleep 30\n", "timeout_seconds": 1])
        XCTAssertTrue(slow.text.contains("没有跑完：超过 1 秒"), slow.text)
        let incomplete = try await call("try_script", ["name": "a.sh", "content": "#!/bin/bash\n# @param 天数 number 几天？\necho $1\n"])
        XCTAssertTrue(incomplete.isError)
        XCTAssertTrue(incomplete.text.contains("缺少参数“天数”"), incomplete.text)

        let card = #"{"title":"磁盘","items":[{"type":"stat","value":3},{"type":"大饼"}]}"#
        let drawn = try await call("try_script", ["name": "a.sh", "content": "#!/bin/bash\necho '\(card)'\n"])
        XCTAssertTrue(drawn.text.contains("卡片能画出来，但有写错的地方"), drawn.text)
        let checked = try await call("check_card", ["card": card])
        XCTAssertTrue(checked.text.contains("大饼"))
        let broken = try await call("check_card", ["card": "{"])
        XCTAssertTrue(broken.text.contains("画不出卡片"))
    }

    func testCancellingStopsTheScript() async throws {
        _ = try await client.initialize()
        try client.write(client.message("tools/call", [
            "name": "try_script", "arguments": ["name": "慢.sh", "content": "#!/bin/bash\nsleep 30\n"]
        ], id: 77))
        try await waitUntil { await !self.harness.core.runs.active.isEmpty }
        try client.write(client.message("notifications/cancelled", ["requestId": 77], id: nil))
        try await waitUntil { await self.harness.core.runs.active.isEmpty }
        // 不要了的不再回答，后面的照常。
        let pong = try await client.request("ping")
        XCTAssertTrue(pong.isEmpty)
    }

    func testClosingStopsTheScriptAndExits() async throws {
        _ = try await client.initialize()
        try client.write(client.message("tools/call", [
            "name": "try_script", "arguments": ["name": "慢.sh", "content": "#!/bin/bash\nsleep 30\n"]
        ], id: 5))
        try await waitUntil { await !self.harness.core.runs.active.isEmpty }
        client.close()
        try await waitUntil { await self.harness.core.runs.active.isEmpty }
        try await waitUntil { !self.client.isRunning }
    }

    // MARK: 不靠 app 的部分

    func testAppIsOpenedOnlyWhenNeeded() async throws {
        let root = URL(fileURLWithPath: "/tmp/bs-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let launched = expectation(description: "打开 app")
        let guide = try AgentGuide(version: "1.2.3", folder: Self.docs)
        let (input, output) = (Pipe(), Pipe())
        DispatchQueue.global().async {
            let tool = CommandLineTool(paths: AppPaths(root: root), environment: [:], patience: 0.5, guide: { guide }) { launched.fulfill() }
            XCTAssertEqual(tool.run(["mcp"], input: input.fileHandleForReading, output: output.fileHandleForWriting), 0)
            try? output.fileHandleForWriting.close()
        }
        let lines = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"x","version":"1"}}}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"read_guide"}}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"list_scripts"}}"#
        ]
        input.fileHandleForWriting.write(Data((lines.joined(separator: "\n") + "\n").utf8))
        await fulfillment(of: [launched], timeout: 5)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        try input.fileHandleForWriting.close()
        let answers = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n")
        XCTAssertEqual(answers.count, 3)
        XCTAssertTrue(answers.contains { $0.contains("（1.2.3 版）") })
        XCTAssertTrue(answers.contains { $0.contains("BubbleShell 没有打开") })
    }

    func testToolDefinitions() throws {
        XCTAssertEqual(Set(AgentTool.all.map(\.name)).count, AgentTool.all.count)
        for tool in AgentTool.all {
            XCTAssertNotNil(tool.name.range(of: "^[a-z_]{1,64}$", options: .regularExpression), tool.name)
            XCTAssertTrue(JSONSerialization.isValidJSONObject(tool.definition))
            XCTAssertEqual((tool.definition["inputSchema"] as? [String: Any])?["type"] as? String, "object")
            XCTAssertFalse(tool.isReadOnly && tool.isDestructive)
        }
    }

    /// 贴进终端以后，claude 收到的正好是这几个参数。
    func testSetupSurvivesOddPaths() async throws {
        for program in ["/Applications/BubbleShell.app/Contents/MacOS/BubbleShell", "/Users/小 明/我的 $HOME '应用'/Bubble\"Shell`id`"] {
            let setup = AgentSetup(program: program)
            let result = try await SystemProcessRunner().run(ProcessRequest(
                executable: URL(fileURLWithPath: "/bin/zsh"),
                arguments: ["-fc", "claude() { for word in \"$@\"; do printf '%s\\n' \"$word\"; done }; \(setup.claudeCommand)"], environment: ["LANG": "zh_CN.UTF-8"]
            ))
            XCTAssertEqual(result.output, ["mcp", "add", "--scope", "user", "bubbleshell", "--", program, "mcp"].map { $0 + "\n" }.joined())
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(setup.json.utf8)) as? [String: [String: [String: Any]]])
            XCTAssertEqual(object["mcpServers"]?["bubbleshell"]?["command"] as? String, program)
        }
    }

    // MARK: 说明

    /// 说明里写的命令、变量、类型都是真的有的，例子里的卡片都能画。
    func testGuideMatchesTheApp() throws {
        let guide = try AgentGuide(version: "9.9", folder: Self.docs).text
        XCTAssertTrue(guide.hasPrefix("# 给 BubbleShell 写脚本（9.9 版）\n"))
        XCTAssertNil(guide.range(of: #"\]\((?!https?:)"#, options: .regularExpression), "网页聊天里打不开指向别的文件的链接")
        XCTAssertEqual(guide.components(separatedBy: "\n# 画卡片").count, 1, "标题要降一级")

        func all(_ pattern: String) throws -> Set<String> {
            let regex = try NSRegularExpression(pattern: pattern, options: .anchorsMatchLines)
            return Set(regex.matches(in: guide, range: NSRange(guide.startIndex..., in: guide)).compactMap { Range($0.range(at: 1), in: guide).map { String(guide[$0]) } })
        }
        let commands = try all(#"\bbubble ([a-z]+)"#)
        XCTAssertGreaterThan(commands.count, 7)
        for command in commands { XCTAssertTrue(CommandLineTool.usage.contains("bubble \(command) "), command) }
        for option in try all(#"\bbubble [a-z]+ (--[a-z]+)"#) { XCTAssertTrue(CommandLineTool.usage.contains(option), option) }

        // 接口说明里只有运行脚本那一节。
        for text in ["\n## 运行脚本\n", "\n### 从 Home Assistant 运行\n", "`POST /v1/run`", "rest_command:", "| 409 |"] { XCTAssertTrue(guide.contains(text), text) }
        XCTAssertFalse(guide.contains("/hook/"))

        let origins = Set(RunRecord.Origin.allCases.map(\.variable))
        for origin in origins { XCTAssertTrue(guide.contains("`\(origin)` "), origin) }
        let code = try String(contentsOf: Self.docs.appendingPathComponent("../Packages/AgentCore/Sources/AgentCore/Runs/RunCenter.swift"), encoding: .utf8)
        for variable in try all(#"(BUBBLE_[A-Z]+)"#) { XCTAssertTrue(code.contains("\"\(variable)\""), variable) }

        for line in try all(#"^\s*#+ @param (.+)$"#) { XCTAssertNoThrow(try ScriptParameter.parse(line), line) }
        for line in try all(#"^\s*#+ @command (.+)$"#) { XCTAssertNoThrow(try ScriptCommand.parse(line, existing: []), line) }
        let cards = try all(#"^(\{"type".+\})$"#).filter { !$0.contains("…") }
        XCTAssertGreaterThan(cards.count, 10)
        for text in cards { XCTAssertEqual(try CardParser.parse(text).problems, [], text) }
    }

    // MARK: 设置项

    func testSettings() async throws {
        _ = try await client.initialize()
        try harness.core.vault.set("sk-真的密钥-123", "TOKEN", of: "传.sh")
        let content = "#!/bin/bash\n# 传上去\n# @setting KEEP number 保留几份？\n# @setting TOKEN secret 网盘的密钥\necho \"留 $KEEP 份，密钥是[$TOKEN]\"\n"

        // 没填的先说清楚，再给一个试用的值。
        let missing = try await call("try_script", ["name": "传.sh", "content": content])
        XCTAssertTrue(missing.isError)
        XCTAssertTrue(missing.text.contains("保留几份？（KEEP）") && missing.text.contains("settings"), missing.text)
        let trial = try await call("try_script", ["name": "传.sh", "content": content, "settings": ["KEEP": 3]])
        XCTAssertTrue(trial.text.contains("留 3 份，密钥是[]"), trial.text)
        XCTAssertTrue(trial.text.contains("TOKEN"), trial.text)
        let wrong = try await call("try_script", ["name": "传.sh", "content": content, "settings": ["KEEP": "很多"]])
        XCTAssertTrue(wrong.isError && wrong.text.contains("很多"), wrong.text)

        // 保存以后告诉它哪些要请用户填。
        let created = try await call("create_script", ["name": "传.sh", "content": content])
        XCTAssertTrue(created.text.contains("还有 2 项设置没填：保留几份？（KEEP）、网盘的密钥（TOKEN）"), created.text)

        var settings = Harness.settings
        settings.agent.isEnabled = true
        settings[script: "传.sh"].values = ["KEEP": "5"]
        settings[script: "传.sh"].secrets = ["TOKEN"]
        await harness.core.update(settings)
        // 填没填能看到，填了什么看不到。
        let list = try await call("list_scripts")
        XCTAssertTrue(list.text.contains("KEEP（数字，用户填了）") && list.text.contains("TOKEN（密钥，用户填了）"), list.text)
        let read = try await call("read_script", ["name": "传.sh"])
        XCTAssertTrue(read.text.contains("TOKEN（密钥，用户填了）") && !read.text.contains("真的密钥"), read.text)

        // 真的密钥要在 Mac 上同意了才给，输出里也看不到。
        let refused = Task { try await self.call("try_script", ["name": "传.sh", "use_secrets": true]) }
        var question = try await harness.nextQuestion()
        XCTAssertEqual(question.kind, .confirmTrial(secrets: ["网盘的密钥"]))
        XCTAssertNil(question.handle)
        _ = await harness.core.questions.decline(question.id)
        let no = try await refused.value
        XCTAssertTrue(no.isError, no.text)
        let agreed = Task { try await self.call("try_script", ["name": "传.sh", "use_secrets": true]) }
        question = try await harness.nextQuestion(after: question.id)
        _ = try await harness.core.questions.answer(question.id, ScriptParameter.yes)
        let yes = try await agreed.value
        XCTAssertTrue(yes.text.contains("留 5 份，密钥是[••••••]"), yes.text)
        let without = try await call("try_script", ["name": "传.sh"])
        XCTAssertTrue(without.text.contains("留 5 份，密钥是[]"), without.text)
    }

    // MARK: 小工具

    private func assertError(_ code: Int, _ body: @escaping () async throws -> Void, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("应该出错", line: line)
        } catch let error as MCPProcess.Failure {
            XCTAssertEqual(error.code, code, line: line)
        } catch {
            XCTFail("\(error)", line: line)
        }
    }
}

/// 一个最简单的 MCP 客户端。
final class MCPProcess {
    struct Failure: Error { var code: Int }

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer = Data()
    private var lastID = 100

    var isRunning: Bool { process.isRunning }

    init(_ program: URL, home: URL) throws {
        process.executableURL = program
        process.arguments = ["mcp"]
        process.environment = ["BUBBLESHELL_HOME": home.path, "PATH": "/usr/bin:/bin"]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
    }

    func close() { try? input.fileHandleForWriting.close() }

    func write(_ data: Data) throws { try input.fileHandleForWriting.write(contentsOf: data) }

    func message(_ method: String, _ params: [String: Any]?, id: Int?) throws -> Data {
        var message: [String: Any] = ["jsonrpc": "2.0", "method": method]
        message["params"] = params
        message["id"] = id
        return try JSONSerialization.data(withJSONObject: message) + Data("\n".utf8)
    }

    func line() async throws -> Data {
        while true {
            if let end = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<end])
                buffer = Data(buffer[buffer.index(after: end)...])
                return line
            }
            let handle = output.fileHandleForReading
            let chunk = await withCheckedContinuation { continuation in
                DispatchQueue.global().async { continuation.resume(returning: handle.availableData) }
            }
            guard !chunk.isEmpty else { throw ReasonError("bubble mcp 退出了") }
            buffer.append(chunk)
        }
    }

    func next() async throws -> [String: Any] {
        let line = try await line()
        return try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
    }

    func request(_ method: String, _ params: [String: Any]? = nil) async throws -> [String: Any] {
        lastID += 1
        try write(message(method, params, id: lastID))
        let answer = try await next()
        XCTAssertEqual(answer["id"] as? Int, lastID)
        if let error = answer["error"] as? [String: Any] { throw Failure(code: error["code"] as? Int ?? 0) }
        return try XCTUnwrap(answer["result"] as? [String: Any])
    }

    /// 旧的握手方式。
    func initialize() async throws -> [String: Any] {
        let result = try await request("initialize", [
            "protocolVersion": "2025-06-18", "capabilities": [String: Any](), "clientInfo": ["name": "test", "title": "Test Client", "version": "1"]
        ])
        try write(message("notifications/initialized", nil, id: nil))
        return result
    }

    func call(_ tool: String, _ arguments: [String: Any]) async throws -> (text: String, isError: Bool) {
        let result = try await request("tools/call", ["name": tool, "arguments": arguments])
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        return (content.compactMap { $0["text"] as? String }.joined(), result["isError"] as? Bool ?? false)
    }
}
