import XCTest
@testable import AgentCore

/// 命令写在脚本里：怎么声明，重复了归谁，以前填在设置里的怎么搬过来。
final class CommandTests: XCTestCase {
    private func info(_ text: String, _ name: String = "a.sh") -> ScriptInfo {
        ScriptLibrary.info(of: URL(fileURLWithPath: "/\(name)"), content: Data(text.utf8))
    }

    // MARK: 声明

    func testDeclarations() {
        let script = info("""
        #!/bin/bash
        # 备份
        # @command 备份
        # @command /backup
        # @param 文件夹
        # @param 天数 number 几天？ default=7
        # @anything
        """)
        XCTAssertEqual(script.commands, ["备份", "backup"])
        XCTAssertTrue(script.takesAnything)
        XCTAssertEqual(script.problems, [])
        XCTAssertEqual(script.usage, "文件夹 [天数]")
        XCTAssertEqual(info("// @command 看看\nx", "a.js").commands, ["看看"])
        XCTAssertFalse(info("#!/bin/bash\n# 说明").takesAnything)
    }

    func testBadDeclarationsAreExplained() {
        let script = info("""
        # @command 备份 backup
        # @command
        # @command 更多
        # @command MORE
        # @command 照片
        # @command ／照片
        # @anything 都要
        """)
        XCTAssertEqual(script.commands, ["照片"])
        XCTAssertFalse(script.takesAnything)
        XCTAssertEqual(script.problems.count, 6)
        XCTAssertTrue(script.problems[0].contains("一行写一个"), script.problems[0])
        XCTAssertTrue(script.problems[2].contains("BubbleShell 自己要用"), script.problems[2])
        XCTAssertTrue(script.problems[4].contains("写了两次"), script.problems[4])
    }

    // MARK: 重复了归谁

    private func script(_ name: String, _ commands: [String], anything: Bool = false) -> ScriptInfo {
        ScriptInfo(fileName: name, summary: "", url: URL(fileURLWithPath: "/\(name)"), commands: commands, takesAnything: anything)
    }

    private func turnOn(_ names: String...) -> AppSettings {
        var settings = AppSettings()
        for name in names { settings[script: name].message = MessageTrigger(allowed: [Harness.owner.id]) }
        return settings
    }

    func testTheFirstToUseACommandKeepsIt() throws {
        let old = script("旧.sh", ["备份", "照片"]), new = script("新.sh", ["备份", "BACKUP"])
        // 名字排在前面的后来才声明，也抢不走。
        let late = script("A.sh", ["备份", "backup"])
        var settings = turnOn("旧.sh")
        settings.arrangeCommands(of: [old])
        settings[script: "新.sh"].message = MessageTrigger(allowed: [Harness.owner.id])
        settings.arrangeCommands(of: [new, old])
        settings[script: "A.sh"].message = MessageTrigger(allowed: [Harness.owner.id])
        let all = [late, new, old]
        settings.arrangeCommands(of: all)
        // 存盘再读回来，次序不变。
        settings = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        var table = CommandTable(scripts: all, settings: settings)
        XCTAssertEqual(table.script(for: "备份")?.script, "旧.sh")
        XCTAssertEqual(table.script(for: "/Backup")?.script, "新.sh")
        XCTAssertEqual(table.occupant(of: "备份", besides: "新.sh"), "旧.sh")
        XCTAssertEqual(table.occupant(of: "backup", besides: "A.sh"), "新.sh")
        XCTAssertNil(table.occupant(of: "照片", besides: "旧.sh"))
        XCTAssertNil(table.occupant(of: "备份", besides: "旧.sh"))

        // 改名不算后来的。
        settings.rename("旧.sh", to: "最旧.sh")
        let renamed = [late, new, script("最旧.sh", ["备份", "照片"])]
        settings.arrangeCommands(of: renamed)
        table = CommandTable(scripts: renamed, settings: settings)
        XCTAssertEqual(table.script(for: "备份")?.script, "最旧.sh")

        // 停用以后轮到下一个，再打开时排到最后。
        settings[script: "最旧.sh"].isEnabled = false
        settings.arrangeCommands(of: renamed)
        XCTAssertEqual(CommandTable(scripts: renamed, settings: settings).script(for: "备份")?.script, "新.sh")
        settings[script: "最旧.sh"].isEnabled = true
        settings.arrangeCommands(of: renamed)
        XCTAssertEqual(settings.commandOrder["备份"], ["新.sh", "A.sh", "最旧.sh"])
        // 关掉收消息、不再声明、删掉，也都让出来。
        settings[script: "新.sh"].message = nil
        settings.arrangeCommands(of: renamed)
        XCTAssertEqual(settings.commandOrder["备份"], ["A.sh", "最旧.sh"])
        settings.arrangeCommands(of: [script("A.sh", []), script("最旧.sh", ["备份"])])
        XCTAssertEqual(settings.commandOrder, ["备份": ["最旧.sh"]])
        settings.forget("最旧.sh")
        XCTAssertEqual(settings.commandOrder, [:])
    }

