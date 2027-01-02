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
        /// 用户没允许，或者在系统设置里关掉了。
        case denied
        case problem(String)
    }

    @Published var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            followSettings()
            settingsChanged(from: oldValue)
        }
    }

    // 主窗口
    /// 脚本列表里连关掉的一起显示。
    @Published var showsAllScripts = false
    @Published var page: Page? = .panel
    @Published var selectedScript: String?
    /// 对话页上选中的人。
    @Published var selectedChat: String?
    @Published var scriptSheet: ScriptSheet?
    @Published var scriptToDelete: ScriptInfo?
    @Published var alertMessage: String?
    /// 授权引导的窗口。
    @Published var isGuideShown = false
    // 设置窗口
    @Published var settingsTab = SettingsTab.general

    @Published private(set) var scripts: [ScriptInfo] = []
    /// 哪条 iMessage 命令归哪个脚本。
    @Published private(set) var commandTable = CommandTable(scripts: [], settings: AppSettings())
    /// 编辑器里改过还没保存的。
    @Published var unsavedScripts: Set<String> = []
    /// 最前面的窗口是哪个脚本的编辑器。菜单里的保存、试运行、查找看它。
    @Published var frontEditor: String?
    @Published private(set) var results: [String: RunCenter.Report] = [:]
    @Published private(set) var latestRuns: [String: RunRecord] = [:]
    @Published private(set) var active: [RunCenter.Active] = []
    @Published private(set) var panelCards: [PanelCard] = []
    @Published private(set) var questions: [Question] = []
    @Published private(set) var reminders: [Reminder] = []
    @Published private(set) var quiet = QuietState()
    @Published private(set) var upcoming = Upcoming()
    /// 历史有变化就加一，显示历史的地方据此刷新。
    @Published private(set) var historyRevision = 0

    @Published var receiving = ReceivingStatus()
    @Published var messagesAccess = MessagesAccess.unknown
    @Published private(set) var serverState = HTTPServer.State.stopped
    /// 用接口的客户端，每个有自己的令牌。用到接口时才读，还没读出来是 nil。
    @Published private(set) var apiClients: [APIClient]?
    /// 调用的例子是给哪个客户端的，没选过就是第一个。
    @Published var exampleClientID: String?
    @Published private(set) var webhookToken = ""
    @Published private(set) var opensAtLogin = SMAppService.mainApp.status == .enabled

    /// 面板页开着。窗口被挡住或关掉时不算看得见，由 isWindowVisible 管。
    var isPanelShown = false { didSet { updatePanelActivity() } }
    private var isWindowVisible = false { didSet { updatePanelActivity() } }

    let paths: AppPaths
    let core: BubbleCore
    let sender: AppleScriptMessageSender
    var history: HistoryStore { core.history }
    private let secrets: SecretStoring
    private let clients: APIClients
    private let router: APIRouter
    private let server: HTTPServer
    private var activityToken: NSObjectProtocol?
    private var saveTask: Task<Void, Never>?
    private var updateTask: Task<Void, Never>?
    private var historyRefresh: Task<Void, Never>?
    private var serverNeedsRestart = false
    /// 设置项改了，面板上要重新画的。
    private var staleCards: Set<String> = []
    private var tokensRequested = false
    private var hasStarted = false

    /// 授权的记录，变了就写盘。
    var accessRecord: AccessRecord {
        didSet { if accessRecord != oldValue { try? JSONFile.save(accessRecord, to: paths.accessFile) } }
    }
    /// 这次启动时的记录，用来说明授权为什么没有了。
    let initialAccess: AccessRecord
    let permissionStyle: PermissionStyle
    var hasDecidedGuide = false
    var isLookingUpAccess = false

    private init() {
        let paths = AppPaths.standard()
        var startupProblem: String?
        do { try paths.prepare() } catch { startupProblem = "建不了数据目录：\(error.localizedDescription)" }

        var settings = AppSettings()
        do {
            settings = try JSONFile.load(AppSettings.self, from: paths.settingsFile) ?? settings
        } catch {
            // 设置文件坏了不能当成空白直接覆盖，先留一份。
            let backup = paths.root.appendingPathComponent("settings.broken.json")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.moveItem(at: paths.settingsFile, to: backup)
            startupProblem = "设置文件读不出来，已改用默认设置，原文件保存为 settings.broken.json。"
        }

        // 换了数据目录（自动测试）时，钥匙串条目也分开，不碰正常使用的那一份。
        let isCustomHome = ProcessInfo.processInfo.environment["BUBBLESHELL_HOME"] != nil
        let secrets = KeychainSecretStore(service: AppIdentity.bundleID + (isCustomHome ? ".test" : ".secrets"))
        let overrides = TestOverrides()
        let runner = SystemProcessRunner()
        let sender = AppleScriptMessageSender(runner: runner, outgoingDirectory: paths.outgoingDirectory)
        let core = BubbleCore(settings: settings, dependencies: .init(
            paths: paths, runner: runner,
            source: ChatDatabase(path: overrides.messagesDatabase ?? AppPaths.messagesDatabase.path),
            sender: sender, historyFile: paths.historyFile, secrets: secrets,
            makeLLM: { try LLMClientFactory.make(settings: $0, apiKey: secrets.secret(for: .llmAPIKey)) }
        ))
        let router = APIRouter(settings: settings, secrets: secrets, core: core)

        let system = ProcessInfo.processInfo.operatingSystemVersion
        let access = (try? JSONFile.load(AccessRecord.self, from: paths.accessFile)) ?? AccessRecord()
        accessRecord = access
        initialAccess = access
        permissionStyle = PermissionStyle(
            major: overrides.systemVersion?.major ?? system.majorVersion,
            minor: overrides.systemVersion?.minor ?? system.minorVersion
        )
        self.paths = paths
        self.settings = settings
        self.secrets = secrets
        clients = APIClients(store: secrets)
        self.sender = sender
        self.core = core
        self.router = router
        server = HTTPServer(router: router)
        alertMessage = startupProblem
    }

    // MARK: 启动

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        updateSleepAssertion()
        refreshScripts()
        upgradeScripts()
        readSecretsEarly()
        watchMainWindow()
        if settings.messaging.isReceiving, settings.messaging.opensMessagesAtLaunch { openMessagesInBackground() }
        Task {
            await observe()
            if let problem = await history.problem { alertMessage = problem }
            do {
                if let executable = Bundle.main.executableURL { try paths.installTool(executable: executable) }
                try await core.start(settings: settings)
            } catch {
                alertMessage = "脚本里的 bubble 命令暂时用不了：\(error.localizedDescription)"
            }
            restartServer()
            historyChanged()
            if settings.messaging.isReceiving { lookUpMessagesAccess() }
        }
        Task {
            while !Task.isCancelled {
                await history.prune(keepingDays: settings.general.historyDays)
                try? await Task.sleep(nanoseconds: 3_600_000_000_000)
            }
        }
    }

    /// 核心里的变化都送到主线程上来。
    private func observe() async {
        await history.setObserver { Task { @MainActor in AppModel.shared.historyChanged() } }
        await core.messages.setObserver { status in Task { @MainActor in AppModel.shared.receivingChanged(status) } }
        await core.runs.setObserver { active in Task { @MainActor in AppModel.shared.active = active } }
        await core.panel.setObserver { cards in Task { @MainActor in AppModel.shared.panelCards = cards } }
        await core.panel.setNewcomer { script in Task { @MainActor in AppModel.shared.settings.addToPanel(script) } }
        await core.scheduler.setObserver { upcoming in Task { @MainActor in AppModel.shared.upcoming = upcoming } }
        await core.reminders.setObserver { reminders in Task { @MainActor in AppModel.shared.reminders = reminders } }
        await core.desk.setObserver { script in Task { @MainActor in AppModel.shared.scriptChanged(script) } }
        await core.quiet.setObserver { quiet in Task { @MainActor in AppModel.shared.quiet = quiet } }
        await core.questions.setObserver { questions in
            Task { @MainActor in
                AppModel.shared.questions = questions
                QuestionWindow.shared.update(questions)
            }
        }
        server.setObserver { state in Task { @MainActor in AppModel.shared.serverState = state } }
    }

    /// 短时间内连着来的变化合并成一次刷新。
    private func historyChanged() {
        guard historyRefresh == nil else { return }
        historyRefresh = Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            historyRefresh = nil
            latestRuns = await history.latestRuns()
            historyRevision += 1
        }
    }

    // MARK: 设置

    private func settingsChanged(from old: AppSettings) {
        let new = settings
        // 一次接一次地交给核心，连着改两下时，后改的不会被先改的盖掉。
        updateTask = Task { [previous = updateTask] in
            await previous?.value
            await core.update(new)
            await router.update(new)
        }
        if (old.api.isEnabled, old.api.port, old.api.allowsLAN) != (new.api.isEnabled, new.api.port, new.api.allowsLAN) {
            serverNeedsRestart = true
        }
        for item in new.panel {
            let (before, after) = (old[script: item.script], new[script: item.script])
            if old.variables != new.variables || before.values != after.values || before.secrets != after.secrets { staleCards.insert(item.script) }
        }
        // 输入文字时每个字都会触发，稍等一下再写盘、重启接口和重画卡片。
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            save()
            if serverNeedsRestart {
                serverNeedsRestart = false
                restartServer()
            }
            for script in staleCards { refreshCard(script) }
            staleCards = []
        }
        if old.general.preventsSleep != new.general.preventsSleep { updateSleepAssertion() }
        if !old.messaging.isReceiving, new.messaging.isReceiving { receivingTurnedOn() }
        if old.messaging.isReceiving, !new.messaging.isReceiving { receiving = ReceivingStatus() }
    }

    /// 等刚改的设置都交给核心。改完马上就运行的，要用新的设置。
    func settle() async { await updateTask?.value }

    func save() {
        do {
            try JSONFile.save(settings, to: paths.settingsFile)
        } catch {
            alertMessage = "设置没能保存：\(error.localizedDescription)"
        }
    }

    /// 防止系统因为空闲而睡眠，同时避免后台被系统降速。合上笔记本盖子仍然会睡。
    private func updateSleepAssertion() {
        if let activityToken { ProcessInfo.processInfo.endActivity(activityToken) }
        let options: ProcessInfo.ActivityOptions = settings.general.preventsSleep
            ? [.userInitiated, .idleSystemSleepDisabled]
            : .userInitiatedAllowingIdleSystemSleep
        activityToken = ProcessInfo.processInfo.beginActivity(options: options, reason: "按时运行脚本")
    }

    func setOpensAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            alertMessage = "登录时打开没有设置成功：\(error.localizedDescription)"
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: 接口、令牌和密钥

    private func restartServer() {
        if settings.api.isEnabled {
            loadTokens()
            server.start(port: settings.api.port, allowsLAN: settings.api.allowsLAN)
        } else {
            server.stop()
        }
    }

    /// 用到接口时才读令牌。换了新版后第一次读，系统会问是否允许访问钥匙串，不用接口的人不会遇到。
    func loadTokens() {
        guard !tokensRequested else { return }
        tokensRequested = true
        let (secrets, clients) = (self.secrets, self.clients)
        Task {
            // 系统弹窗期间会一直等着，不能在主线程上读。
            let (api, webhook) = await Task.detached {
                (Result { try clients.prepare() }, secrets.secret(for: .webhookToken))
            }.value
            do { apiClients = try api.get() } catch { alertMessage = error.localizedDescription }
            webhookToken = usableToken(webhook, .webhookToken)
        }
    }

    /// 调用的例子里用谁的令牌。
    var exampleClient: APIClient? { apiClients?.first { $0.id == exampleClientID } ?? apiClients?.first }

    /// 新加一个客户端，或者给原来的改名字。返回没存成的原因。
    func saveClient(_ client: APIClient?, named name: String) async -> String? {
        do {
            guard let client else {
                try await changeClients { try $0.add(name) }
                // 例子马上换成给它的。
                exampleClientID = apiClients?.last?.id
                return nil
            }
            try await changeClients { try $0.rename(client.id, to: name) }
            return nil
        } catch { return error.localizedDescription }
    }

    func renewClient(_ client: APIClient) async {
        do { try await changeClients { try $0.renew(client.id) } } catch { alertMessage = error.localizedDescription }
    }

    func removeClient(_ client: APIClient) async {
        do { try await changeClients { try $0.remove(client.id) } } catch { alertMessage = error.localizedDescription }
    }

    /// 以前没读出来的话会再读一次，系统可能弹窗，所以也不在主线程上做。
    private func changeClients(_ change: @escaping @Sendable (APIClients) throws -> [APIClient]) async throws {
        let clients = self.clients
        apiClients = try await Task.detached { try change(clients) }.value
    }

    private func usableToken(_ existing: String?, _ key: SecretKey) -> String {
        if let existing, !existing.isEmpty { return existing }
        // 有但读不出来时不能悄悄换掉，不然其他应用手里的令牌就失效了。
        if secrets.hasSecret(for: key) {
            alertMessage = "读不出钥匙串里的接口令牌。请重新打开 BubbleShell，在系统弹窗里选“始终允许”，或者在设置的“接口”里换一个新的。"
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

    /// 别的设备用的地址。
    var apiBase: String {
        let lan = NetworkInterfaces.current().first { !$0.isLoopback && $0.addressBytes.count == 4 && $0.name.hasPrefix("en") }
        return "http://\(settings.api.allowsLAN ? lan?.address ?? "127.0.0.1" : "127.0.0.1"):\(settings.api.port)"
    }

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
            let client = try LLMClientFactory.make(settings: settings.llm, apiKey: secrets.secret(for: .llmAPIKey))
            return try await client.answer(system: settings.llm.systemPrompt, turns: [ChatTurn(role: .user, text: "请回复“连接正常”。")])
        } catch {
            return error.localizedDescription
        }
    }

    func sendTest(to contact: Contact) async -> String {
        let receipt = await core.messenger.send("BubbleShell 测试消息。", to: contact.handle, because: .expected)
        switch receipt.status {
        case .delivered: return "已送达"
        case .sent: return "已发出"
        case .unconfirmed: return "已交给“信息”，没法确认有没有送达"
        case .failed: return "没发出去：\(receipt.detail ?? "")"
        case .muted: return "正在免打扰，没有发"
        }
    }

    // MARK: 免打扰

    /// script 为 nil 时是全部，until 为 nil 时一直到手动恢复。
    func mute(_ script: String?, until: Date?) { Task { await core.quiet.mute(script, until: until) } }

    func unmute(_ script: String?) { Task { await core.unmute(script) } }

    func removeReminder(_ reminder: Reminder) {
        Task { _ = try? await core.reminders.remove(reminder.id) }
    }

    // MARK: 脚本列表和运行

    func refreshScripts() {
        let current = core.library.list()
        guard current != scripts else { return }
        scripts = current
        followSettings()
    }

    /// 间隔跟着设置项的定时，还有命令归谁，设置或脚本变了就跟着改。
    private func followSettings() {
        var new = settings
        new.followSettings(of: scripts)
        new.arrangeCommands(of: scripts)
        if new != settings { settings = new }
        let table = CommandTable(scripts: scripts, settings: settings)
        if table != commandTable { commandTable = table }
    }

    /// 更新后第一次打开。改之前的内容留在历史里。
    private func upgradeScripts() {
        var new = settings
        // 0.4.0 以前命令填在设置里，现在写进脚本。
        let move = new.moveCommands(into: core.library)
        let edits = move.edits + LibraryScript.updateUnchanged(in: core.library)
        guard new != settings || !edits.isEmpty || !move.failures.isEmpty else { return }
        settings = new
        save()
        refreshScripts()
        Task { for edit in edits { await history.noteEdit(of: edit.script, by: ScriptEdit.update, previous: edit.previous) } }
        if !move.failures.isEmpty {
            alertMessage = "这几个脚本的 iMessage 命令没能写进文件，暂时用不了：\(move.failures.joined(separator: "、"))。请点“编辑”，在开头加一行“# @command 名字”。"
        }
    }

    /// AI 新建或改了脚本。
    private func scriptChanged(_ script: String) {
        refreshScripts()
        if settings.isShownOnPanel(script) { refreshCard(script) }
    }

    func isRunning(_ script: String) -> Bool { active.contains { $0.script == script } }

    /// 设置还没填全的，先弹出来填，填好再接着做。
    private func fillFirst(_ script: String, then next: @escaping @MainActor () -> Void) -> Bool {
        refreshScripts()
        let missing = scripts.first { $0.fileName == script }.map(settings.missingSettings) ?? []
        if !missing.isEmpty { scriptSheet = .fill(MissingSettings(script: script, settings: missing, next: next)) }
        return !missing.isEmpty
    }

    func run(_ script: String, arguments: [String]) {
        guard !fillFirst(script, then: { AppModel.shared.run(script, arguments: arguments) }) else { return }
        results[script] = nil
        Task {
            await settle()
            let report = await core.runs.run(.init(script: script, arguments: arguments, origin: .manual))
            results[script] = report
        }
    }

    func stop(_ script: String) {
        let runs = active.filter { $0.script == script }.map(\.id)
        Task { for run in runs { await core.runs.stop(run) } }
    }

    func runNow(_ schedule: ScriptSchedule, of script: String) {
        guard !fillFirst(script, then: { AppModel.shared.runNow(schedule, of: script) }) else { return }
        Task {
            await settle()
            await core.runNow(schedule, of: script)
        }
    }

    /// 脚本推迟了的，回到原来的时间。
    func cancelPostponement(of schedule: ScriptSchedule) { Task { await core.scheduler.cancelPostponement(of: schedule.id) } }

    /// 脚本自己约好的那次，不运行了。
    func cancelBooking(of script: String) { Task { await core.scheduler.cancelBooking(of: script) } }

    func dropResult(of script: String) { results[script] = nil }

    // MARK: 面板

    /// 看得见时才刷新：面板页开着，而且窗口没有被关掉、收起或完全挡住。
    private func updatePanelActivity() {
        let isActive = isPanelShown && isWindowVisible
        Task { await core.panel.setActive(isActive) }
    }

    private func watchMainWindow() {
        let names: [Notification.Name] = [
            NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeMainNotification, NSWindow.willCloseNotification,
            NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification
        ]
        for name in names {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in AppModel.shared.checkMainWindow() }
            }
        }
        checkMainWindow()
    }

    private func checkMainWindow() {
        let isVisible = MainWindow.current.map { $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) } ?? false
        if isVisible != isWindowVisible { isWindowVisible = isVisible }
        if isVisible { refreshScripts() }
    }

    func refreshPanel() { Task { await core.panel.refreshAll() } }

    func refreshCard(_ script: String) {
        Task {
            await settle()
            await core.panel.refresh(script)
        }
    }

    // MARK: 状态

    enum Health { case good, bad, off }

    /// 左下角那一行：能不能收 iMessage。
    var messagingHealth: (state: Health, text: String) {
        guard settings.messaging.isReceiving else { return (.off, "没有打开收 iMessage") }
        if receiving.error != nil { return (.bad, "收不到 iMessage") }
        if receiving.lastPoll == nil { return (.off, "正在检查 iMessage") }
        if messagesAccess == .denied { return (.bad, "发不了 iMessage") }
        if settings.contacts.isEmpty { return (.bad, "还没有添加联系人") }
        return (.good, "正常接收 iMessage")
    }

    var isHealthy: Bool {
        if case .failed = serverState { return false }
        return messagingHealth.state != .bad
    }
}
