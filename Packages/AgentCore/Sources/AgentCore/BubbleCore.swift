import Foundation

/// 把各个部分接起来，让它们一起动。界面只和它打交道。
public final class BubbleCore: Sendable {
    public struct Dependencies: Sendable {
        public var paths: AppPaths
        public var runner: ProcessRunning
        public var source: MessageSource
        public var sender: MessageSending
        public var makeLLM: @Sendable (LLMSettings) throws -> LLMClient
        /// 历史存在哪里，nil 表示只放在内存里。
        public var historyFile: URL?
        public var confirmationTimeout: TimeInterval
        public var secrets: SecretStoring

        public init(
            paths: AppPaths, runner: ProcessRunning, source: MessageSource, sender: MessageSending,
            historyFile: URL?, confirmationTimeout: TimeInterval = 12, secrets: SecretStoring = InMemorySecretStore(),
            makeLLM: @escaping @Sendable (LLMSettings) throws -> LLMClient
        ) {
            self.paths = paths
            self.runner = runner
            self.source = source
            self.sender = sender
            self.historyFile = historyFile
            self.confirmationTimeout = confirmationTimeout
            self.secrets = secrets
            self.makeLLM = makeLLM
        }
    }

    public let paths: AppPaths
    public let library: ScriptLibrary
    public let history: HistoryStore
    public let questions: QuestionCenter
    public let messenger: Messenger
    public let runs: RunCenter
    public let panel: PanelCenter
    public let scheduler: Scheduler
    public let reminders: ReminderStore
    public let quiet: QuietMode
    public let messages: MessageCenter
    public let tools: ToolService
    public let desk: ScriptDesk
    public let vault: ScriptVault
    private let source: GatedMessageSource
    private let state: State

    /// 会变的东西都放在这里，由 actor 保护。
    private actor State {
        var settings: AppSettings
        var loops: [Task<Void, Never>] = []
        var server: ToolSocketServer?
        /// 因为设置没填而没有运行、已经告诉过你的脚本。
        private var toldMissing: Set<String> = []
        /// 定时一直失败的，上次是什么时候告诉你的。没跑起来和跑了出错分开算。
        private var toldFailures: [String: [RunRecord.Outcome: Date]] = [:]
        /// 一直失败时，隔这么久再说一次。一天一次的每次都说，一分钟一次的不会刷屏。
        private static let patience: TimeInterval = 12 * 3600

        init(settings: AppSettings) { self.settings = settings }

        func set(_ settings: AppSettings) { self.settings = settings }

        func start(_ makeLoops: @Sendable () -> [Task<Void, Never>]) {
            if loops.isEmpty { loops = makeLoops() }
        }

        func set(_ server: ToolSocketServer?) { self.server = server }

        /// 定时运行的结果只在失败时告诉你，成功的由脚本自己发。没填设置的只在第一次说，填好运行过一次以后重新算。
        func shouldTell(_ script: String, _ outcome: RunRecord.Outcome, isMissingSettings: Bool = false, now: Date) -> Bool {
            if isMissingSettings { return toldMissing.insert(script).inserted }
            if outcome != .stopped { toldMissing.remove(script) }
            guard outcome != .success else {
                toldFailures[script] = nil
                return false
            }
            if let last = toldFailures[script]?[outcome], abs(now.timeIntervalSince(last)) < Self.patience { return false }
            toldFailures[script, default: [:]][outcome] = now
            return true
        }

        func stop() {
            for loop in loops { loop.cancel() }
            loops = []
            server?.stop()
            server = nil
        }
    }

    public init(settings: AppSettings, dependencies: Dependencies) {
        paths = dependencies.paths
        library = ScriptLibrary(directory: paths.scriptsDirectory)
        history = HistoryStore(file: dependencies.historyFile)
        questions = QuestionCenter(file: paths.questionsFile)
        source = GatedMessageSource(dependencies.source, isOpen: settings.messaging.isReceiving)
        quiet = QuietMode(file: paths.quietFile)
        vault = ScriptVault(store: dependencies.secrets)
        messenger = Messenger(
            gateway: MessageGateway(sender: dependencies.sender, source: source, confirmationTimeout: dependencies.confirmationTimeout),
            settings: settings, quiet: quiet, history: history
        )
        let link = PanelLink()
        let runs = RunCenter(
            settings: settings, library: library, runner: dependencies.runner, history: history, questions: questions,
            messenger: messenger, quiet: quiet, vault: vault, environment: ShellEnvironment(runner: dependencies.runner), paths: paths,
            showCard: { await link.panel?.show($1, of: $0) }
        )
        self.runs = runs
        panel = PanelCenter(
            file: paths.panelFile, run: { await runs.runForPanel($0) }, changed: { await runs.recordPanelChange(of: $0, $1) }
        )
        link.panel = panel
        scheduler = Scheduler(file: paths.scheduleFile, bookingsFile: paths.bookingsFile)
        reminders = ReminderStore(file: paths.remindersFile)
        messages = MessageCenter(
            settings: settings, source: source, messenger: messenger, questions: questions, runs: runs,
            library: library, history: history, cursorFile: paths.cursorFile
        )
        desk = ScriptDesk(settings: settings, library: library, runs: runs, history: history)
        tools = ToolService(
            settings: settings, library: library, runs: runs, messages: messages, messenger: messenger, reminders: reminders,
            quiet: quiet, desk: desk, vault: vault, scheduler: scheduler, makeLLM: dependencies.makeLLM
        )
        state = State(settings: settings)
    }

