import XCTest
@testable import AgentCore

/// 自带的脚本都真的运行一遍。
final class LibraryTests: XCTestCase {
    private var harness: Harness!

    override func setUp() async throws {
        harness = try Harness(settings: Harness.settings, usesRealProcesses: true)
        let tool = Bundle(for: LibraryTests.self).bundleURL.deletingLastPathComponent().appendingPathComponent("bubble")
        try harness.paths.installTool(executable: tool)
        try await harness.core.start(settings: Harness.settings)
    }

    override func tearDown() async throws {
        await harness.core.stop()
        harness.cleanUp()
    }

    private func add(_ item: LibraryScript) throws {
        try harness.core.library.create(named: item.fileName, content: item.content())
    }

    func testEveryScriptIsComplete() throws {
        var commands: [String] = []
        for item in LibraryScript.all {
            let script = try harness.core.library.create(named: item.fileName, content: item.content())
            let info = try harness.core.library.find(script.lastPathComponent)
            XCTAssertFalse(info.summary.isEmpty, item.fileName)
            XCTAssertEqual(info.problems, [], item.fileName)
            commands += info.commands.map { $0.lowercased() }
        }
        // 自带的都放进来，命令也不会重复。
        XCTAssertEqual(Set(commands).count, commands.count, "\(commands.sorted())")
        XCTAssertEqual(Set(LibraryScript.all.map(\.fileName)).count, LibraryScript.all.count)
        // 能执行任意命令的，放进来时关着，也不给任何人。
        let command = try XCTUnwrap(LibraryScript.named("命令.sh")).settings(owner: Harness.owner)
        XCTAssertFalse(command.isEnabled)
        XCTAssertEqual(command.message?.allowed, [])
        XCTAssertEqual(LibraryScript.chat.settings(owner: Harness.owner).message?.allowed, [Harness.owner.id])
    }

    func testCards() async throws {
        for item in LibraryScript.all(in: .panel) {
            try add(item)
            let output = await harness.core.runs.runForPanel(item.fileName)
            guard case .output(let text) = output else {
                XCTFail("\(item.fileName)：\(output)")
                continue
            }
            let card = try CardParser.parse(text)
            XCTAssertEqual(card.warnings, [], item.fileName)
            XCTAssertFalse(card.items.isEmpty, item.fileName)
            XCTAssertNotNil(card.icon, item.fileName)
            print("自带卡片 \(item.fileName)：\n\(card.plainText)\n")
        }
        try harness.core.library.create(named: "模板", content: LibraryScript.cardTemplate)
        let output = await harness.core.runs.runForPanel("模板.sh")
        guard case .output(let text) = output else { return XCTFail("\(output)") }
        XCTAssertEqual(try CardParser.parse(text).title, "桌面")
    }

    func testMessageCommands() async throws {
        var settings = harness.settingsForTests { settings in
            for item in LibraryScript.all(in: .messages) { settings[script: item.fileName] = item.settings(owner: Harness.owner) }
        }
        for item in LibraryScript.all(in: .messages) { try add(item) }
        await harness.core.update(settings)
        func reply(_ text: String) async -> String {
            await harness.receive(text)
            return await harness.sender.texts.last ?? ""
        }
        let status = await reply("/status")
        print("自带命令 状态：\n\(status)\n")
        XCTAssertTrue(status.contains("macOS ") && status.contains("CPU：") && status.contains("内存：用了") && status.contains("磁盘：剩"))
        let processes = await reply("进程")
        print("自带命令 进程：\n\(processes)\n")
        XCTAssertTrue(processes.contains("%") && processes.contains("MB"))
        let help = await reply("帮助")
        XCTAssertTrue(help.contains("状态") && help.contains("聊天") && !help.contains("终端命令"), help)

        let added = await reply("提醒 10m 关火")
        XCTAssertTrue(added.contains("提醒：关火"))
        let list = await reply("提醒")
        XCTAssertTrue(list.contains("关火"))
        let number = await harness.core.reminders.list().first?.id ?? 0
        let removed = await reply("提醒 取消 \(number)")
        XCTAssertTrue(removed.contains("关火"), removed)
        let left = await harness.core.reminders.list()
        XCTAssertTrue(left.isEmpty)

        // 免打扰：脚本主动发的先不发，命令照常回复，恢复时只有一条汇总。
        let on = await reply("免打扰 两小时")
        XCTAssertTrue(on.contains("免打扰打开了") && on.contains("恢复"), on)
        try harness.add("通知.sh", "#!/bin/bash\nbubble send 到点了\n", permissions: 0o755)
        let before = await harness.sender.sent.count
        for _ in 1...3 { await harness.core.runNow(ScriptSchedule(spec: .every(seconds: 60)), of: "通知.sh") }
        let during = await harness.sender.sent.count
        XCTAssertEqual(during, before)
        let state = await reply("免打扰 查看")
        XCTAssertTrue(state.contains("已经有 3 条没发"), state)
        let summary = await reply("恢复")
        XCTAssertTrue(summary.contains("期间有 3 条没发") && summary.contains("通知.sh：3 条"), summary)
        let after = await harness.sender.sent.count
        XCTAssertEqual(after, before + 2)
        let nothing = await reply("恢复")
        XCTAssertEqual(nothing, "现在没有免打扰。")
        let typo = await reply("免打扰 不存在的")
        XCTAssertTrue(typo.contains("不是脚本的名字"), typo)
        let one = await reply("免打扰 通知 到 18:30")
        XCTAssertTrue(one.contains("“通知.sh”免打扰了"), one)
        let back = await reply("恢复 通知")
        XCTAssertEqual(back, "“通知.sh”的免打扰结束了，期间没有要发的消息。")

        let answer = await reply("今天吃什么")
        XCTAssertEqual(answer, "回答：今天吃什么")
        let fresh = await reply("新对话")
        XCTAssertFalse(fresh.isEmpty)

        // 关着的时候没有这个命令；打开了但没选人，也一样。
        let closed = await reply("/sh echo 你好")
        XCTAssertFalse(closed.contains("你好") && !closed.contains("没有这个命令"))
        settings[script: "命令.sh"].isEnabled = true
        await harness.core.update(settings)
        let refused = await reply("/sh echo 第二次")
        XCTAssertTrue(refused.contains("没有这个命令") && !refused.contains("第二次"), refused)
        settings[script: "命令.sh"].message?.allowed = [Harness.owner.id]
        await harness.core.update(settings)
        let done = await reply("/sh echo \"a  b\" | tr a-z A-Z; exit 3")
        XCTAssertEqual(done, "失败，退出码 3。\nA  B")
    }

