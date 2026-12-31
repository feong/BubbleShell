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
        XCTAssertEqual(script.commands, [ScriptCommand("备份"), ScriptCommand("backup")])
        XCTAssertEqual(script.words, ["备份", "backup"])
        XCTAssertTrue(script.takesAnything)
        XCTAssertEqual(script.problems, [])
        XCTAssertEqual(script.usage, "文件夹 [天数]")
        XCTAssertEqual(info("// @command 看看\nx", "a.js").words, ["看看"])
        XCTAssertFalse(info("#!/bin/bash\n# 说明").takesAnything)
    }

    func testBadDeclarationsAreExplained() {
        let script = info("""
        # @command 备份、backup
        # @command
        # @command 更多
        # @command MORE
        # @command 照片
        # @command ／照片
        # @anything 都要
        """)
        XCTAssertEqual(script.words, ["照片"])
        XCTAssertFalse(script.takesAnything)
        XCTAssertEqual(script.problems.count, 6)
        XCTAssertTrue(script.problems[0].contains("一行只写一条"), script.problems[0])
        XCTAssertTrue(script.problems[2].contains("BubbleShell 自己要用"), script.problems[2])
        XCTAssertTrue(script.problems[4].contains("写了两次"), script.problems[4])
    }

    // MARK: 子命令和别名

    private static let tv = """
    #!/bin/bash
    # Apple TV 看了多久
    # @command tv alias=电视
    # @command tv pause 先不提醒 alias=暂停,p
    # @command tv resume 接着提醒 alias=恢复
    # @command tv add <分钟> 今天多给一点 时间
    # @command tv limit <分钟> [星期] alias=上限
    # @command 时长

    """

    func testSubcommands() {
        let script = info(Self.tv)
        XCTAssertEqual(script.problems, [])
        XCTAssertEqual(script.commands, [
            ScriptCommand("tv", aliases: ["电视"]),
            ScriptCommand("tv", "pause", summary: "先不提醒", aliases: ["暂停", "p"]),
            ScriptCommand("tv", "resume", summary: "接着提醒", aliases: ["恢复"]),
            ScriptCommand("tv", "add", arguments: "<分钟>", summary: "今天多给一点 时间"),
            ScriptCommand("tv", "limit", arguments: "<分钟> [星期]", aliases: ["上限"]),
            ScriptCommand("时长")
        ])
        // 能单独发的只有第一个词和它的别名。
        XCTAssertEqual(script.words, ["tv", "电视", "时长"])
        XCTAssertEqual(script.commands[1].name, "tv pause")
        XCTAssertEqual(script.commands(under: "电视").map(\.name), ["tv", "tv pause", "tv resume", "tv add", "tv limit"])
        XCTAssertEqual(info("# @command 天气 <城市>").commands, [ScriptCommand("天气", arguments: "<城市>")])
    }

    func testTheScriptAlwaysGetsTheOfficialName() {
        let script = info(Self.tv)
        func official(_ text: String) -> String { script.official(text, after: script.official("电视")) }
        XCTAssertEqual(script.official("电视"), "tv")
        XCTAssertEqual(official("暂停"), "pause")
        XCTAssertEqual(official("Ｐ"), "pause")
        XCTAssertEqual(official("PAUSE 30"), "pause 30")
        XCTAssertEqual(official("上限  90 周末"), "limit  90 周末")
        // 没声明过的、参数里碰巧一样的，都不动。
        XCTAssertEqual(official("status 暂停"), "status 暂停")
        XCTAssertEqual(official(""), "")
        XCTAssertEqual(script.official("暂停", after: "时长"), "暂停")
    }

    func testRepeatedSubcommandsAndAliasesAreExplained() {
        let script = info("""
        # @command tv alias=电视
        # @command tv pause alias=p
        # @command tv PAUSE
        # @command tv play alias=p
        # @command tv stop alias=stop
        # @command 电视 开
        # @command 看 alias=tv
        # @command 听 alias=更多
        # @command 备份 pause alias=p
        """)
        XCTAssertEqual(script.commands.map(\.name), ["tv", "tv pause", "备份 pause"])
        XCTAssertEqual(script.problems.count, 6)
        for (index, words) in ["“tv PAUSE”写了两次|已经是“tv pause”的了", "“p”已经是“tv pause”的了", "“stop”写了两次", "“电视”已经是“tv”的了", "“tv”已经是另一条命令了", "BubbleShell 自己要用"].enumerated() {
            guard script.problems.indices.contains(index) else { return }
            XCTAssertTrue(words.split(separator: "|").contains { script.problems[index].contains($0) }, script.problems[index])
        }
    }

    func testAliasesWorkInMessages() async throws {
        var settings = Harness.settings
        for name in ["tv.sh", "帮助.sh"] { settings.allow([Harness.owner], name) }
        let harness = try Harness(settings: settings)
        addTeardownBlock { harness.cleanUp() }
        try harness.add("tv.sh", Self.tv)
        try harness.core.library.create(named: "帮助.sh", content: try XCTUnwrap(LibraryScript.named("帮助.sh")).content())
        await harness.receive("tv 暂停")
        await harness.receive("电视 加 5")
        await harness.receive("/TV ADD 30")
        let requests = await harness.runner.requests
        XCTAssertEqual(requests.map { Array($0.arguments.dropFirst()) }, [["pause"], ["加", "5"], ["add", "30"]])
        XCTAssertEqual(requests.map { $0.environment?["BUBBLE_COMMAND"] }, ["tv", "tv", "tv"])
        XCTAssertEqual(requests.first?.environment?["BUBBLE_MESSAGE"], "tv 暂停")

        let list = await harness.core.messages.commandList(for: Harness.owner)
        XCTAssertTrue(list.contains("\ntv …：Apple TV 看了多久\n"), list)
        XCTAssertTrue(list.hasSuffix("例如发“帮助 tv”看全部用法。"), list)
        let about = await harness.core.messages.commandList(for: Harness.owner, about: "电视")
        XCTAssertEqual(about, """
        tv：Apple TV 看了多久（也可以写电视）
        tv pause：先不提醒（也可以写暂停、p）
        tv resume：接着提醒（也可以写恢复）
        tv add <分钟>：今天多给一点 时间
        tv limit <分钟> [星期]（也可以写上限）
        """)
        // 没有给他用的，不说有。
        let friend = await harness.core.messages.commandList(for: Harness.friend, about: "tv")
        XCTAssertEqual(friend, "没有“tv”这条命令。现在没有你能用的命令。")
    }

    /// 自带的“帮助”没改过就换成新的，改过的不动。
    func testUnchangedLibraryScriptsAreUpdated() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let old = "#!/bin/bash\n# 列出能用的命令\n# @command 帮助\n# @command help\nbubble commands\n"
        try harness.add("帮助.sh", old, permissions: 0o700)
        XCTAssertEqual(LibraryScript.updateUnchanged(in: harness.core.library), [.init(script: "帮助.sh", previous: old)])
        let url = harness.paths.scriptsDirectory.appendingPathComponent("帮助.sh")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), try XCTUnwrap(LibraryScript.named("帮助.sh")).content())
        XCTAssertEqual(LibraryScript.updateUnchanged(in: harness.core.library), [])
        try harness.add("帮助.sh", old + "echo 我加的\n")
        XCTAssertEqual(LibraryScript.updateUnchanged(in: harness.core.library), [])
    }

    // MARK: 重复了归谁

    private func script(_ name: String, _ commands: [String], anything: Bool = false) -> ScriptInfo {
        ScriptInfo(
            fileName: name, summary: "", url: URL(fileURLWithPath: "/\(name)"), commands: commands.map { ScriptCommand($0) }, takesAnything: anything
        )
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
            let words = script.words.map { "\"\($0)\"" }.joined(separator: ", ")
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
