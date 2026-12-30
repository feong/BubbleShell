import AgentCore
import AppKit
import Combine
import ServiceManagement
import UniformTypeIdentifiers

/// 界面和核心之间的连接：保存设置、启动各个部分、把状态搬到界面上。
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    enum MessagesAccess: Equatable {
        case unknown
        case checking
        case granted(accounts: Int)
        case problem(String)
    }

    @Published var configuration: AgentConfiguration {
        didSet { if configuration != oldValue { configurationChanged(from: oldValue) } }
    }
    @Published private(set) var engineStatus = EngineStatus()
    @Published private(set) var serverState = HTTPServer.State.stopped
    @Published private(set) var messagesAccess = MessagesAccess.unknown
    /// 历史有变化就加一，历史页据此刷新。
    @Published private(set) var historyRevision = 0
    @Published private(set) var jobs: [JobInfo] = []
    @Published private(set) var console: [ConsoleLine] = []
    @Published private(set) var scriptRuns: [String: ScriptRun] = [:]
    @Published private(set) var tasks: [ScheduledTask] = []
    @Published private(set) var scripts: [ScriptInfo] = []
    @Published private(set) var apiToken = ""
    @Published private(set) var webhookToken = ""
    @Published private(set) var opensAtLogin = SMAppService.mainApp.status == .enabled
    @Published var alertMessage: String?
    @Published var page: Page? = .overview
    /// 不为 nil 时显示定时任务的编辑窗口。
    @Published var taskEditor: TaskEditorState?

    /// 控制台里的一行。
    struct ConsoleLine: Identifiable, Equatable {
        let id = UUID()
        let isInput: Bool
        let text: String
    }

    /// 从"脚本"页运行的结果。
    struct ScriptRun: Equatable {
        var isRunning: Bool
        var output: String
    }

    let paths: AppPaths
    let history: HistoryStore
    private let secrets: SecretStoring
    private let jobManager: JobManager
    private let scheduler: TaskScheduler
    private let sender: AppleScriptMessageSender
    private let gateway: MessageGateway
    private let engine: AgentEngine
    private let router: APIRouter
    private let server: HTTPServer
    private let library: ScriptLibrary
    private var activityToken: NSObjectProtocol?
    private var saveTask: Task<Void, Never>?
    private var started = false

    private init() {
        let paths = AppPaths.standard()
        var startupProblem: String?
        do { try paths.prepare() } catch { startupProblem = "建不了数据目录：\(error.localizedDescription)" }

        var configuration = AgentConfiguration()
        do {
            configuration = try JSONFile.load(AgentConfiguration.self, from: paths.configurationFile) ?? configuration
        } catch {
            // 设置文件坏了不能当成空白直接覆盖，先留一份。
            let backup = paths.root.appendingPathComponent("config.broken.json")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.moveItem(at: paths.configurationFile, to: backup)
            startupProblem = "设置文件读不出来，已改用默认设置，原文件保存为 config.broken.json。"
        }

        // 换了数据目录（自动测试）时，钥匙串条目也分开，不碰正常使用的那一份。
        let isCustomHome = ProcessInfo.processInfo.environment["BUBBLESHELL_HOME"] != nil
        let bundleID = Bundle.main.bundleIdentifier ?? "io.github.feong.BubbleShell"
        let secrets = KeychainSecretStore(service: isCustomHome ? bundleID + ".test" : bundleID)

        let runner = SystemProcessRunner()
        let history = HistoryStore(file: paths.historyFile)
        let jobManager = JobManager(runner: runner)
        let database = ChatDatabase()
        let sender = AppleScriptMessageSender(runner: runner, outgoingDirectory: paths.outgoingDirectory)
        let gateway = MessageGateway(sender: sender, source: database)
        let scheduler = TaskScheduler(file: paths.scheduleFile)
        let library = ScriptLibrary(directory: paths.scriptsDirectory)
        let router = APIRouter(configuration: configuration, secrets: secrets, gateway: gateway, history: history)

        self.paths = paths
        self.configuration = configuration
        self.secrets = secrets
        self.history = history
        self.jobManager = jobManager
        self.sender = sender
        self.gateway = gateway
        self.scheduler = scheduler
        self.library = library
        self.router = router
        self.server = HTTPServer(router: router)
        self.engine = AgentEngine(configuration: configuration, dependencies: .init(
            source: database, gateway: gateway, runner: runner, jobs: jobManager,
            scripts: library, scheduler: scheduler, system: SystemInspector(), history: history,
            makeLLM: { try LLMClientFactory.make(configuration: $0, apiKey: secrets.secret(for: .llmAPIKey)) },
            cursorFile: paths.cursorFile
        ))
        self.alertMessage = startupProblem
    }

    // MARK: 启动

    func start() {
        guard !started else { return }
        started = true
        updateSleepAssertion()
        refreshScripts()
        if configuration.opensMessagesAtLaunch { openMessagesInBackground() }

        Task {
            await history.setObserver {
                Task { @MainActor in AppModel.shared.historyChanged() }
            }
            if let problem = await history.problem { alertMessage = problem }
            do { try await scheduler.load() } catch {
                await history.record(.error, "读不出定时任务", detail: error.localizedDescription)
            }
            await engine.setStatusObserver { status in
                Task { @MainActor in AppModel.shared.engineStatus = status }
            }
            server.setObserver { state in
                Task { @MainActor in AppModel.shared.serverState = state }
            }
            pruneHistoryRegularly()
            await engine.start()
            restartServer()
            await refreshTasks()
            await history.record(.info, "已启动")
        }
    }

    /// 短时间内连着来的变化合并成一次刷新。
    private func historyChanged() {
        guard historyRefresh == nil else { return }
        historyRefresh = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            historyRefresh = nil
            historyRevision += 1
            await refreshTasks()
        }
    }

    private var historyRefresh: Task<Void, Never>?

    /// 主窗口开着时一直跑，更新正在运行的命令。
    func keepFresh() async {
        while !Task.isCancelled {
            let current = await jobManager.list()
            if current != jobs { jobs = current }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    private func pruneHistoryRegularly() {
        Task {
            while !Task.isCancelled {
                await history.prune(keepingDays: configuration.historyRetentionDays)
                try? await Task.sleep(nanoseconds: 3_600_000_000_000)
            }
        }
    }

    private func openMessagesInBackground() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.MobileSMS") else { return }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = false
        options.hides = true
        NSWorkspace.shared.openApplication(at: url, configuration: options)
    }

    // MARK: 设置

    private func configurationChanged(from old: AgentConfiguration) {
        let new = configuration
        Task {
            await engine.update(new)
            await router.update(new)
        }
        // 输入文字时每个字都会触发，稍等一下再写盘和重启接口。
        saveTask?.cancel()
        let needsRestart = old.api.enabled != new.api.enabled || old.api.port != new.api.port || old.api.allowsLAN != new.api.allowsLAN
        if needsRestart { serverNeedsRestart = true }
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            save()
            if serverNeedsRestart {
                serverNeedsRestart = false
                restartServer()
            }
        }
        if old.preventsSleep != new.preventsSleep { updateSleepAssertion() }
    }

    private var serverNeedsRestart = false

    private func save() {
        do {
            try JSONFile.save(configuration, to: paths.configurationFile)
        } catch {
            alertMessage = "设置没能保存：\(error.localizedDescription)"
        }
    }

    private func restartServer() {
        if configuration.api.enabled {
            loadTokens()
            server.start(port: configuration.api.port, allowsLAN: configuration.api.allowsLAN)
        } else {
            server.stop()
        }
    }

    /// 防止系统因为空闲而睡眠，同时避免后台被系统降速。合上笔记本盖子仍然会睡。
    private func updateSleepAssertion() {
        if let activityToken { ProcessInfo.processInfo.endActivity(activityToken) }
        let options: ProcessInfo.ActivityOptions = configuration.preventsSleep
            ? [.userInitiated, .idleSystemSleepDisabled]
            : .userInitiatedAllowingIdleSystemSleep
        activityToken = ProcessInfo.processInfo.beginActivity(options: options, reason: "等待并执行 iMessage 指令")
    }

    func setOpensAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            alertMessage = "登录时打开没有设置成功：\(error.localizedDescription)"
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: 令牌和密钥

    /// 用到接口时才读令牌。换了新版后第一次读，系统会问是否允许访问钥匙串，不用接口的人不会遇到。
    func loadTokens() {
        guard !tokensRequested else { return }
        tokensRequested = true
        let secrets = self.secrets
        Task {
            // 系统弹窗期间会一直等着，不能在主线程上读。
            let (api, webhook) = await Task.detached {
                (secrets.secret(for: .apiToken), secrets.secret(for: .webhookToken))
            }.value
            apiToken = usableToken(api, .apiToken)
            webhookToken = usableToken(webhook, .webhookToken)
        }
    }

    private var tokensRequested = false

    private func usableToken(_ existing: String?, _ key: SecretKey) -> String {
        if let existing, !existing.isEmpty { return existing }
        // 有但读不出来时不能悄悄换掉，不然其他应用手里的令牌就失效了。
        if secrets.hasSecret(for: key) {
            alertMessage = "读不出钥匙串里的接口令牌。请重新打开 BubbleShell，在系统弹窗里选“始终允许”，或者在“局域网接口”页换一个新的。"
            return ""
        }
        return makeToken(key)
    }

    private func makeToken(_ key: SecretKey) -> String {
        let token = TokenGenerator.make()
        do {
            try secrets.setSecret(token, for: key)
            return token
        } catch {
            alertMessage = error.localizedDescription
            return ""
        }
    }

    func regenerateAPIToken() { apiToken = makeToken(.apiToken) }
    func regenerateWebhookToken() { webhookToken = makeToken(.webhookToken) }

    var hasLLMKey: Bool { secrets.hasSecret(for: .llmAPIKey) }

    func setLLMKey(_ value: String) {
        do {
            try secrets.setSecret(value.trimmingCharacters(in: .whitespacesAndNewlines), for: .llmAPIKey)
            objectWillChange.send()
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func testLLM() async -> String {
        do {
            let client = try LLMClientFactory.make(configuration: configuration.llm, apiKey: secrets.secret(for: .llmAPIKey))
            return try await client.answer(system: configuration.llm.systemPrompt, turns: [ChatTurn(role: .user, text: "请回复“连接正常”。")])
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: 状态

    var statusLine: String {
        if !configuration.remoteControlEnabled { return "遥控已关闭" }
        if engineStatus.databaseError != nil { return "读不到消息，请检查权限" }
        if configuration.contacts.isEmpty { return "还没有添加联系人" }
        return "正在等待指令"
    }

    var isHealthy: Bool {
        if case .failed = serverState { return false }
        return engineStatus.databaseError == nil
    }

    /// 向"信息"问一次账号数。第一次会弹出系统授权窗口。
    func checkMessagesAccess() {
        messagesAccess = .checking
        Task {
            do {
                messagesAccess = .granted(accounts: try await sender.checkAccess())
            } catch {
                messagesAccess = .problem(error.localizedDescription)
            }
        }
    }

    func sendTest(to contact: Contact) async -> String {
        guard let handle = HandleNormalizer.normalize(contact.handle) else { return "地址格式不对" }
        let receipt = await gateway.send(OutgoingMessage(
            recipient: handle, text: "BubbleShell 测试消息。发 /help 看能用的指令。"
        ))
        switch receipt.status {
        case .delivered: return "已送达"
        case .sent: return "已发出"
        case .unconfirmed: return "没能确认：\(receipt.detail ?? "")"
        case .failed: return "没发出去：\(receipt.detail ?? "")"
        }
    }

    func openPrivacySettings(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: 控制台

    /// 在窗口里执行一行指令，写法和手机上一样。
    func submitConsole(_ line: String) {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        appendConsole(text, isInput: true)
        Task {
            let answer = await engine.runFromWindow(text) { progress in
                Task { @MainActor in AppModel.shared.appendConsole(progress, isInput: false) }
            }
            appendConsole(answer, isInput: false)
        }
    }

    private func appendConsole(_ text: String, isInput: Bool) {
        console.append(ConsoleLine(isInput: isInput, text: text))
        if console.count > 300 { console.removeFirst(console.count - 300) }
    }

    func clearConsole() { console = [] }

    func stopJob(_ id: Int) {
        Task { _ = await jobManager.kill(id) }
    }

    // MARK: 脚本

    func refreshScripts() { scripts = library.list() }

    func openScriptsFolder() { NSWorkspace.shared.open(paths.scriptsDirectory) }

    func runScript(_ script: ScriptInfo, arguments: String) {
        guard let list = ShellText.splitArguments(ShellText.undoSmartPunctuation(arguments)) else {
            scriptRuns[script.id] = ScriptRun(isRunning: false, output: "参数里的引号没有配对。")
            return
        }
        scriptRuns[script.id] = ScriptRun(isRunning: true, output: "")
        Task {
            let answer = await engine.runFromWindow(.runScript(name: script.fileName, arguments: list))
            scriptRuns[script.id] = ScriptRun(isRunning: false, output: answer)
        }
    }

    func createScript(named name: String) {
        do {
            let url = try library.create(named: name)
            refreshScripts()
            edit(url)
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func importScripts(_ result: Result<[URL], Error>) {
        do {
            for url in try result.get() { try library.add(copying: url) }
        } catch {
            alertMessage = error.localizedDescription
        }
        refreshScripts()
    }

    func editScript(_ script: ScriptInfo) { edit(script.url) }

    /// 用系统默认的文本编辑器打开。直接打开脚本文件的话，有的类型会被终端拿去执行。
    private func edit(_ url: URL) {
        guard let editor = NSWorkspace.shared.urlForApplication(toOpen: .plainText) else {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }

    func trashScript(_ script: ScriptInfo) {
        do {
            try FileManager.default.trashItem(at: script.url, resultingItemURL: nil)
        } catch {
            alertMessage = "没能移到废纸篓：\(error.localizedDescription)"
        }
        scriptRuns[script.id] = nil
        refreshScripts()
    }

    // MARK: 定时任务

    func refreshTasks() async {
        let current = await scheduler.list()
        if current != tasks { tasks = current }
    }

    /// 保存成功返回 nil，否则返回原因。
    func saveTask(id: Int?, owner: String, action: ActionDraft, schedule: ScheduleDraft) async -> String? {
        do {
            _ = try await engine.saveTask(id: id, owner: owner, action: action.action(), spec: schedule.spec())
            await refreshTasks()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func runTaskNow(_ task: ScheduledTask) {
        Task { await engine.runTaskNow(task) }
    }

    func setTask(_ task: ScheduledTask, paused: Bool) {
        Task {
            do { try await scheduler.setPaused(paused, id: task.id) } catch { alertMessage = error.localizedDescription }
            await refreshTasks()
        }
    }

    func deleteTask(_ task: ScheduledTask) {
        Task {
            do { try await scheduler.remove(task.id) } catch { alertMessage = error.localizedDescription }
            await refreshTasks()
        }
    }

    func contactName(for handle: String) -> String { configuration.contact(for: handle)?.name ?? handle }

    // MARK: 历史

    func pruneHistory() {
        Task { await history.prune(keepingDays: configuration.historyRetentionDays) }
    }
}

/// 定时任务的编辑窗口在改哪一个，nil 表示新建。
struct TaskEditorState: Identifiable {
    let id = UUID()
    let task: ScheduledTask?
}
