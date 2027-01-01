import XCTest
@testable import AgentCore

/// 脚本的设置项：怎么声明、用谁的值、密钥怎么存、怎么交给脚本。
final class SettingTests: XCTestCase {
    private var harness: Harness!

    override func tearDown() async throws { harness?.cleanUp() }

    private func info(_ lines: String...) -> ScriptInfo {
        ScriptLibrary.info(of: URL(fileURLWithPath: "/tmp/测试.sh"), content: Data(((["#!/bin/bash", "# 说明"] + lines).joined(separator: "\n") + "\necho\n").utf8))
    }

    // MARK: 声明

    func testDeclarations() throws {
        let script = info(
            "# @param 文件夹 choice 这次备份哪个？ 文稿 照片 default=文稿",
            "# @setting TARGET folder 放到哪里？",
            "# @setting EVERY duration 隔多久备份一次？ default=72h",
            "// @setting KEEP number 保留 几份？ default=7",
            "# @setting PREFIX 文件名开头写什么？ default=备份",
            "# @setting SIZE choice 压缩得多小？ 快 适中 最小 default=适中",
            "# @setting UPLOAD yesno 同时传到网盘？",
            "# @setting DISK_KEY secret 网盘的密钥 optional"
        )
        XCTAssertEqual(script.problems, [])
        XCTAssertEqual(script.parameters.map(\.name), ["文件夹"])
        XCTAssertEqual(script.settings.map(\.name), ["TARGET", "EVERY", "KEEP", "PREFIX", "SIZE", "UPLOAD", "DISK_KEY"])
        XCTAssertEqual(script.settings.map(\.kind), [.folder, .duration, .number, .text, .choice(["快", "适中", "最小"]), .yesNo, .secret])
        XCTAssertEqual(script.settings.map(\.fallback), [nil, "72h", "7", "备份", "适中", "no", ""])
        XCTAssertEqual(script.settings[2].question, "保留 几份？")
    }

    func testWrongDeclarationsAreExplained() {
        let wrong = [
            "PATH text 路径": "要用的", "BUBBLE_CHAT text x": "要用的", "bash_env text x": "要用的", "保留 number x": "英文字母", "9A text x": "英文字母",
            "KEY secret 密钥 default=abc": "密钥不能写在脚本里", "N number 几个？ default=很多": "默认值不对", "D duration 多久？ default=一会儿": "默认值不对",
            "F folder 哪里？ default=文稿": "默认值不对", "C choice 哪个？ 只有一个": "至少两个选项", "X date 哪天？": "不认识的类型"
        ]
        for (line, reason) in wrong {
            let script = info("# @setting \(line)")
            XCTAssertEqual(script.settings, [], line)
            XCTAssertEqual(script.problems.count, 1, line)
            XCTAssertTrue(script.problems.first?.hasPrefix("第 3 行的 @setting 不对") ?? false, "\(script.problems)")
            XCTAssertTrue(script.problems.first?.contains(reason) ?? false, "\(line)：\(script.problems)")
        }
        let twice = info("# @setting A text 甲", "# @setting A number 乙")
        XCTAssertEqual(twice.settings.count, 1)
        XCTAssertEqual(twice.problems.count, 1)
        // 参数里用不了只有设置项才有的类型。
        XCTAssertEqual(info("# @param 密码 secret 密码是？").problems.count, 1)
    }

    func testValues() throws {
        func value(_ kind: ScriptSetting.Kind, _ text: String) throws -> String { try ScriptSetting(name: "X", kind: kind).value(from: text) }
        XCTAssertEqual(try value(.duration, "60m"), "60m")
        XCTAssertEqual(try value(.duration, "1h60m"), "2h")
        XCTAssertEqual(try value(.duration, "90分钟"), "90m")
        XCTAssertEqual(try value(.folder, "~/备份/ "), "~/备份")
        XCTAssertEqual(try value(.yesNo, "是"), "yes")
        XCTAssertThrowsError(try value(.folder, "备份"))
        XCTAssertThrowsError(try value(.duration, "很久"))
        XCTAssertThrowsError(try value(.choice(["甲", "乙"]), "丙"))
        XCTAssertEqual(ScriptSetting(name: "EVERY", kind: .duration).variables(for: "90m"), ["EVERY": "90m", "EVERY_SECONDS": "5400"])
        XCTAssertEqual(ScriptSetting(name: "TO", kind: .folder).variables(for: "~/备份"), ["TO": NSHomeDirectory() + "/备份"])
    }