    /// 没打开的脚本不占着命令，但看得到已经归了谁。
    func testScriptsThatAreOffDoNotHoldCommands() {
        var settings = turnOn("b.sh")
        // 打开了，但一个人都没允许，也响应不了。
        settings[script: "0.sh"].message = MessageTrigger()
        let table = CommandTable(scripts: ["0.sh", "a.sh", "b.sh"].map { script($0, ["备份"]) }, settings: settings)
        XCTAssertEqual(table.script(for: "备份")?.script, "b.sh")
        XCTAssertEqual(table.occupant(of: "备份", besides: "a.sh"), "b.sh")
    }

    func testOnlyOneScriptTakesEverythingElse() {
        var settings = turnOn("b.sh")
        let all = [script("a.sh", ["a"], anything: true), script("b.sh", [], anything: true)]
        settings.arrangeCommands(of: all)
        settings[script: "a.sh"].message = MessageTrigger(allowed: [Harness.owner.id])
        settings.arrangeCommands(of: all)
        let table = CommandTable(scripts: all, settings: settings)
        XCTAssertEqual(table.fallback, "b.sh")
        XCTAssertEqual(table.fallbackOccupant(besides: "a.sh"), "b.sh")
        XCTAssertNil(table.fallbackOccupant(besides: "b.sh"))
        XCTAssertEqual(table.script(for: "a")?.script, "a.sh")
    }

    /// 真的收到重复的命令时，只运行先用的那个；另一条不重复的照常。
    func testOnlyTheFirstRunsWhenAMessageArrives() async throws {
        var settings = Harness.settings
        settings.allow([Harness.owner], "后来.sh")
        settings.allow([Harness.owner], "先用.sh")
        settings.commandOrder = ["备份": ["先用.sh", "后来.sh"]]
        let harness = try Harness(settings: settings)
        addTeardownBlock { harness.cleanUp() }
        try harness.add("先用.sh", "#!/bin/bash\n# 先来的\n", command: "备份")
        try harness.add("后来.sh", "#!/bin/bash\n# 后来的\n# @command 备份\n# @command 照片\n")
        await harness.receive("备份")
        await harness.receive("照片")
        let first = await harness.core.history.runs(of: "先用.sh"), second = await harness.core.history.runs(of: "后来.sh")
        XCTAssertEqual([first.count, second.count], [1, 1])
        let list = await harness.core.messages.commandList(for: Harness.owner)
        XCTAssertTrue(list.contains("\n备份：先来的") && list.contains("\n照片：后来的") && !list.contains("备份：后来的"), list)
    }

    // MARK: 从 0.4.0 更新

