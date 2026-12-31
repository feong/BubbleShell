import Foundation

/// 脚本里 bubble 命令的后台：发消息、提问、问大模型、设提醒、开关免打扰，以及让快捷指令运行脚本。
public actor ToolService {
    private static let maximumTextLength = 5000
    private static let sendsPerMinute = 10
    private static let questionsPerMinute = 20
    private static let maximumTurnsKept = 100

    private let library: ScriptLibrary
    private let runs: RunCenter
    private let messages: MessageCenter
    private let messenger: Messenger
    private let reminders: ReminderStore
    private let quiet: QuietMode
    private let history: HistoryStore
    private let makeLLM: @Sendable (LLMSettings) throws -> LLMClient
    private var settings: AppSettings
    private var limiter = RateLimiter()
    /// 面板会一直刷新，大模型按次收费，所以隔久一点才放行一次。
    private var panelLimiter = RateLimiter(window: 300)
    private var chats: [String: [ChatTurn]] = [:]

    public init(
        settings: AppSettings, library: ScriptLibrary, runs: RunCenter, messages: MessageCenter, messenger: Messenger,
        reminders: ReminderStore, quiet: QuietMode, history: HistoryStore, makeLLM: @escaping @Sendable (LLMSettings) throws -> LLMClient
    ) {
        self.settings = settings
        self.library = library
        self.runs = runs
        self.messages = messages
        self.messenger = messenger
        self.reminders = reminders
        self.quiet = quiet
        self.history = history
        self.makeLLM = makeLLM
    }

    public func update(_ settings: AppSettings) { self.settings = settings }

    /// process 是发来请求的进程号，由系统给出，对方改不了。
    public func handle(_ request: ToolRequest, from process: pid_t) async -> ExternalResult {
        var context: RunCenter.Context?
        if let token = request.token {
            context = await runs.context(token: token, process: process)
            guard context != nil else { return .failure("这次运行已经结束，或者不是由 BubbleShell 启动的。") }
        }
        if case .run(let script, let arguments, let input) = request.action {
            return await run(script, arguments, input, from: context)
        }
        guard let context else { return .failure("只有 BubbleShell 运行的脚本才能用这个命令。") }
        do {
            return try await perform(request.action, in: context)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    private func perform(_ action: ToolRequest.Action, in context: RunCenter.Context) async throws -> ExternalResult {
        switch action {
        case .run: return ExternalResult()
        case .send(let text, let name): return try await send(text, to: name, in: context)
        case .ask(let question, let options, let type, let name, let timeout):
            return try await ask(question, options, type, to: name, timeout: timeout, in: context)
        case .ai(let prompt, let system, let isChat): return try await ai(prompt, system: system, isChat: isChat, in: context)
        case .forgetChat:
            chats[chatKey(context)] = nil
            return ExternalResult()
        case .remind(let text, let name): return try await remind(text, to: name, in: context)
        case .listReminders:
            let person = try recipient(nil, in: context)
            let list = await reminders.list(for: person.handle)
            return .line(list.isEmpty ? "没有提醒。" : list.map { "\($0.id)  \(ScheduleParser.format($0.date))  \($0.text)" }.joined(separator: "\n"))
        case .cancelReminder(let id):
            let person = try recipient(nil, in: context)
            guard let removed = try await reminders.remove(id, for: person.handle) else { throw ReasonError("没有编号 \(id) 的提醒。") }
            return .line("已删除提醒：\(removed.text)")
        case .commands:
            let person = try recipient(nil, in: context)
            return .line(await messages.commandList(for: person))
        case .mute(let text): return try await mute(text, in: context)
        case .unmute(let text): return try await unmute(text, in: context)
        case .listQuiet: return .line(await quiet.current.description)
        case .checkQuiet:
            // 你从 iPhone 上发起的，发给你的都是回复，不会被拦。
            guard let owner = settings.owner, context.reason(toSend: owner) != .expected else { return ExternalResult(exitCode: 1) }
            return ExternalResult(exitCode: await quiet.isQuiet(context.script) ? 0 : 1)
        }
    }

    // MARK: 运行脚本

    /// 只能从这台 Mac 上来，局域网接口没有这个功能。
    private func run(_ script: String, _ arguments: [String], _ input: Data?, from context: RunCenter.Context?) async -> ExternalResult {
        let report = await runs.run(.init(
            script: script, arguments: arguments, origin: context == nil ? .external : .script, input: input, asker: context?.asker
        ))
        guard let code = report.exitCode else { return .failure(report.text, exitCode: ExternalResult.couldNotRun) }
        let note = code == ExternalResult.wasStopped && report.outcome != .success ? "运行太久或者被停掉了。\n" : ""
        return ExternalResult(output: report.output, errorOutput: report.errorOutput + note, exitCode: code)
    }

    // MARK: 发消息和提问

    /// 指明了谁就是谁，没指明就是触发这次运行的人，再没有就是你自己。只认白名单。
    private func recipient(_ name: String?, in context: RunCenter.Context) throws -> Contact {
        if let name, !name.isEmpty {
            guard let contact = settings.contact(named: name) else { throw ReasonError("“\(name)”不在白名单里。") }
            return contact
        }
        // 运行到一半被移出白名单的，也不能再发。
        if let person = context.person {
            guard let contact = settings.contact(for: person.handle) else { throw ReasonError("“\(person.name)”已经不在白名单里。") }
            return contact
        }
        guard let owner = settings.owner else { throw ReasonError("还没有设置你自己的 iMessage 地址，请在 BubbleShell 的设置里加上。") }
        return owner
    }

    private func forbidOnPanel(_ context: RunCenter.Context, _ what: String) throws {
        guard context.origin != .panel else { throw ReasonError("面板刷新时不能\(what)。可以看 BUBBLE_RUN 是不是 panel 来区分。") }
    }

    private func send(_ text: String, to name: String?, in context: RunCenter.Context) async throws -> ExternalResult {
        try forbidOnPanel(context, "发消息")
        let person = try recipient(name, in: context)
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { throw ReasonError("没有要发的内容。") }
        guard body.count <= Self.maximumTextLength else { throw ReasonError("太长了，一条最多 \(Self.maximumTextLength) 字。") }
        guard limiter.allow("send:\(context.script)", limit: Self.sendsPerMinute) else {
            throw ReasonError("发得太快，每个脚本一分钟最多 \(Self.sendsPerMinute) 条。")
        }
        let receipt = await messenger.send(body, to: person.handle, because: context.reason(toSend: person))
        if let run = context.run { await history.note(sent: body, receipt, person: person.name, in: run) }
        if let problem = receipt.problem { throw ReasonError("没发出去：\(problem)") }
        // 因为免打扰没发的不算失败，也不打印什么，免得混进脚本的输出里。脚本想知道就用 bubble mute --check。
        if person.id == context.person?.id { await runs.noteSpoken(context.token) }
        return ExternalResult()
    }

    private func ask(
        _ question: String, _ options: [String], _ type: ToolRequest.AnswerType, to name: String?, timeout: Int?, in context: RunCenter.Context
    ) async throws -> ExternalResult {
        try forbidOnPanel(context, "提问")
        guard !question.isEmpty else { throw ReasonError("还没写要问什么。") }
        let kind: ScriptParameter.Kind
        switch type {
        case .text: kind = options.count > 1 ? .choice(options) : .text
        case .number: kind = .number
        case .yesNo: kind = .yesNo
        }
        // 没设自己的地址时也能问，只是只在 Mac 上问。
        let contact = name == nil && context.person == nil ? settings.owner : try recipient(name, in: context)
        let seconds = timeout ?? settings.general.questionTimeoutMinutes * 60
        let answer = await runs.ask(
            .parameter(ScriptParameter(name: question, kind: kind)), in: context, contact: contact,
            timeout: TimeInterval(min(max(seconds, 5), 86400)), usesPhone: name != nil
        )
        switch answer {
        case .value(let value): return .line(value)
        case .declined: return .failure("用户取消了。", exitCode: 1)
        case .timedOut: return .failure("没有等到回答。", exitCode: 2)
        }
    }

    // MARK: 大模型

    /// 同一个脚本和同一个人聊的算一段对话。
    private func chatKey(_ context: RunCenter.Context) -> String { "\(context.script)|\(context.person?.handle ?? "")" }

    private func ai(_ prompt: String, system: String?, isChat: Bool, in context: RunCenter.Context) async throws -> ExternalResult {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ReasonError("还没写要问大模型什么。") }
        guard settings.llm.isEnabled else { throw ReasonError("大模型没有打开，请在 BubbleShell 的设置里打开。") }
        if context.origin == .panel {
            guard panelLimiter.allow(context.script, limit: 1) else { throw ReasonError("面板刷新时，5 分钟内最多问大模型一次。") }
        }
        guard limiter.allow("ai:\(context.script)", limit: Self.questionsPerMinute) else {
            throw ReasonError("问得太快，每个脚本一分钟最多 \(Self.questionsPerMinute) 次。")
        }
        let client = try makeLLM(settings.llm)
        let key = chatKey(context)
        let question = ChatTurn(role: .user, text: text)
        let answer = try await client.answer(
            system: system ?? settings.llm.systemPrompt, turns: (isChat ? recentTurns(key) : []) + [question]
        )
        if isChat { chats[key] = Array(((chats[key] ?? []) + [question, ChatTurn(role: .assistant, text: answer)]).suffix(Self.maximumTurnsKept)) }
        return .line(answer)
    }

    private func recentTurns(_ key: String) -> [ChatTurn] { Array((chats[key] ?? []).suffix(max(0, settings.llm.historyTurns) * 2)) }

    // MARK: 提醒

    private func remind(_ text: String, to name: String?, in context: RunCenter.Context) async throws -> ExternalResult {
        try forbidOnPanel(context, "设提醒")
        let person = try recipient(name, in: context)
        guard let (date, content) = ScheduleParser.reminder(text), !content.isEmpty else {
            throw ReasonError("看不懂时间。可以写“18:30 关火”“明天 9:00 开会”“10分钟后 关火”，或者“2027-01-02 09:00 交报告”。")
        }
        guard date > Date() else { throw ReasonError("这个时间已经过了。") }
        let reminder = try await reminders.add(content, at: date, for: person.handle)
        return .line("好，\(ScheduleParser.format(date))提醒：\(content)（编号 \(reminder.id)）")
    }

    // MARK: 免打扰

    private func mute(_ text: String, in context: RunCenter.Context) async throws -> ExternalResult {
        try forbidOnPanel(context, "开关免打扰")
        guard settings.owner != nil else { throw ReasonError("还没有设置你自己的 iMessage 地址，本来就不会给你发消息。") }
        let (name, until) = QuietMode.parse(text)
        let script = try name.map(find)
        await quiet.mute(script, until: until)
        let period = QuietPeriod(until: until)
        guard let script else {
            return .line("免打扰打开了，\(period.ending)。脚本主动发的消息先不发，你发的指令照常回复。")
        }
        return .line("“\(script)”免打扰了，\(period.ending)。它主动发的消息先不发。")
    }

    private func unmute(_ text: String, in context: RunCenter.Context) async throws -> ExternalResult {
        try forbidOnPanel(context, "开关免打扰")
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = await quiet.current
        var script: String?
        // 脚本已经不在了，名字对得上也能恢复。
        if !name.isEmpty { script = try current.scripts[name] == nil ? find(name) : name }
        guard let summary = await quiet.unmute(script) else {
            guard let script else { return .line("现在没有免打扰。") }
            return .line("“\(script)”没有单独免打扰" + (current.all == nil ? "。" : "，现在是全部免打扰。"))
        }
        // 你从 iPhone 上发来的，汇总就是对它的回复；不然另外发一条给你。
        if let owner = settings.owner, context.reason(toSend: owner) == .expected { return .line(summary.text) }
        if let problem = await messenger.tell(summary)?.problem { throw ReasonError("免打扰结束了，但汇总没发出去：\(problem)") }
        return .line(summary.isStillQuiet ? summary.text : "免打扰结束了。")
    }

    private func find(_ name: String) throws -> String {
        do {
            return try library.find(name).fileName
        } catch ScriptError.notFound {
            throw ReasonError("“\(name)”不是脚本的名字，也不像时间。可以写“2小时”“18:30”“明天 8:00”，或者脚本名，例如“磁盘提醒 2小时”。")
        }
    }
}