    // MARK: 用谁的

    func testOwnThenSharedThenDefault() {
        let script = info("# @setting CITY text 哪个城市？ default=北京", "# @setting KEY secret 密钥", "# @setting NOTE text 备注 optional")
        var settings = AppSettings()
        func now(_ index: Int) -> ResolvedSetting { settings.resolve(script)[index] }
        XCTAssertEqual(now(0).value, "北京")
        XCTAssertEqual(now(0).source, .standard)
        XCTAssertEqual(now(2).value, "")
        XCTAssertEqual(settings.missingSettings(of: script).map(\.name), ["KEY"])

        settings.variables = [SharedVariable(name: "CITY", value: "上海"), SharedVariable(name: "KEY", kind: .secret)]
        XCTAssertEqual(now(0).value, "上海")
        XCTAssertEqual(now(0).source, .shared)
        XCTAssertEqual(now(1).source, .shared)
        XCTAssertNil(now(1).value)
        XCTAssertEqual(settings.missingSettings(of: script), [])
        XCTAssertEqual(settings.users(of: settings.variables[0], in: [script]).count, 1)
        // 共用的清空了，就当没有。
        settings.variables[0].value = ""
        XCTAssertEqual(now(0).value, "北京")
        settings.variables[0].value = "上海"

        settings[script: script.fileName].values["CITY"] = "杭州"
        settings[script: script.fileName].secrets = ["KEY"]
        XCTAssertEqual(now(0).value, "杭州")
        XCTAssertEqual(now(0).source, .own)
        XCTAssertEqual(now(1).source, .own)
        XCTAssertEqual(settings.users(of: settings.variables[0], in: [script]).count, 0)
    }

    /// 脚本改了声明，填过的不合适了：说出来，用默认的，填过的留着。
    func testChangedDeclarations() {
        var settings = AppSettings()
        settings[script: "测试.sh"].values = ["KEEP": "很多", "OLD": "以前的"]
        settings[script: "测试.sh"].secrets = ["TOKEN"]
        let script = info("# @setting KEEP number 保留几份？ default=7", "# @setting TOKEN text 以前是密钥 default=x")
        let keep = settings.resolve(script)[0]
        XCTAssertEqual(keep.value, "7")
        XCTAssertTrue(keep.problem?.contains("很多") ?? false)
        XCTAssertEqual(settings.leftoverSettings(of: script), ["OLD", "TOKEN"])
        let needed = info("# @setting KEEP number 保留几份？")
        XCTAssertEqual(settings.missingSettings(of: needed).map(\.name), ["KEEP"])
        XCTAssertEqual(settings[script: "测试.sh"].values["KEEP"], "很多")
        // 共用的变量类型对不上时也说清楚。
        settings.variables = [SharedVariable(name: "TOKEN", kind: .secret)]
        XCTAssertTrue(settings.resolve(script)[1].problem?.contains("是密钥") ?? false)
    }

    // MARK: 定时跟着设置项

    func testSchedulesFollowSettings() async throws {
        let script = info("# @setting EVERY duration 隔多久？ default=60m")
        let schedule = ScriptSchedule(spec: .every(seconds: 3600), follows: "EVERY")
        var settings = AppSettings()
        settings[script: script.fileName].schedules = [schedule, ScriptSchedule(spec: .every(seconds: 7200))]
        let scheduler = Scheduler(file: nil)
        let start = Date(timeIntervalSince1970: 1_798_776_000)
        settings.followSettings(of: [script])
        await scheduler.update(settings, now: start)
        var next = await scheduler.upcoming.schedules[schedule.id]?.date
        XCTAssertEqual(next, start.addingTimeInterval(3600))

        // 过了 40 分钟改成 90 分钟，从改的时候算起。
        let later = start.addingTimeInterval(2400)
        settings[script: script.fileName].values["EVERY"] = "90m"
        settings.followSettings(of: [script])
        XCTAssertEqual(settings[script: script.fileName].schedules.map(\.spec), [.every(seconds: 5400), .every(seconds: 7200)])
        await scheduler.update(settings, now: later)
        next = await scheduler.upcoming.schedules[schedule.id]?.date
        XCTAssertEqual(next, later.addingTimeInterval(5400))

        // 太短的按一分钟，设置项没有了就保持原来的。
        settings[script: script.fileName].values["EVERY"] = "10s"
        settings.followSettings(of: [script])
        XCTAssertEqual(settings[script: script.fileName].schedules[0].spec, .every(seconds: 60))
        let gone = info("# @setting OTHER duration 别的 default=5h")
        settings.followSettings(of: [gone])
        XCTAssertEqual(settings[script: script.fileName].schedules[0].spec, .every(seconds: 60))
        XCTAssertNil(settings.followed(settings[script: script.fileName].schedules[0], in: gone))
    }

