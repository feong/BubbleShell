import Foundation

public struct EngineStatus: Equatable, Sendable {
    /// nil 表示能正常读到消息。
    public var databaseError: String?
    public var lastPoll: Date?

    public init(databaseError: String? = nil, lastPoll: Date? = nil) {
        self.databaseError = databaseError
        self.lastPoll = lastPoll
    }
}

/// 核心：读新消息，核对身份和权限，执行，然后回复。
public actor AgentEngine {
    /// 回复发到哪里。
    private enum Target: Sendable {
        case message(handle: String, chatGUID: String?)
        /// 在 app 的窗口里操作，回复直接显示在窗口里。
        case window(@Sendable (String) -> Void)

        var isWindow: Bool {
            if case .window = self { return true }
            return false
        }

        var chatGUID: String? {
            if case .message(_, let guid) = self { return guid }
            return nil
        }
    }

    /// 坐在这台 Mac 前面的人，什么都能做，不受白名单和遥控开关限制。
    private static let localUser = Contact(name: "这台 Mac", handle: "local", permissions: Set(Permission.allCases))

    private struct Cursor: Codable { var rowID: Int64 }

    public struct Dependencies: Sendable {
        public var source: MessageSource
        public var gateway: MessageGateway
        public var runner: ProcessRunning
        public var jobs: JobManager
        public var scripts: ScriptLibrary
        public var scheduler: TaskScheduler
        public var system: SystemInspecting
        public var history: HistoryStore
        public var makeLLM: @Sendable (LLMConfiguration) throws -> LLMClient
        public var cursorFile: URL?

        public init(
            source: MessageSource, gateway: MessageGateway, runner: ProcessRunning, jobs: JobManager,
            scripts: ScriptLibrary, scheduler: TaskScheduler, system: SystemInspecting, history: HistoryStore,
            makeLLM: @escaping @Sendable (LLMConfiguration) throws -> LLMClient, cursorFile: URL?
        ) {
            self.source = source
            self.gateway = gateway
            self.runner = runner
            self.jobs = jobs
            self.scripts = scripts
            self.scheduler = scheduler
            self.system = system
            self.history = history
            self.makeLLM = makeLLM
            self.cursorFile = cursorFile
        }
    }

    private let deps: Dependencies
    private var configuration: AgentConfiguration
    private var cursor: Int64?
    private var seenGUIDs: [String] = []
    private var limiter = RateLimiter()
    private var pendingText: [String: String] = [:]
    private var conversations: [String: [ChatTurn]] = [:]
    private var loops: [Task<Void, Never>] = []
    private var status = EngineStatus()
    private var statusObserver: (@Sendable (EngineStatus) -> Void)?
    /// 命令跑多久还没结束就先回一条"还在运行"。
    private let progressNoticeDelay: TimeInterval

    public init(configuration: AgentConfiguration, dependencies: Dependencies, progressNoticeDelay: TimeInterval = 5) {
        self.configuration = configuration
        self.deps = dependencies
        self.progressNoticeDelay = progressNoticeDelay
    }

    // MARK: 启动和停止

    public func start() {
        guard loops.isEmpty else { return }
        loops = [
            Task { await self.pollLoop() },
            Task { await self.scheduleLoop() }
        ]
    }

    public func stop() async {
        for loop in loops { loop.cancel() }
        loops = []
        await deps.jobs.killAll()
    }

    public func update(_ configuration: AgentConfiguration) { self.configuration = configuration }

    public func setStatusObserver(_ observer: (@Sendable (EngineStatus) -> Void)?) {
        statusObserver = observer
        observer?(status)
    }

    // MARK: 收消息

    private func pollLoop() async {
        while !Task.isCancelled {
            await pollOnce()
            let interval = min(max(configuration.pollIntervalSeconds, 0.5), 60)
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        }
    }

    /// 读一次新消息。每条消息单独处理，慢的命令不会挡住后面的消息。
    @discardableResult
    public func pollOnce() async -> [Task<Void, Never>] {
        do {
            let position = try await startingPosition()
            let batch = try await deps.source.incomingMessages(after: position, limit: 50)
            if batch.cursor != position { moveCursor(to: batch.cursor) }
            report(EngineStatus(databaseError: nil, lastPoll: Date()))
            return batch.messages.map { message in Task { await self.handle(message) } }
        } catch {
            report(EngineStatus(databaseError: error.localizedDescription, lastPoll: Date()))
            return []
        }
    }

    /// 第一次运行从最新一条之后开始，历史消息一概不执行。
    private func startingPosition() async throws -> Int64 {
        let latest = try await deps.source.latestRowID()
        if cursor == nil, let file = deps.cursorFile {
            cursor = (try? JSONFile.load(Cursor.self, from: file))?.rowID
        }
        // 保存的位置比数据库还大，说明数据库被重置过。
        guard let current = cursor, current <= latest else {
            moveCursor(to: latest)
            return latest
        }
        return current
    }

    private func moveCursor(to rowID: Int64) {
        cursor = rowID
        if let file = deps.cursorFile { try? JSONFile.save(Cursor(rowID: rowID), to: file) }
    }

    private func report(_ new: EngineStatus) {
        let changed = new.databaseError != status.databaseError
        let isFirst = status.lastPoll == nil
        status = new
        if changed || isFirst { statusObserver?(new) }
    }

    // MARK: 处理一条消息

    public func handle(_ message: IncomingMessage, now: Date = Date()) async {
        guard configuration.remoteControlEnabled else { return }
        guard !seenGUIDs.contains(message.guid) else { return }
        seenGUIDs.append(message.guid)
        if seenGUIDs.count > 500 { seenGUIDs.removeFirst(seenGUIDs.count - 500) }

        // 以下几种都不回复，免得让陌生人知道这台 Mac 会应答；也不把内容记进历史，那是别人的私信。
        // 短信的发件号码可以伪造，所以只认 iMessage。
        guard let contact = configuration.contact(for: message.senderHandle) else {
            await deps.history.record(.blocked, peer: message.senderHandle, "不在白名单里，已忽略")
            return
        }
        guard message.service.lowercased() == "imessage" else {
            await deps.history.record(.blocked, peer: contact.name, "不是 iMessage（\(message.service)），已忽略")
            return
        }
        guard !message.isGroup else {
            await deps.history.record(.blocked, peer: contact.name, "来自群聊，已忽略")
            return
        }

        let target = Target.message(handle: contact.handle, chatGUID: message.chatGUID)
        let age = now.timeIntervalSince(message.date)
        if age > TimeInterval(configuration.maxMessageAgeSeconds) {
            await deps.history.record(.blocked, peer: contact.name, "消息太旧，没有执行", detail: message.text)
            // 积压很多条时只说一次。
            if limiter.allow("old:\(contact.handle)", limit: 1, now: now) {
                await reply("Mac 刚恢复，之前发的消息已经超过 \(configuration.maxMessageAgeSeconds / 60) 分钟，没有执行。需要的话请重发。", to: target)
            }
            return
        }
        guard limiter.allow("in:\(contact.handle)", limit: configuration.commandsPerMinute, now: now) else {
            await deps.history.record(.blocked, peer: contact.name, "发得太快，已忽略", detail: message.text)
            if limiter.allow("slow:\(contact.handle)", limit: 1, now: now) {
                await reply("发得太快了，请过一分钟再试。", to: target)
            }
            return
        }

        await deps.history.record(.received, peer: contact.name, message.text)
        let command = CommandParser(fixSmartPunctuation: configuration.shell.fixSmartPunctuation).parse(message.text, now: now)
        if let answer = await perform(command, contact: contact, target: target) {
            await reply(answer, to: target)
        }
    }

    // MARK: 在窗口里操作

    /// 执行在 app 窗口里输入的一行，写法和手机上一样。progress 在命令跑得久时收到"还在运行"。
    public func runFromWindow(_ line: String, progress: @escaping @Sendable (String) -> Void = { _ in }) async -> String {
        let command = CommandParser(fixSmartPunctuation: configuration.shell.fixSmartPunctuation).parse(line)
        let answer = await runFromWindow(command, progress: progress)
        if command.needsWindowRecord {
            await deps.history.record(.command, peer: Self.localUser.name, line, detail: answer)
        }
        return answer
    }

    public func runFromWindow(_ command: Command, progress: @escaping @Sendable (String) -> Void = { _ in }) async -> String {
        await perform(command, contact: Self.localUser, target: .window(progress)) ?? ""
    }

    // MARK: 执行

    /// 返回要回复的文字，nil 表示不用回复。
    private func perform(_ command: Command, contact: Contact, target: Target) async -> String? {
        if let permission = command.requiredPermission, !contact.permissions.contains(permission) {
            await deps.history.record(.blocked, peer: contact.name, "没有“\(permission.title)”权限")
            return "你没有“\(permission.title)”的权限，可以在 Mac 上的 app 里打开。"
        }

        // 手机上只能看到和管理自己的定时任务，在这台 Mac 上能管全部。
        let owner = target.isWindow ? nil : contact.handle

        switch command {
        case .help:
            return HelpText.make(
                for: contact.permissions,
                plainTextGoesToAI: configuration.llm.enabled && configuration.llm.answersPlainText
            )
        case .status:
            return await deps.system.summary()
        case .apps:
            return await deps.system.runningApps()
        case .addresses:
            return await deps.system.addresses()
        case .top:
            return await topProcesses()

        case .shell(let line):
            return await runJob(.command, title: line, request: shellRequest(line), contact: contact, target: target)
        case .listScripts:
            return listScripts()
        case .runScript(let name, let arguments):
            return await runScript(name, arguments: arguments, contact: contact, target: target)
        case .listJobs:
            return await listJobs(contact, target: target)
        case .killJob(let id):
            return await killJob(id, contact: contact, target: target)

        case .schedule(let spec, let action):
            return await addTask(spec, action: action, contact: contact, target: target)
        case .listTasks:
            return await listTasks(owner: owner)
        case .pauseTask(let id):
            return await changeTask { try await self.deps.scheduler.setPaused(true, id: id, owner: owner) }
                .map { _ in "已暂停 #\(id)。发 /resume \(id) 恢复。" } ?? "没有编号 \(id) 的定时任务。"
        case .resumeTask(let id):
            return await changeTask { try await self.deps.scheduler.setPaused(false, id: id, owner: owner) }
                .map { "已恢复 #\(id)，下次 \($0.nextRun.map(ScheduleParser.format) ?? "未定")。" } ?? "没有编号 \(id) 的定时任务。"
        case .deleteTask(let id):
            return await changeTask { try await self.deps.scheduler.remove(id, owner: owner) }
                .map { "已删除 #\(id)：\($0.action)" } ?? "没有编号 \(id) 的定时任务。"

        case .ask(let question):
            return await ask(question, contact: contact)
        case .resetConversation:
            conversations[contact.handle] = nil
            return "已开始新对话。"
        case .plainText(let text):
            if configuration.llm.enabled, configuration.llm.answersPlainText, contact.permissions.contains(.ai) {
                return await ask(text, contact: contact)
            }
            return "发 /help 看能用的指令。"

        case .more:
            guard let rest = pendingText.removeValue(forKey: contact.handle) else { return "没有更多内容了。" }
            return rest
        case .invalid(let reason):
            return reason
        }
    }

    private func topProcesses() async -> String {
        let request = ProcessRequest(
            executable: URL(fileURLWithPath: "/bin/ps"),
            arguments: ["-A", "-c", "-r", "-o", "pid=", "-o", "pcpu=", "-o", "pmem=", "-o", "comm="],
            timeout: 10
        )
        guard let result = try? await deps.runner.run(request), result.exitCode == 0 else { return "读不到进程列表。" }
        let rows = result.output.split(separator: "\n").prefix(8).compactMap { line -> String? in
            let parts = line.split(maxSplits: 3, whereSeparator: \.isWhitespace)
            guard parts.count == 4 else { return nil }
            return "\(parts[3])\n  CPU \(parts[1])%，内存 \(parts[2])%，PID \(parts[0])"
        }
        return rows.joined(separator: "\n")
    }

    // MARK: 命令和脚本

    private var childEnvironment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        // 图形 app 启动时没有语言设置，不补上的话中文文件名会变成问号。
        if environment["LANG"] == nil { environment["LANG"] = "zh_CN.UTF-8" }
        environment["TERM"] = "dumb"
        environment["BUBBLESHELL"] = "1"
        return environment
    }

    private var workingDirectory: URL {
        let path = configuration.shell.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard !path.isEmpty else { return home }
        let expanded = (path as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue ? URL(fileURLWithPath: expanded, isDirectory: true) : home
    }

    private func shellRequest(_ line: String) -> ProcessRequest {
        ProcessRequest(
            executable: URL(fileURLWithPath: configuration.shell.shellPath),
            arguments: ["-l", "-c", line],
            environment: childEnvironment,
            workingDirectory: workingDirectory,
            timeout: TimeInterval(max(1, configuration.shell.timeoutSeconds))
        )
    }

    private func listScripts() -> String {
        let scripts = deps.scripts.list()
        guard !scripts.isEmpty else { return "脚本目录是空的。在 Mac 上的 app 里打开“脚本”页，把脚本放进去。" }
        return scripts.map { $0.summary.isEmpty ? "· \($0.fileName)" : "· \($0.fileName)：\($0.summary)" }
            .joined(separator: "\n")
    }

    private func runScript(_ name: String, arguments: [String], contact: Contact, target: Target) async -> String {
        do {
            let script = try deps.scripts.find(name)
            let command = try deps.scripts.command(for: script, arguments: arguments)
            let request = ProcessRequest(
                executable: command.executable,
                arguments: command.arguments,
                environment: childEnvironment,
                workingDirectory: workingDirectory,
                timeout: TimeInterval(max(1, configuration.shell.timeoutSeconds))
            )
            let title = ([script.fileName] + arguments).joined(separator: " ")
            return await runJob(.script, title: title, request: request, contact: contact, target: target)
        } catch {
            return error.localizedDescription
        }
    }

    /// 运行并等它结束。命令和完整结果都记进历史。
    private func runJob(
        _ kind: HistoryEntry.Kind, title: String, request: ProcessRequest, contact: Contact, target: Target
    ) async -> String {
        let entry = await deps.history.record(kind, peer: contact.name, title, outcome: .running)
        do {
            let job = try await deps.jobs.start(
                title: title, owner: contact.handle, limit: configuration.shell.maxConcurrentJobs, request: request
            )
            let delay = progressNoticeDelay
            let notice = Task {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard await self.deps.jobs.isRunning(job.id) else { return }
                await self.reply("还在运行，编号 \(job.id)。跑完会把结果发来，发 /kill \(job.id) 可以停掉。", to: target)
            }
            defer { notice.cancel() }
            let result = try await job.task.value
            let answer = Self.describe(result, timeout: request.timeout)
            await deps.history.finish(entry, detail: answer, outcome: Self.outcome(of: result), duration: result.duration)
            return answer
        } catch {
            let answer = "没能运行：\(error.localizedDescription)"
            await deps.history.finish(entry, detail: answer, outcome: .failed)
            return answer
        }
    }

    private static func outcome(of result: ProcessResult) -> HistoryEntry.Outcome {
        switch result.ending {
        case .exited: return result.exitCode == 0 ? .success : .failed
        case .timedOut: return .failed
        case .cancelled: return .stopped
        }
    }

    static func describe(_ result: ProcessResult, timeout: TimeInterval) -> String {
        var output = ShellText.stripControlSequences(result.output).trimmingCharacters(in: .whitespacesAndNewlines)
        if result.outputWasTruncated { output += "\n…（输出太长，只保留了前面的部分）" }
        let heading: String?
        switch result.ending {
        case .timedOut: heading = "超过 \(Int(timeout)) 秒，已停止。"
        case .cancelled: heading = "已停止。"
        case .exited: heading = result.exitCode == 0 ? nil : "失败，退出码 \(result.exitCode)。"
        }
        switch (heading, output.isEmpty) {
        case (nil, true): return "完成，没有输出。"
        case (nil, false): return output
        case (let heading?, true): return heading
        case (let heading?, false): return heading + "\n" + output
        }
    }

    private func listJobs(_ contact: Contact, target: Target) async -> String {
        let jobs = await deps.jobs.list().filter { target.isWindow || $0.owner == contact.handle }
        guard !jobs.isEmpty else { return "没有正在运行的命令。" }
        return jobs.map { job in
            "#\(job.id) \(job.title.prefix(60))\n  已运行 \(Int(Date().timeIntervalSince(job.startedAt))) 秒"
        }.joined(separator: "\n")
    }

    private func killJob(_ id: Int, contact: Contact, target: Target) async -> String {
        guard await deps.jobs.list().contains(where: { $0.id == id && (target.isWindow || $0.owner == contact.handle) }),
              await deps.jobs.kill(id) != nil
        else { return "没有编号 \(id) 的命令在运行。" }
        return "正在停止 #\(id)。"
    }

    // MARK: 定时任务

    /// 建之前就查清楚能不能执行，免得到点才发现跑不了。返回 nil 表示没问题。
    private func reasonNotToSchedule(_ action: String, for contact: Contact) -> String? {
        let command = CommandParser(fixSmartPunctuation: configuration.shell.fixSmartPunctuation).parse(action)
        if case .invalid(let reason) = command { return reason }
        guard command.canBeScheduled else { return "这个指令不能放进定时任务。" }
        if case .plainText(let text) = command, text.isEmpty { return "还没写要做的事。" }
        if let permission = command.requiredPermission, !contact.permissions.contains(permission) {
            return "\(contact.name) 没有“\(permission.title)”的权限。"
        }
        return nil
    }

    private func addTask(_ spec: ScheduleSpec, action: String, contact: Contact, target: Target) async -> String {
        guard case .message = target else { return "在这台 Mac 上新建，请到“定时任务”页，那里可以选结果发给谁。" }
        if let problem = reasonNotToSchedule(action, for: contact) { return "没有建这个定时任务：\(problem)" }
        do {
            let task = try await deps.scheduler.add(
                owner: contact.handle, chatGUID: target.chatGUID, action: action, spec: spec
            )
            await deps.history.record(.schedule, peer: contact.name, "新建 #\(task.id)：\(action)", detail: spec.summary)
            let next = task.nextRun.map(ScheduleParser.format) ?? "未定"
            return "已建定时任务 #\(task.id)\n做什么：\(action)\n下次：\(next)\n发 /del \(task.id) 可以删掉。"
        } catch {
            return error.localizedDescription
        }
    }

    /// 在窗口里新建或修改。id 为 nil 时新建。结果发给 owner，并按 owner 的权限执行。
    public func saveTask(id: Int?, owner handle: String, action: String, spec: ScheduleSpec) async throws -> ScheduledTask {
        guard let contact = configuration.contact(for: handle) else { throw TaskError(message: "请选一个联系人来接收结果。") }
        if let problem = reasonNotToSchedule(action, for: contact) { throw TaskError(message: problem) }
        let task: ScheduledTask
        if let id {
            guard let updated = try await deps.scheduler.update(id, owner: contact.handle, action: action, spec: spec) else {
                throw TaskError(message: "这个定时任务已经不在了。")
            }
            task = updated
        } else {
            task = try await deps.scheduler.add(owner: contact.handle, chatGUID: nil, action: action, spec: spec)
        }
        await deps.history.record(
            .schedule, peer: Self.localUser.name, "\(id == nil ? "新建" : "修改") #\(task.id)：\(action)",
            detail: "\(spec.summary)，结果发给 \(contact.name)"
        )
        return task
    }

    /// 现在就跑一次，不影响原来的安排。
    public func runTaskNow(_ task: ScheduledTask) async {
        await run(DueTask(task: task, wasMissed: false))
    }

    private func listTasks(owner: String?) async -> String {
        let tasks = await deps.scheduler.list(owner: owner)
        guard !tasks.isEmpty else { return "没有定时任务。" }
        return tasks.map { task in
            let next = task.isPaused ? "已暂停" : "下次 \(task.nextRun.map(ScheduleParser.format) ?? "未定")"
            return "#\(task.id) \(task.action)\n  \(task.spec.summary)，\(next)"
        }.joined(separator: "\n")
    }

    private func changeTask(_ change: () async throws -> ScheduledTask?) async -> ScheduledTask? {
        try? await change()
    }

    private func scheduleLoop() async {
        while !Task.isCancelled {
            await runDueTasks()
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    @discardableResult
    public func runDueTasks(now: Date = Date()) async -> [Task<Void, Never>] {
        guard configuration.remoteControlEnabled else { return [] }
        do {
            return try await deps.scheduler.collectDue(now: now).map { due in Task { await self.run(due) } }
        } catch {
            await deps.history.record(.error, "保存定时任务失败：\(error.localizedDescription)")
            return []
        }
    }

    private func run(_ due: DueTask) async {
        let task = due.task
        // 以现在的白名单为准：人被移除或权限被收回，任务就不再执行。
        guard let contact = configuration.contact(for: task.owner) else {
            await deps.history.record(.blocked, peer: task.owner, "定时任务 #\(task.id) 的创建者不在白名单里，没有执行")
            return
        }
        let target = Target.message(handle: contact.handle, chatGUID: task.chatGUID)
        if due.wasMissed {
            await deps.history.record(.schedule, peer: contact.name, "错过 #\(task.id)：\(task.action)", outcome: .failed)
            // 循环任务下次还会跑，只有单次任务需要告诉用户。
            if case .once(let date) = task.spec {
                await reply("定时任务 #\(task.id) 错过了，没有执行。\n做什么：\(task.action)\n原定：\(ScheduleParser.format(date))", to: target)
            }
            return
        }

        await deps.history.record(.schedule, peer: contact.name, "执行 #\(task.id)：\(task.action)")
        let command = CommandParser(fixSmartPunctuation: configuration.shell.fixSmartPunctuation).parse(task.action)
        if case .plainText(let reminder) = command {
            await reply("提醒：\(reminder)", to: target)
            return
        }
        guard command.canBeScheduled else { return }
        if let answer = await perform(command, contact: contact, target: target) {
            await reply("定时任务 #\(task.id)\n\(answer)", to: target)
        }
    }

    // MARK: 大模型

    private func ask(_ question: String, contact: Contact) async -> String {
        do {
            let client = try deps.makeLLM(configuration.llm)
            var turns = conversations[contact.handle] ?? []
            turns.append(ChatTurn(role: .user, text: question))
            let started = Date()
            let answer = try await client.answer(system: configuration.llm.systemPrompt, turns: turns)
            await deps.history.record(
                .ai, peer: contact.name, question, detail: answer, outcome: .success,
                duration: Date().timeIntervalSince(started), date: started
            )
            // 等回答的时候可能又聊了别的，所以重新取一次再接上。
            var history = conversations[contact.handle] ?? []
            history.append(ChatTurn(role: .user, text: question))
            history.append(ChatTurn(role: .assistant, text: answer))
            conversations[contact.handle] = Array(history.suffix(max(0, configuration.llm.historyTurns) * 2))
            return answer
        } catch {
            await deps.history.record(.ai, peer: contact.name, question, detail: error.localizedDescription, outcome: .failed)
            return error.localizedDescription
        }
    }

    // MARK: 回复

    private func reply(_ text: String, to target: Target) async {
        switch target {
        case .window(let show):
            show(text)
        case .message(let handle, let chatGUID):
            let part = ReplySplitter.split(text, limit: max(200, configuration.maxReplyCharacters))
            var body = part.head
            if let rest = part.rest {
                pendingText[handle] = rest
                body += "\n…还有 \(rest.count) 字，发 /more 接着看。"
            }
            await deliver(OutgoingMessage(recipient: handle, chatGUID: chatGUID, text: body))
        }
    }

    private func deliver(_ message: OutgoingMessage) async {
        let receipt = await deps.gateway.send(message)
        let name = configuration.contact(for: message.recipient)?.name ?? message.recipient
        await deps.history.record(
            .sent, peer: name, message.text, detail: receipt.detail,
            outcome: receipt.status == .failed ? .failed : (receipt.status == .unconfirmed ? .noted : .success)
        )
    }
}

public struct TaskError: LocalizedError, Equatable {
    public let message: String
    public var errorDescription: String? { message }
}

private extension Command {
    /// 在窗口里执行时要不要另记一条历史。命令、脚本和大模型在执行时已经记过，帮助之类的不用记。
    var needsWindowRecord: Bool {
        switch self {
        case .status, .apps, .addresses, .top, .listScripts, .listJobs, .killJob,
             .listTasks, .pauseTask, .resumeTask, .deleteTask:
            return true
        case .shell, .runScript, .ask, .plainText, .schedule, .help, .resetConversation, .more, .invalid:
            return false
        }
    }
}
