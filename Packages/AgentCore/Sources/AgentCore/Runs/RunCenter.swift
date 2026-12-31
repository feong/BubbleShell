import Foundation

/// 运行脚本的唯一地方。不管从哪里来的运行，都在这里问该问的、补齐参数、启动、记历史。
public actor RunCenter {
    /// 触发运行的那条消息。
    public struct Trigger: Equatable, Sendable {
        public var contact: Contact
        public var message: String
        public var command: String?
        /// 这条消息在历史里的编号。
        public var entry: Int64?

        public init(contact: Contact, message: String, command: String? = nil, entry: Int64? = nil) {
            self.contact = contact
            self.message = message
            self.command = command
            self.entry = entry
        }
    }

    public struct Request: Sendable {
        public var script: String
        public var arguments: [String]
        public var origin: RunRecord.Origin
        /// 交给脚本标准输入的内容。
        public var input: Data?
        public var trigger: Trigger?
        /// 编辑器里还没保存的内容，只有试运行时有。
        public var draft: Data?
        /// 由别的脚本运行时，最初是谁在 iPhone 上发的消息。
        public var asker: Contact?
        /// 这一次最多运行多少秒，nil 表示按设置。
        public var timeoutSeconds: Int?
        /// AI 试运行时才有，包括它里面再运行的脚本。
        var rehearsal: Rehearsal?

        public init(
            script: String, arguments: [String] = [], origin: RunRecord.Origin,
            input: Data? = nil, trigger: Trigger? = nil, draft: Data? = nil, asker: Contact? = nil
        ) {
            self.init(script: script, arguments: arguments, origin: origin, input: input, trigger: trigger, draft: draft, asker: asker, rehearsal: nil)
        }

        init(
            script: String, arguments: [String], origin: RunRecord.Origin, input: Data? = nil, trigger: Trigger? = nil,
            draft: Data? = nil, asker: Contact? = nil, timeoutSeconds: Int? = nil, rehearsal: Rehearsal?
        ) {
            self.script = script
            self.arguments = arguments
            self.origin = origin
            self.input = input
            self.trigger = trigger
            self.draft = draft
            self.asker = asker ?? trigger?.contact
            self.timeoutSeconds = timeoutSeconds
            self.rehearsal = rehearsal
        }
    }

    public struct Report: Equatable, Sendable {
        public var run: Int64?
        public var script: String
        public var outcome: RunRecord.Outcome
        /// 给人看的完整结果，包括错误信息和退出码。
        public var text: String
        /// 只有标准输出。
        public var output = ""
        public var errorOutput = ""
        /// nil 表示没能开始运行。
        public var exitCode: Int32?
        /// 脚本运行时自己给触发的人发过消息。
        public var hasSpoken = false
        /// 是在 iPhone 上取消的，那边已经知道了。
        public var isKnownOnPhone = false
    }

    /// 正在运行或者在等回答的一次。
    public struct Active: Identifiable, Equatable, Sendable {
        public var id: Int64
        public var script: String
        public var origin: RunRecord.Origin
        public var person: String?
        public var startedAt: Date
        public var isWaiting: Bool
    }

    /// 脚本里的 bubble 命令靠它知道自己属于哪一次运行。
    struct Context: Sendable {
        var token: String
        var run: Int64?
        var script: String
        var origin: RunRecord.Origin
        var person: Contact?
        var clock: RunClock
        /// 谁在 iPhone 上等着这次运行。发给他的是回复，发给别人的是主动找人。
        var asker: Contact?
        var rehearsal: Rehearsal?

        func reason(toSend person: Contact) -> SendReason {
            asker?.id == person.id ? .expected : .unprompted(script: script)
        }
    }

    private struct Entry {
        var context: Context
        var process: ProcessBox
        var startedAt: Date
        var isWaiting: Bool
        var task: Task<ProcessResult, Error>?
        var hasSpoken = false
    }

    private struct Refusal: Error {
        var reason: String
        var isKnownOnPhone: Bool
    }

    private static let panelTimeout = 30
    private static let maximumRecordedOutput = 200_000

    private let library: ScriptLibrary
    private let runner: ProcessRunning
    private let history: HistoryStore
    private let questions: QuestionCenter
    private let messenger: Messenger
    private let quiet: QuietMode
    private let environment: ShellEnvironment
    private let paths: AppPaths
    private var settings: AppSettings
    private var entries: [String: Entry] = [:]
    private var observer: (@Sendable ([Active]) -> Void)?

    public init(
        settings: AppSettings, library: ScriptLibrary, runner: ProcessRunning, history: HistoryStore,
        questions: QuestionCenter, messenger: Messenger, quiet: QuietMode, environment: ShellEnvironment, paths: AppPaths
    ) {
        self.settings = settings
        self.library = library
        self.runner = runner
        self.history = history
        self.questions = questions
        self.messenger = messenger
        self.quiet = quiet
        self.environment = environment
        self.paths = paths
    }

    public func update(_ settings: AppSettings) { self.settings = settings }

    // MARK: 正在运行的

    public var active: [Active] {
        entries.values.compactMap { entry in
            entry.context.run.map { run in
                Active(
                    id: run, script: entry.context.script, origin: entry.context.origin, person: entry.context.person?.name,
                    startedAt: entry.startedAt, isWaiting: entry.isWaiting
                )
            }
        }.sorted { $0.id < $1.id }
    }

    public func setObserver(_ observer: (@Sendable ([Active]) -> Void)?) {
        self.observer = observer
        observer?(active)
    }

    @discardableResult
    public func stop(_ run: Int64) async -> Bool {
        guard let entry = entries.values.first(where: { $0.context.run == run }) else { return false }
        entry.task?.cancel()
        await questions.declineAll(in: run)
        return true
    }

    public func stopAll() { for entry in entries.values { entry.task?.cancel() } }

    /// 令牌和进程两样都对得上，才算是这次运行里的脚本在用 bubble。
    func context(token: String, process: pid_t) -> Context? {
        guard let entry = entries[token], let root = entry.process.id, ProcessTree.contains(process, under: root) else { return nil }
        return entry.context
    }

    func noteSpoken(_ token: String) { entries[token]?.hasSpoken = true }

    // MARK: 运行

    public func run(_ request: Request) async -> Report {
        let origin = request.origin
        let person = request.trigger?.contact
        /// 记下这次运行，触发它的消息也归到这里。
        func begin(_ name: String, arguments: String = "", outcome: RunRecord.Outcome, output: String? = nil) async -> Int64 {
            let run = await history.begin(name, origin: origin, person: request.asker?.name, arguments: arguments, outcome: outcome, output: output)
            if let entry = request.trigger?.entry { await history.assign(entry, to: run) }
            return run
        }
        let script: ScriptInfo
        /// 试运行时实际运行的是临时副本，历史和设置都按原来的名字算。
        let name: String
        var draft: ScriptInfo?
        do {
            if let content = request.draft {
                // 还没建好的脚本也能先试。
                name = try (try? library.find(request.script))?.fileName ?? ScriptLibrary.fileName(from: request.script)
                script = try library.makeDraft(of: name, content: content)
                draft = script
            } else {
                script = try library.find(request.script)
                name = script.fileName
            }
        } catch {
            // 自动运行时没人在看，要留下记录。AI 当场就知道了。
            let reason = error.localizedDescription
            let run = origin.isAutomatic && origin != .agent ? await begin(request.script, outcome: .failed, output: reason) : nil
            return Report(run: run, script: request.script, outcome: .failed, text: reason)
        }
        defer { if let draft { library.removeDraft(draft) } }

        let options = settings[script: name]
        let given = request.arguments.map(ShellText.quote).joined(separator: " ")
        if let reason = reasonNotToStart(name, origin: origin) {
            let run = await begin(name, arguments: given, outcome: .stopped, output: reason)
            return Report(run: run, script: name, outcome: .stopped, text: reason)
        }

        let run = await begin(name, arguments: given, outcome: .waiting)
        let context = Context(
            token: TokenGenerator.make(), run: run, script: name, origin: origin, person: person, clock: RunClock(), asker: request.asker,
            rehearsal: request.rehearsal
        )
        entries[context.token] = Entry(context: context, process: ProcessBox(), startedAt: Date(), isWaiting: true)
        notify()
        defer {
            entries[context.token] = nil
            notify()
        }

        do {
            if origin.isAutomatic, options.asksFirst {
                _ = try await ask(origin == .agent ? .confirmTrial : .confirm, in: context, contact: settings.owner)
            }
            let values = try await complete(request.arguments, for: script, in: context)
            await history.start(run, arguments: values.map(ShellText.quote).joined(separator: " "))
            let process = try await process(
                script, arguments: values, in: context, input: request.input, trigger: request.trigger,
                timeout: request.timeoutSeconds ?? options.timeoutSeconds ?? settings.general.timeoutSeconds
            )
            let result = try await launch(process, in: context)
            let text = Self.describe(result, timeout: process.timeout)
            let outcome = Self.outcome(of: result)
            await history.finish(run, output: String(text.prefix(Self.maximumRecordedOutput)), outcome: outcome, duration: result.duration)
            return Report(
                run: run, script: name, outcome: outcome, text: text, output: result.output, errorOutput: result.errorOutput,
                exitCode: result.ending == .exited ? result.exitCode : ExternalResult.wasStopped,
                hasSpoken: entries[context.token]?.hasSpoken ?? false
            )
        } catch let refusal as Refusal {
            await history.finish(run, output: refusal.reason, outcome: .stopped)
            return Report(run: run, script: name, outcome: .stopped, text: refusal.reason, isKnownOnPhone: refusal.isKnownOnPhone)
        } catch {
            await history.finish(run, output: error.localizedDescription, outcome: .failed)
            return Report(run: run, script: name, outcome: .failed, text: error.localizedDescription)
        }
    }

    private func reasonNotToStart(_ script: String, origin: RunRecord.Origin) -> String? {
        // 停用的，别的程序和别的脚本也不能运行。定时、消息和面板在来这里以前就挡住了。
        if origin == .external || origin == .script, !settings[script: script].isEnabled { return "“\(script)”已经停用。" }
        let formal = entries.values.filter { $0.context.origin != .panel }
        if origin == .schedule, formal.contains(where: { $0.context.script == script && $0.context.origin == .schedule }) {
            return "上一次定时还没跑完，这次跳过了。"
        }
        if formal.count >= max(1, settings.general.maximumRuns) {
            return "已经有 \(formal.count) 个脚本在运行，到了上限。"
        }
        return nil
    }

    private func process(
        _ script: ScriptInfo, arguments: [String], in context: Context, input: Data?, trigger: Trigger?, timeout: Int
    ) async throws -> ProcessRequest {
        let command = try library.command(for: script, arguments: arguments)
        var variables = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("BUBBLESHELL_") }
        variables["PATH"] = await paths.toolsDirectory.path + ":" + environment.path()
        // 图形 app 启动时没有语言设置，不补上的话中文文件名会变成问号。
        if variables["LANG"] == nil { variables["LANG"] = "zh_CN.UTF-8" }
        variables["TERM"] = "dumb"
        variables["BUBBLE_TOKEN"] = context.token
        variables["BUBBLE_SOCKET"] = paths.socketFile.path
        variables["BUBBLE_RUN"] = context.origin.variable
        variables["BUBBLE_SCRIPT"] = context.script
        variables["BUBBLE_PERSON"] = trigger?.contact.name
        variables["BUBBLE_MESSAGE"] = trigger?.message
        variables["BUBBLE_COMMAND"] = trigger?.command
        let box = entries[context.token]?.process
        return ProcessRequest(
            executable: command.executable, arguments: command.arguments, environment: variables,
            workingDirectory: workingDirectory, timeout: TimeInterval(max(0, timeout)),
            maxOutputBytes: context.origin == .external ? 5_000_000 : 1_000_000,
            input: input, separatesErrors: true, clock: context.clock,
            started: { box?.set($0) }
        )
    }

    private func launch(_ request: ProcessRequest, in context: Context) async throws -> ProcessResult {
        let runner = self.runner
        let task = Task { try await runner.run(request) }
        entries[context.token]?.task = task
        entries[context.token]?.isWaiting = false
        notify()
        // 快捷指令那边停了，这里也跟着停。
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private var workingDirectory: URL {
        let path = settings.general.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard !path.isEmpty else { return home }
        let expanded = (path as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue ? URL(fileURLWithPath: expanded, isDirectory: true) : home
    }

    // MARK: 提问

    /// 按声明的参数把值补齐。给了的先检查，没给的用默认值，再没有就问。
    private func complete(_ arguments: [String], for script: ScriptInfo, in context: Context) async throws -> [String] {
        // 快捷指令和 AI 自己会补上，这里停下来等反而会让它卡住。
        let canAsk = ![.external, .script, .agent].contains(context.origin)
        var values: [String] = []
        for (index, parameter) in script.parameters.enumerated() {
            if index < arguments.count, !arguments[index].isEmpty {
                do {
                    values.append(try parameter.value(from: arguments[index]))
                    continue
                } catch {
                    guard canAsk else { throw ReasonError("参数“\(parameter.name)”不对，\(error.localizedDescription)") }
                }
            } else if let fallback = parameter.fallback {
                values.append(fallback)
                continue
            }
            guard canAsk else { throw ReasonError("缺少参数“\(parameter.name)”。") }
            values.append(try await ask(.parameter(parameter), in: context, contact: context.person ?? settings.owner))
        }
        return values + arguments.dropFirst(script.parameters.count)
    }

    private func ask(_ kind: Question.Kind, in context: Context, contact: Contact?) async throws -> String {
        let minutes = max(1, settings.general.questionTimeoutMinutes)
        switch await ask(kind, in: context, contact: contact, timeout: TimeInterval(minutes * 60)) {
        case .value(let value, _): return value
        case .declined(let byPhone): throw Refusal(reason: "选了不运行。", isKnownOnPhone: byPhone)
        case .timedOut: throw Refusal(reason: "等了 \(minutes) 分钟没有回答，没有运行。", isKnownOnPhone: false)
        }
    }

    /// 在 Mac 上弹窗问，同时发到 contact 的 iPhone 上，谁先回答算谁的。等的时间不算运行时间。
    /// 手动运行的只在 Mac 上问，因为人就在 Mac 前面；脚本指明了问谁时 usesPhone 为 true。
    func ask(
        _ kind: Question.Kind, in context: Context, contact: Contact?, timeout: TimeInterval, usesPhone: Bool = false
    ) async -> Answer {
        // 没打开收消息时，iPhone 上回答了也收不到，所以只在 Mac 上问。
        let isAtMac = context.rehearsal != nil || !usesPhone && (context.origin == .manual || context.origin == .trial)
        var phone = settings.messaging.isReceiving && !isAtMac ? contact : nil
        // 问过谁，回答就记在和谁的对话里，哪怕最后是在 Mac 上答的。
        let peer = phone?.peer ?? .thisMac
        // 免打扰时不去问你，留在 Mac 上等。你自己从 iPhone 上发起的照常问。
        if let person = phone, person.id == settings.owner?.id, context.reason(toSend: person) != .expected, await quiet.isQuiet(context.script) {
            await history.note(.muted, "提问：\(kind.question)", with: person.peer, in: context.run)
            phone = nil
        }
        context.clock.pause()
        entries[context.token]?.isWaiting = true
        notify()
        defer {
            context.clock.resume()
            entries[context.token]?.isWaiting = false
            notify()
        }
        let messenger = self.messenger
        let history = self.history
        let answer = await questions.ask(
            kind, script: context.script, run: context.run, handle: phone?.handle, timeout: timeout
        ) { [phone] question in
            guard let phone else { return }
            _ = await messenger.send(question.messageText, to: phone.handle, because: .expected, in: context.run, as: .question)
        }
        let via = peer == .thisMac ? nil : Peer.thisMac.name
        switch answer {
        // 从 iPhone 答的，收到时已经按原话记下了。
        case .value(_, byPhone: true), .declined(byPhone: true): break
        case .value(let value, byPhone: false): await history.note(.answer, value, with: peer, in: context.run, via: via)
        case .declined(byPhone: false): await history.note(.answer, "取消", with: peer, in: context.run, via: via)
        case .timedOut: await history.note(.unanswered, "", with: peer, in: context.run)
        }
        return answer
    }

    // MARK: 面板

    /// 给面板运行一次。不问任何问题，不占同时运行的名额，正常时也不记历史。
    public func runForPanel(_ name: String) async -> PanelOutput {
        do {
            let script = try library.find(name)
            guard !entries.values.contains(where: { $0.context.script == script.fileName }) else { return .busy }
            let values = try script.parameters.map { parameter -> String in
                guard let value = parameter.fallback else {
                    throw ReasonError("要填参数“\(parameter.name)”，但面板刷新时不能提问。给它写上 default 就可以。")
                }
                return value
            }
            let context = Context(
                token: TokenGenerator.make(), run: nil, script: script.fileName, origin: .panel, person: nil, clock: RunClock()
            )
            entries[context.token] = Entry(context: context, process: ProcessBox(), startedAt: Date(), isWaiting: false)
            defer { entries[context.token] = nil }
            let request = try await process(script, arguments: values, in: context, input: nil, trigger: nil, timeout: Self.panelTimeout)
            let result = try await launch(request, in: context)
            switch result.ending {
            case .exited where result.exitCode == 0:
                return result.outputWasTruncated ? .failed("输出太长，画不出来。") : .output(result.output)
            default:
                return .failed(Self.describe(result, timeout: request.timeout))
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// 面板刷新很频繁，历史里只留出错和恢复。
    public func recordPanelChange(of script: String, _ change: PanelCenter.Change) async {
        switch change {
        case .failed(let reason): await history.begin(script, origin: .panel, outcome: .failed, output: reason)
        case .recovered: await history.begin(script, origin: .panel, outcome: .success, output: "恢复正常。")
        }
    }

    // MARK: 结果

    private func notify() { observer?(active) }

    static func outcome(of result: ProcessResult) -> RunRecord.Outcome {
        switch result.ending {
        case .exited: return result.exitCode == 0 ? .success : .failed
        case .timedOut: return .failed
        case .cancelled: return .stopped
        }
    }

    static func describe(_ result: ProcessResult, timeout: TimeInterval) -> String {
        var output = [result.output, result.errorOutput]
            .map { ShellText.stripControlSequences($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        if result.outputWasTruncated { output += "\n…（输出太长，只保留了前面的部分）" }
        let heading: String?
        switch result.ending {
        case .timedOut: heading = "超过 \(Int(timeout)) 秒，已停止。"
        case .cancelled: heading = "已停止。"
        case .exited: heading = result.exitCode == 0 ? nil : "失败，退出码 \(result.exitCode)。"
        }
        return [heading, output.isEmpty ? nil : output].compactMap { $0 }.joined(separator: "\n")
    }
}

/// 进程号从别的线程上写进来。
private final class ProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: pid_t?

    var id: pid_t? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ pid: pid_t) {
        lock.lock()
        defer { lock.unlock() }
        value = pid
    }
}

extension RunCenter.Report {
    /// 发到 iPhone 上的样子。画卡片的脚本换成几行字，不发一大段 JSON。没有内容时是空的。
    public var messageText: String {
        guard outcome == .success else { return text }
        return CardParser.cardIfPresent(in: output)?.plainText ?? text
    }

    /// 输出看起来是卡片时，画出来或者说明哪里写错了。普通输出返回 nil。
    public var card: Result<Card, ReasonError>? {
        guard outcome == .success, output.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") else { return nil }
        do { return .success(try CardParser.parse(output)) } catch { return .failure(ReasonError(error.localizedDescription)) }
    }
}