    // MARK: 密钥

    /// 有条目但不让读，就像更新以后用户点了“拒绝”。
    private final class LockedStore: SecretStoring, @unchecked Sendable {
        var writes = 0
        func secret(for key: SecretKey) -> String? { nil }
        func hasSecret(for key: SecretKey) -> Bool { true }
        func setSecret(_ value: String?, for key: SecretKey) throws { writes += 1 }
    }

    func testVault() throws {
        let store = InMemorySecretStore()
        let vault = ScriptVault(store: store)
        try vault.set("共用的密钥", "KEY", of: nil)
        try vault.set("自己的密钥", "KEY", of: "甲.sh")
        XCTAssertEqual(try vault.values([("KEY", nil)]), ["KEY": "共用的密钥"])
        XCTAssertEqual(try vault.values([("KEY", "甲.sh"), ("KEY2", "甲.sh")]), ["KEY": "自己的密钥"])
        // 全在一个条目里，重新打开还在。
        XCTAssertNotNil(store.secret(for: .scriptSecrets))
        let reopened = ScriptVault(store: store)
        try reopened.rename("甲.sh", to: "乙.sh")
        XCTAssertEqual(try reopened.values([("KEY", "甲.sh")]), [:])
        XCTAssertEqual(try reopened.values([("KEY", "乙.sh")]), ["KEY": "自己的密钥"])
        try reopened.forget("乙.sh")
        try reopened.set(nil, "KEY", of: nil)
        XCTAssertNil(store.secret(for: .scriptSecrets))

        // 读不出来时不能当成空的，不然一存就把原来的盖掉了。
        let locked = LockedStore()
        XCTAssertThrowsError(try ScriptVault(store: locked).set("新的", "KEY", of: nil))
        XCTAssertThrowsError(try ScriptVault(store: locked).values([("KEY", nil)]))
        XCTAssertEqual(locked.writes, 0)
    }

    func testMasking() throws {
        let vault = ScriptVault(store: InMemorySecretStore())
        try vault.set("abcdef123", "A", of: nil)
        try vault.set("abcdef", "B", of: nil)
        try vault.set("42", "C", of: nil)
        XCTAssertEqual(vault.mask("用 abcdef123 和 abcdef，还有 42"), "用 •••••• 和 ••••••，还有 42")
        // 换掉的旧密钥也继续遮。
        try vault.set("zyxwvu", "A", of: nil)
        XCTAssertEqual(vault.mask("abcdef123 zyxwvu"), "•••••• ••••••")
    }

    // MARK: 运行

    private func start(_ change: (inout AppSettings) -> Void = { _ in }) async throws {
        var settings = Harness.settings
        change(&settings)
        harness = try Harness(settings: settings, usesRealProcesses: true)
        await harness.core.update(settings)
    }

    private func run(_ script: String, _ origin: RunRecord.Origin = .manual) async -> RunCenter.Report {
        await harness.core.runs.run(.init(script: script, origin: origin))
    }