    func testOthers() async throws {
        for item in LibraryScript.all(in: .others) { try add(item) }
        var settings = Harness.settings
        settings[script: "磁盘提醒.sh"].values = ["MIN_FREE": "999999"]
        await harness.core.update(settings)
        let low = await harness.core.runs.run(.init(script: "磁盘提醒", origin: .schedule))
        XCTAssertEqual(low.outcome, .success, low.text)
        let water = await harness.core.runs.run(.init(script: "喝水提醒", origin: .schedule))
        XCTAssertEqual(water.outcome, .success, water.text)
        let texts = await harness.sender.texts
        XCTAssertTrue(texts.first?.contains("低于 999999 GB") ?? false)
        XCTAssertEqual(texts.last, "该喝水了")

        let folder = harness.paths.root.appendingPathComponent("文 稿")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "x".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let target = harness.paths.root.appendingPathComponent("备份")
        let backup = Task {
            await self.harness.core.runs.run(.init(script: "备份文件夹", arguments: [folder.path, target.path], origin: .manual))
        }
        let question = try await harness.nextQuestion()
        _ = try await harness.core.questions.answer(question.id, ScriptParameter.yes)
        let report = await backup.value
        XCTAssertEqual(report.outcome, .success, report.text)
        let files = try FileManager.default.contentsOfDirectory(atPath: target.path)
        XCTAssertEqual(files.count, 1)

        // 要填了放到哪里才能运行；只删自己打包出来的、最旧的。
        let unset = await harness.core.runs.run(.init(script: "定期备份", origin: .schedule))
        XCTAssertTrue(unset.isMissingSettings && unset.text.contains("放到哪里？（TARGET）"), unset.text)
        let kept = harness.paths.root.appendingPathComponent("留 几份")
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        let old = ["文 稿-20260101-080000.zip", "文 稿-20260102-080000.zip", "文 稿-最终版.zip", "别的-20260101-080000.zip"]
        for name in old { try Data().write(to: kept.appendingPathComponent(name)) }
        settings[script: "定期备份.sh"].values = ["SOURCE": folder.path, "TARGET": kept.path, "KEEP": "2"]
        await harness.core.update(settings)
        let regular = await harness.core.runs.run(.init(script: "定期备份", origin: .schedule))
        XCTAssertEqual(regular.outcome, .success, regular.text)
        XCTAssertTrue(regular.text.contains("删掉旧的 文 稿-20260101-080000.zip"), regular.text)
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: kept.path))
        XCTAssertEqual(left.count, 4)
        XCTAssertTrue(left.isSuperset(of: old.dropFirst()), "\(left)")
        settings[script: "定期备份.sh"].values["TARGET"] = folder.appendingPathComponent("里面").path
        await harness.core.update(settings)
        let inside = await harness.core.runs.run(.init(script: "定期备份", origin: .schedule))
        XCTAssertEqual(inside.outcome, .failed, inside.text)
    }

    func testSchedulesThatComeWithScripts() throws {
        let item = try XCTUnwrap(LibraryScript.named("喝水提醒.sh"))
        try add(item)
        var settings = Harness.settings
        settings[script: item.fileName] = item.settings(owner: Harness.owner)
        settings[script: item.fileName].values["EVERY"] = "90m"
        settings.followSettings(of: harness.core.library.list())
        let schedule = try XCTUnwrap(settings[script: item.fileName].schedules.first)
        XCTAssertTrue(schedule.isPaused)
        XCTAssertEqual(schedule.spec, .every(seconds: 5400))
    }
}