    /// 设置变了，告诉每个部分。
    public func update(_ settings: AppSettings) async {
        source.setOpen(settings.messaging.isReceiving)
        await state.set(settings)
        await messenger.update(settings)
        await runs.update(settings)
        await tools.update(settings)
        await desk.update(settings)
        await messages.update(settings)
        await scheduler.update(settings)
        // 关掉的脚本不在面板上刷新，卡片还留着位置。
        await panel.setItems(settings.panel.filter { settings[script: $0.script].isEnabled }, all: settings.panel.map(\.script))
    }

    public func start(settings: AppSettings) async throws {
        library.removeOldDrafts()
        await history.adopt(settings.contacts)
        await update(settings)
        await state.start {
            [
                Task { await self.messages.pollLoop() },
                Task {
                    while !Task.isCancelled {
                        await self.runDue()
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                    }
                }
            ]
        }
        let tools = self.tools
        let server = ToolSocketServer(path: paths.socketFile.path) { await tools.handle($0, from: $1) }
        try server.start()
        await state.set(server)
    }

    public func stop() async {
        await state.stop()
        await runs.stopAll()
    }

    // MARK: 到点的事

    /// 运行到点的定时和脚本约好的，发到点的提醒，结束到点的免打扰。返回启动的任务，测试时用来等它们结束。
    @discardableResult
    public func runDue(now: Date = Date()) async -> [Task<Void, Never>] {
        let ended = await quiet.collectEnded(now: now).map { summary in [Task { _ = await self.messenger.tell(summary) }] } ?? []
        let due = await scheduler.collectDue(now: now, load: await runs.load).map { due in Task { await self.run(due, now: now) } }
        let reminders = await reminders.collectDue(now: now).map { reminder in Task { await self.deliver(reminder, now: now) } }
        return ended + due + reminders
    }

    /// 在 Mac 上结束免打扰，期间没发的也汇总成一条发给你。script 为 nil 时全部结束。
    public func unmute(_ script: String?) async {
        if let summary = await quiet.unmute(script) { await messenger.tell(summary) }
    }

    /// 现在就跑一次，不影响原来的安排。
    public func runNow(_ schedule: ScriptSchedule, of script: String) async {
        await run(.init(script: script, arguments: schedule.arguments, planned: Date()), now: Date())
    }

    private func run(_ due: Scheduler.Due, now: Date) async {
        let settings = await state.settings
        if due.wasMissed {
            let reason = "原定 \(ScheduleParser.format(due.planned))，当时 Mac 在睡眠或者 BubbleShell 没开，错过了。"
            let run = await history.begin(
                due.script, origin: .schedule, arguments: due.arguments.joined(separator: " "), outcome: .stopped, output: reason
            )
            guard await state.shouldTell(due.script, .stopped, now: now) else { return }
            await tellOwner("“\(due.script)”没有运行。\(reason)", settings, about: due.script, in: run)
            return
        }
        // 脚本在访达里删掉了，约好的也就算了。
        if due.booking != nil, (try? library.find(due.script)) == nil { return }
        var request = RunCenter.Request(script: due.script, arguments: due.arguments, origin: .schedule)
        request.slot = due.slot
        request.booking = due.booking
        let report = await runs.run(request)
        // 在 iPhone 上取消的，你已经知道了。
        guard !report.isKnownOnPhone else { return }
        guard await state.shouldTell(report.script, report.outcome, isMissingSettings: report.isMissingSettings, now: now) else { return }
        await tellOwner("“\(due.script)”\n\(report.messageText)", settings, about: report.script, in: report.run)
    }

    /// 定时出了问题，脚本自己说不了，所以由 app 来说。
    private func tellOwner(_ text: String, _ settings: AppSettings, about script: String, in run: Int64?) async {
        guard let owner = settings.owner else { return }
        await messenger.reply(text, to: owner.handle, because: .unprompted(script: script, isFailure: true), in: run)
    }

    private func deliver(_ reminder: Reminder, now: Date) async {
        // 建了提醒以后被移出白名单的，不再发。
        guard let person = await state.settings.contact(for: reminder.handle) else { return }
        let isLate = now.timeIntervalSince(reminder.date) > 300
        let text = isLate ? "提醒（原定 \(ScheduleParser.format(reminder.date))）：\(reminder.text)" : "提醒：\(reminder.text)"
        // 提醒是自己定的，免打扰时也发。
        _ = await messenger.send(text, to: person.handle, because: .expected)
    }
}

/// 运行和面板要互相找到对方，先建好的那个通过它找后建的。
private final class PanelLink: @unchecked Sendable { weak var panel: PanelCenter? }