    func testScriptsGetTheirSettings() async throws {
        try await start {
            $0.variables = [SharedVariable(name: "CITY", value: "上海"), SharedVariable(name: "OTHER", value: "没声明")]
            $0[script: "甲.sh"].values = ["EVERY": "90m", "NOTE": "两个  空格 $HOME `x` \"引号\""]
        }
        try harness.add("甲.sh", """
        #!/bin/bash
        # @setting EVERY duration 多久？ default=60m
        # @setting CITY text 城市
        # @setting NOTE text 备注 optional
        # @setting ON yesno 开不开？
        echo "$EVERY|$EVERY_SECONDS|$CITY|$NOTE|$ON|${OTHER-没有}|${BUBBLE_SCRIPT:+有}"

        """)
        let report = await run("甲")
        XCTAssertEqual(report.text, "90m|5400|上海|两个  空格 $HOME `x` \"引号\"|no|没有|有", report.text)
        let panel = await harness.core.runs.runForPanel("甲.sh")
        XCTAssertEqual(panel, .output(report.text + "\n"))

        // 说明里写的其他语言的用法。
        try harness.add("乙.applescript", """
        #!/usr/bin/osascript
        -- @setting CITY text 城市
        on run argv
            return do shell script "echo \\"$CITY\\""
        end run

        """)
        let apple = await run("乙.applescript")
        XCTAssertEqual(apple.text, "上海", apple.text)
        try harness.add("丙.js", """
        #!/usr/bin/osascript -l JavaScript
        // @setting CITY text 城市
        ObjC.unwrap($.NSProcessInfo.processInfo.environment.objectForKey("CITY"))

        """, permissions: 0o755)
        let script = await run("丙.js")
        XCTAssertEqual(script.text, "上海", script.text)
    }

    func testMissingSettingsStopTheRunAndAreToldOnce() async throws {
        var settings = Harness.settings
        let schedule = ScriptSchedule(spec: .every(seconds: 60))
        settings[script: "乙.sh"].schedules = [schedule]
        try await start { $0 = settings }
        try harness.add("乙.sh", "#!/bin/bash\n# @setting TARGET folder 放到哪里？\n# @setting KEY secret 密钥\ntouch \"$TARGET/x\"\n")
        let report = await run("乙")
        XCTAssertEqual(report.outcome, .stopped)
        XCTAssertTrue(report.isMissingSettings)
        XCTAssertTrue(report.text.contains("还有 2 项设置没填") && report.text.contains("放到哪里？（TARGET）") && report.text.contains("密钥（KEY）"), report.text)
        guard case .failed(let reason) = await harness.core.runs.runForPanel("乙.sh") else { return XCTFail("不该画出来") }
        XCTAssertTrue(reason.contains("TARGET"), reason)

        // 定时每次都碰到，只告诉一次。
        for _ in 1...3 { await harness.core.runNow(schedule, of: "乙.sh") }
        let told = await harness.sender.texts
        XCTAssertEqual(told.count, 1)
        XCTAssertTrue(told.first?.contains("还有 2 项设置没填") ?? false)
    }

    func testSecretsReachTheScriptAndNowhereElse() async throws {
        try await start {
            $0[script: "丙.sh"].secrets = ["KEY"]
            $0[script: "丁.sh"].secrets = ["KEY"]
        }
        try harness.core.vault.set("sk-abc'\"$x 123", "KEY", of: "丙.sh")
        try harness.add("丙.sh", "#!/bin/bash\n# @setting KEY secret 密钥\n[ \"$KEY\" = \"sk-abc'\\\"\\$x 123\" ] && echo 对 \"$KEY\"\n")
        let report = await run("丙")
        XCTAssertEqual(report.outcome, .success, report.text)
        XCTAssertEqual(report.text, "对 ••••••")
        XCTAssertEqual(report.output, "对 ••••••\n")
        let record = await harness.core.history.runs(of: "丙.sh").first
        XCTAssertEqual(record?.output, "对 ••••••")
        // 别的程序调用，可能就是要用它的输出，原样给；历史里还是遮着。
        let external = await run("丙", .external)
        XCTAssertEqual(external.output, "对 sk-abc'\"$x 123\n")
        XCTAssertEqual(external.text, "对 ••••••")
        // 设置文件里只有名字。
        var saved = AppSettings()
        saved[script: "丙.sh"].secrets = ["KEY"]
        let json = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
        XCTAssertFalse(json.contains("sk-abc"))
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8)), saved)

        // 说是填了，钥匙串里却没有：不运行，说清楚。
        try harness.add("丁.sh", "#!/bin/bash\n# @setting KEY secret 丁的密钥\necho 跑了\n")
        let lost = await run("丁")
        XCTAssertEqual(lost.outcome, .failed)
        XCTAssertTrue(lost.text.contains("丁的密钥"), lost.text)
    }
}
