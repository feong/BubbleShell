import CryptoKit
import Foundation

/// 替 AI 工具读写和试运行脚本。只认脚本文件夹里的文件名；联系人、消息、密钥和自动运行的设置，它都不给也不改。
public actor ScriptDesk {
    private static let trialsPerMinute = 30
    private static let maximumOutput = 60_000
    private static let maximumRunOutput = 4_000

    private let library: ScriptLibrary
    private let runs: RunCenter
    private let history: HistoryStore
    private var settings: AppSettings
    private var limiter = RateLimiter()
    private var observer: (@Sendable (String) -> Void)?

    init(settings: AppSettings, library: ScriptLibrary, runs: RunCenter, history: HistoryStore) {
        self.settings = settings
        self.library = library
        self.runs = runs
        self.history = history
    }

    func update(_ settings: AppSettings) { self.settings = settings }

    /// 新建或改了哪个脚本，界面据此刷新。
    public func setObserver(_ observer: (@Sendable (String) -> Void)?) { self.observer = observer }

    /// client 是对方自己报的名字。
    func handle(_ request: AgentRequest, from client: String?) async -> ExternalResult {
        guard settings.agent.isEnabled else {
            return .failure("BubbleShell 里没有允许 AI 读写脚本。请用户打开 BubbleShell 的设置 > MCP，打开“让 AI 工具读写和试运行脚本”。")
        }
        do {
            switch request {
            case .list: return .line(list())
            case .read(let name): return ExternalResult(output: try read(name))
            case .create(let name, let content): return .line(try await create(name, content, by: client ?? "AI"))
            case .update(let name, let content, let version): return .line(try await change(name, content, version, by: client ?? "AI"))
            case .tryOut(let trial): return .line(try await tryOut(trial))
            case .runs(let name, let limit): return .line(try await recentRuns(of: name, limit: limit))
            }
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: 读

    private func list() -> String {
        let scripts = library.list()
        guard !scripts.isEmpty else { return "还没有脚本。" }
        return "共 \(scripts.count) 个脚本：\n" + scripts.map { script in
            var parts = [script.summary.isEmpty ? "没有说明" : script.summary]
            if !script.parameters.isEmpty { parts.append("参数：" + script.parameters.map(Self.describe).joined(separator: "、")) }
            if !script.settings.isEmpty { parts.append("设置项：" + settings.resolve(script).map(Self.describe).joined(separator: "、")) }
            if let commands = commands(of: script) { parts.append(commands) }
            if let uses = uses(of: script) { parts.append(uses) }
            return "- \(script.fileName)：" + parts.joined(separator: "；")
        }.joined(separator: "\n")
    }

    private static func describe(_ parameter: ScriptParameter) -> String {
        let kind: String
        switch parameter.kind {
        case .text: kind = "文字"
        case .number: kind = "数字"
        case .choice(let options): kind = "选一个：" + options.joined(separator: "/")
        case .yesNo: kind = "是或否"
        }
        let fallback = parameter.defaultValue.map { "，默认 \($0)" } ?? (parameter.isOptional ? "，可以不填" : "")
        return "\(parameter.name)（\(kind)\(fallback)）"
    }

    /// 只说填没填，不说填的是什么。
    private static func describe(_ item: ResolvedSetting) -> String {
        let kind: String
        switch item.setting.kind {
        case .text: kind = "文字"
        case .number: kind = "数字"
        case .choice(let options): kind = "选一个：" + options.joined(separator: "/")
        case .yesNo: kind = "开关"
        case .duration: kind = "时长"
        case .folder: kind = "文件夹"
        case .secret: kind = "密钥"
        }
        let state: String
        switch item.source {
        case .own: state = "用户填了"
        case .shared: state = "用的是共用变量"
        case .standard: state = item.value.map { $0.isEmpty ? "没填，可以不填" : "用的是默认值 \($0)" } ?? "没填"
        case .missing: state = "还没填"
        }
        return "\(item.setting.name)（\(kind)，\(state)）"
    }

    private static func describe(_ command: ScriptCommand) -> String {
        let name = [command.subcommand ?? "", command.arguments].filter { !$0.isEmpty }.joined(separator: " ")
        return name + (command.aliases.isEmpty ? "" : "，也叫 \(command.aliases.joined(separator: "/"))") + (command.summary.isEmpty ? "" : "，\(command.summary)")
    }

    /// 声明了收到什么消息时运行，有没有被别的脚本先用。
    private func commands(of script: ScriptInfo) -> String? {
        guard !script.commands.isEmpty || script.takesAnything else { return nil }
        let table = CommandTable(scripts: library.list(), settings: settings)
        var words = script.words.map { word in
            if let occupant = table.occupant(of: word, besides: script.fileName) { return "\(word)（“\(occupant)”先用了，收到时不会运行这个脚本，换一个名字）" }
            let more = script.commands(under: word).filter { $0.subcommand != nil }.map(Self.describe)
            return more.isEmpty ? word : "\(word)（子命令：\(more.joined(separator: "，"))）"
        }
        if script.takesAnything {
            words.append("其他所有消息" + (table.fallbackOccupant(besides: script.fileName).map { "（已经归“\($0)”，不会交给这个脚本）" } ?? ""))
        }
        return "命令：" + words.joined(separator: "、") + (settings[script: script.fileName].message == nil ? "，但收 iMessage 的开关没打开，只有用户能开" : "")
    }

    /// 现在会怎么自动运行。只说有没有，不说是谁。
    private func uses(of script: ScriptInfo) -> String? {
        let options = settings[script: script.fileName]
        let schedules = options.schedules.filter { !$0.isPaused }.map(\.spec.summary)
        var uses = schedules.isEmpty ? [] : ["定时（\(schedules.joined(separator: "、"))）"]
        if options.message != nil, !script.commands.isEmpty || script.takesAnything { uses.append("收到消息时") }
        if options.allowsAPI { uses.append("局域网里的设备通过接口触发时") }
        if settings.isShownOnPanel(script.fileName) { uses.append("在面板上刷新时") }
        guard !uses.isEmpty else { return nil }
        return "会自动运行：" + uses.joined(separator: "、") + (options.isEnabled ? "" : "，但现在关掉了")
    }

    private func read(_ name: String) throws -> String {
        let script = try library.find(name)
        let document = try ScriptDocument(opening: script.url)
        var lines = ["文件名：\(script.fileName)", "版本：\(document.version)", uses(of: script) ?? "没有设自动运行"]
        if let commands = commands(of: script) { lines.append(commands) }
        if !script.settings.isEmpty { lines.append("设置项：" + settings.resolve(script).map(Self.describe).joined(separator: "、")) }
        lines += script.problems.map { "写错的地方：\($0)" }
        return (lines + ["下面是完整内容：", document.savedText]).joined(separator: "\n")
    }

    // MARK: 写

    private func create(_ name: String, _ content: String, by client: String) async throws -> String {
        let url = try library.create(named: name, content: content)
        return "已新建 \(url.lastPathComponent)。" + (try await finish(url.lastPathComponent, previous: nil, by: client))
    }

    private func change(_ name: String, _ content: String, _ version: String, by client: String) async throws -> String {
        let script = try library.find(name)
        var document = try ScriptDocument(opening: script.url)
        guard document.version == version else { throw ReasonError("“\(script.fileName)”在你读过以后改过了，没有覆盖。请重新用 read_script 读一遍再改。") }
        guard content != document.savedText else { return "内容和原来一样，没有改。" }
        let previous = document.savedText
        try document.save(content)
        return "已修改 \(script.fileName)。" + (try await finish(script.fileName, previous: previous, by: client))
    }

    /// 留下记录，再告诉对方新的版本号和要注意的地方。
    private func finish(_ name: String, previous: String?, by client: String) async throws -> String {
        await history.noteEdit(of: name, by: client, previous: previous)
        observer?(name)
        let script = try library.find(name)
        var lines = ["\n版本：\(try ScriptDocument(opening: script.url).version)"]
        lines += script.problems.map { "写错的地方：\($0)" }
        if script.summary.isEmpty { lines.append("开头没有说明，列表里会是空的。") }
        let missing = settings.missingSettings(of: script)
        if !missing.isEmpty {
            let names = missing.map { $0.question == $0.name ? $0.name : "\($0.question)（\($0.name)）" }.joined(separator: "、")
            lines.append("还有 \(missing.count) 项设置没填：\(names)。请用户在 BubbleShell 里这个脚本的页面上填，填好以前不会自动运行。")
        }
        if let commands = commands(of: script) { lines.append(commands + "。") }
        if let uses = uses(of: script) { lines.append("\(uses)。\(missing.isEmpty ? "改动已经生效。" : "")") }
        return lines.joined(separator: "\n")
    }

    // MARK: 运行

    private func tryOut(_ trial: AgentTrial) async throws -> String {
        guard limiter.allow("try", limit: Self.trialsPerMinute) else { throw ReasonError("试得太快，一分钟最多 \(Self.trialsPerMinute) 次。") }
        let existing = try? library.find(trial.script)
        if trial.content == nil, existing == nil { throw ScriptError.notFound(trial.script) }
        // 按原来文件的编码试，和保存以后一样。
        let draft = try trial.content.map { text in try existing.map { try ScriptDocument(opening: $0.url).encode(text) } ?? Data(text.utf8) }
        let rehearsal = Rehearsal(answers: trial.answers)
        let report = await runs.run(.init(
            script: trial.script, arguments: trial.arguments, origin: .agent, input: trial.input.map { Data($0.utf8) }, draft: draft,
            timeoutSeconds: trial.timeoutSeconds, rehearsal: rehearsal, trialSettings: trial.settings ?? [:],
            wantsSecrets: trial.usesSecrets ?? false
        ))
        guard let code = report.exitCode else { throw ReasonError("没有运行：\(report.text)") }
        var parts: [String] = []
        if code == ExternalResult.wasStopped, report.outcome != .success {
            parts.append("没有跑完：\(Self.shorten(report.text, to: Self.maximumOutput))")
        } else {
            parts.append("退出码：\(code)")
            parts.append(report.output.isEmpty ? "没有输出。" : "输出：\n\(Self.shorten(report.output, to: Self.maximumOutput))")
            if !report.errorOutput.isEmpty { parts.append("错误输出：\n\(Self.shorten(report.errorOutput, to: Self.maximumOutput))") }
        }
        let notes = rehearsal.noted
        if !notes.isEmpty { parts.append("试运行时没有真的做：\n" + notes.map { "- \($0)" }.joined(separator: "\n")) }
        if report.output.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") { parts.append(AgentTools.review(card: report.output)) }
        return parts.joined(separator: "\n\n")
    }

    private func recentRuns(of name: String, limit: Int) async throws -> String {
        let script = try library.find(name).fileName
        let runs = await history.runs(of: script, limit: limit)
        guard !runs.isEmpty else { return "“\(script)”还没有运行过。" }
        var parts: [String] = []
        for run in runs {
            let duration = run.duration.map { String(format: "，%.1f 秒", $0) } ?? ""
            var text = "\(ScheduleParser.format(run.date))，\(run.origin.title)，\(run.outcome.title)\(duration)"
            if await isPrivate(run) {
                text += "\n和别人的消息有关，参数和输出不给。要看的话，请用户在历史里拷给你。"
            } else {
                if !run.arguments.isEmpty { text += "\n参数：\(run.arguments)" }
                if let output = run.output, !output.isEmpty { text += "\n\(Self.shorten(output, to: Self.maximumRunOutput))" }
            }
            parts.append(text)
        }
        return parts.joined(separator: "\n\n")
    }

    /// 有人发消息触发的，或者中间有人回答过问题的，参数和输出里都可能有消息的内容。
    private func isPrivate(_ run: RunRecord) async -> Bool {
        // 从接口来的，person 只是哪个客户端。
        if run.origin == .message || run.person != nil && run.origin != .api { return true }
        return await history.messages(in: run.id).contains { [.received, .question, .answer, .unanswered].contains($0.direction) }
    }

    private static func shorten(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        return "\(text.prefix(limit))\n…（一共 \(text.count) 个字，后面的没有列出）"
    }
}

extension ScriptDocument {
    /// 文件内容的指纹，变了一个字也不一样。
    var version: String { SHA256.hash(data: savedData).prefix(8).map { String(format: "%02x", $0) }.joined() }
}