    func testOldSettingsAreWrittenIntoTheScripts() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        try harness.add("备份.sh", "#!/bin/bash\n# 备份文稿\n# @param 天数 number\necho 好\n", permissions: 0o755)
        try harness.add("看.js", "#!/usr/bin/env node\nconsole.log(1)\n")
        try harness.add("聊天.sh", "#!/bin/bash\r\n# 聊天\r\necho\r\n")
        try harness.add("状态.sh", "#!/bin/bash\n# 状态\n# @command 状态\n")
        try harness.add("天气.sh", "#!/bin/bash\n# 天气\n")
        let me = Harness.owner.id.uuidString
        let old = """
        {"scripts": {
          "备份.sh": {"message": {"kind": "command", "words": ["备份", "/backup", "备份"], "allowed": ["\(me)"]}},
          "看.js": {"message": {"kind": "command", "words": ["看"], "allowed": []}},
          "聊天.sh": {"message": {"kind": "anything", "words": [], "allowed": ["\(me)"]}},
          "状态.sh": {"message": {"kind": "command", "words": ["我改过的名字"], "allowed": ["\(me)"]}},
          "天气.sh": {"message": {"kind": "keyword", "words": ["天气"], "allowed": ["\(me)"]}},
          "不在了.sh": {"message": {"kind": "command", "words": ["x"], "allowed": []}}
        }}
        """
        var settings = try JSONDecoder().decode(AppSettings.self, from: Data(old.utf8))
        // 中途存过一次盘，还没搬的也不会丢。
        settings = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        let move = settings.moveCommands(into: harness.core.library)
        XCTAssertEqual(move.failures, [])
        XCTAssertEqual(move.edits.map(\.script), ["备份.sh", "看.js", "聊天.sh"].sorted())
        XCTAssertEqual(move.edits.first { $0.script == "备份.sh" }?.previous, "#!/bin/bash\n# 备份文稿\n# @param 天数 number\necho 好\n")
        func text(_ name: String) throws -> String {
            try String(contentsOf: harness.paths.scriptsDirectory.appendingPathComponent(name), encoding: .utf8)
        }
        XCTAssertEqual(try text("备份.sh"), "#!/bin/bash\n# 备份文稿\n# @command 备份\n# @command backup\n# @param 天数 number\necho 好\n")
        XCTAssertEqual(try text("看.js"), "#!/usr/bin/env node\n// @command 看\nconsole.log(1)\n")
        XCTAssertEqual(try text("聊天.sh"), "#!/bin/bash\r\n# 聊天\r\n# @anything\r\necho\r\n")
        // 脚本里已经声明了的，以脚本为准。
        XCTAssertEqual(try text("状态.sh"), "#!/bin/bash\n# 状态\n# @command 状态\n")
        // 关键词不会悄悄变成命令，留着告诉用户。
        XCTAssertEqual(try text("天气.sh"), "#!/bin/bash\n# 天气\n")
        XCTAssertEqual(settings[script: "天气.sh"].message?.oldKeywords, ["天气"])
        XCTAssertEqual(settings[script: "备份.sh"].message, MessageTrigger(allowed: [Harness.owner.id]))
        let mode = try FileManager.default.attributesOfItem(
            atPath: harness.paths.scriptsDirectory.appendingPathComponent("备份.sh").path
        )[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o755)

        // 只搬一次。以后在脚本里删掉的，不会又写回来。
        try harness.add("备份.sh", "#!/bin/bash\n# 备份文稿\n")
        XCTAssertEqual(settings.moveCommands(into: harness.core.library), CommandMove())
    }

    /// 自带的脚本从 0.4.0 搬过来，和这一版带的一模一样。
    func testLibraryScriptsEndUpTheSame() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        var parts: [String] = []
        for item in LibraryScript.all(in: .messages) {
            let content = try item.content()
            let script = ScriptLibrary.info(of: URL(fileURLWithPath: "/\(item.fileName)"), content: Data(content.utf8))
            XCTAssertFalse(script.commands.isEmpty && !script.takesAnything, item.fileName)
            let old = content.components(separatedBy: "\n").filter { !$0.hasPrefix("# @command") && $0 != "# @anything" }.joined(separator: "\n")
            try harness.add(item.fileName, old)
            let words = script.commands.map { "\"\($0)\"" }.joined(separator: ", ")
            parts.append("\"\(item.fileName)\": {\"message\": {\"kind\": \"\(script.takesAnything ? "anything" : "command")\", \"words\": [\(words)], \"allowed\": []}}")
        }
        var settings = try JSONDecoder().decode(AppSettings.self, from: Data("{\"scripts\": {\(parts.joined(separator: ", "))}}".utf8))
        XCTAssertEqual(settings.moveCommands(into: harness.core.library).edits.count, LibraryScript.all(in: .messages).count)
        for item in LibraryScript.all(in: .messages) {
            let url = harness.paths.scriptsDirectory.appendingPathComponent(item.fileName)
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), try item.content(), item.fileName)
        }
    }

    func testScriptsThatCannotBeWrittenAreReported() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        // 编译好的程序，开头写不了声明。
        try Data([0xCF, 0xFA, 0xED, 0xFE, 0, 0, 0]).write(to: harness.paths.scriptsDirectory.appendingPathComponent("工具"))
        let old = "{\"scripts\": {\"工具\": {\"message\": {\"kind\": \"command\", \"words\": [\"工具\"], \"allowed\": []}}}}"
        var settings = try JSONDecoder().decode(AppSettings.self, from: Data(old.utf8))
        let move = settings.moveCommands(into: harness.core.library)
        XCTAssertEqual(move.failures, ["工具"])
        XCTAssertEqual(settings[script: "工具"].message?.oldCommands, ["工具"])
    }
}
