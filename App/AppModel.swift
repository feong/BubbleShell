import AgentCore
import AppKit
import Combine
import ServiceManagement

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
    @Published private(set) var activity: [ActivityEntry] = []
    @Published private(set) var tasks: [ScheduledTask] = []
    @Published private(set) var scripts: [ScriptInfo] = []
    @Published private(set) var apiToken = ""
    @Published private(set) var webhookToken = ""
    @Published private(set) var opensAtLogin = SMAppService.mainApp.status == .enabled
    @Published var alertMessage: String?

    let paths: AppPaths
    private let secrets: SecretStoring
    private let log: ActivityLog
    private let scheduler: Scheduler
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
        let log = ActivityLog(file: paths.logFile)
        let database = ChatDatabase()
        let sender = AppleScriptMessageSender(runner: runner, outgoingDirectory: paths.outgoingDirectory)
        let gateway = MessageGateway(sender: sender, source: database)
        let scheduler = Scheduler(file: paths.scheduleFile)
        let library = ScriptLibrary(directory: paths.scriptsDirectory)
        let router = APIRouter(configuration: configuration, secrets: secrets, gateway: gateway, log: log)

        self.paths = paths
        self.configuration = configuration
        self.secrets = secrets
        self.log = log
        self.sender = sender
        self.gateway = gateway
        self.scheduler = scheduler
        self.library = library
        self.router = router
        self.server = HTTPServer(router: router)
        self.engine = AgentEngine(configuration: configuration, dependencies: .init(
            source: database, gateway: gateway, runner: runner, jobs: JobManager(runner: runner),
            scripts: library, scheduler: scheduler, system: SystemInspector(), log: log,
            makeLLM: { try LLMClientFactory.make(configuration: $0, apiKey: secrets.secret(for: .llmAPIKey)) },
            cursorFile: paths.cursorFile
        ))
        self.alertMessage = startupProblem
    }

    // MARK: 启动

    func start() {
        guard !started else { return }
        started = true
        apiToken = ensureToken(.apiToken)
        webhookToken = ensureToken(.webhookToken)
        updateSleepAssertion()
        refreshScripts()
        if configuration.opensMessagesAtLaunch { openMessagesInBackground() }

        Task {
            await log.setObserver { entry in
                Task { @MainActor in AppModel.shared.append(entry) }
            }
            do { try await scheduler.load() } catch {
                await log.record(.error, "读不出定时任务：\(error.localizedDescription)")
            }
            await engine.setStatusObserver { status in
                Task { @MainActor in AppModel.shared.engineStatus = status }
            }
            server.setObserver { state in
                Task { @MainActor in AppModel.shared.serverState = state }
            }
            await engine.start()
            restartServer()
            await refreshTasks()
            await log.record(.info, "已启动")
        }
    }

    private func append(_ entry: ActivityEntry) {
        activity.insert(entry, at: 0)
        if activity.count > 500 { activity.removeLast(activity.count - 500) }
        if entry.kind == .schedule { Task { await refreshTasks() } }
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

    private func ensureToken(_ key: SecretKey) -> String {
        if let existing = secrets.secret(for: key), !existing.isEmpty { return existing }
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

    var hasLLMKey: Bool { !(secrets.secret(for: .llmAPIKey) ?? "").isEmpty }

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

    // MARK: 脚本和定时任务

    func refreshScripts() { scripts = library.list() }

    func openScriptsFolder() { NSWorkspace.shared.open(paths.scriptsDirectory) }

    func refreshTasks() async { tasks = await scheduler.list() }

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
}
