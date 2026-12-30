import Foundation

public struct ReceivingStatus: Equatable, Sendable {
    /// nil 表示能正常读到消息。
    public var error: ChatDatabaseError?
    /// nil 表示还没有查过，或者没打开收消息。
    public var lastPoll: Date?

    public init(error: ChatDatabaseError? = nil, lastPoll: Date? = nil) {
        self.error = error
        self.lastPoll = lastPoll
    }

    /// 查过至少一次，而且读到了。
    public var canRead: Bool { lastPoll != nil && error == nil }
}

/// 收 iMessage：核对身份，看是在回答问题还是要运行脚本，然后把结果回给发的人。
public actor MessageCenter {
    private struct Cursor: Codable { var rowID: Int64 }

    private static let pollInterval: TimeInterval = 1.5
    private static let moreWords: Set<String> = ["更多", "more"]

    private let source: MessageSource
    private let messenger: Messenger
    private let questions: QuestionCenter
    private let runs: RunCenter
    private let library: ScriptLibrary
    private let history: HistoryStore
    private let cursorFile: URL?
    /// 跑多久还没结束就先回一条"还在运行"。
    private let progressDelay: TimeInterval
    private var settings: AppSettings
    private var cursor: Int64?
    private var seen: [String] = []
    private var limiter = RateLimiter()
    private var hinted: [String: Date] = [:]
    private var status = ReceivingStatus()
    private var observer: (@Sendable (ReceivingStatus) -> Void)?

    public init(
        settings: AppSettings, source: MessageSource, messenger: Messenger, questions: QuestionCenter, runs: RunCenter,
        library: ScriptLibrary, history: HistoryStore, cursorFile: URL?, progressDelay: TimeInterval = 8
    ) {
        self.settings = settings
        self.source = source
        self.messenger = messenger
        self.questions = questions
        self.runs = runs
        self.library = library
        self.history = history
        self.cursorFile = cursorFile
        self.progressDelay = progressDelay
    }

    public func setObserver(_ observer: (@Sendable (ReceivingStatus) -> Void)?) {
        self.observer = observer
        observer?(status)
    }

    public func update(_ settings: AppSettings) async {
        let old = self.settings
        self.settings = settings
        // 不在白名单里了，就不用等他回答了。
        for contact in old.contacts where settings.contact(for: contact.handle) == nil {
            await questions.declineAll(for: contact.handle)
        }
        if old.messaging.isReceiving, !settings.messaging.isReceiving {
            // 重新打开时从那时的最新一条算起，关着期间的消息一概不处理。
            cursor = nil
            if let cursorFile { try? FileManager.default.removeItem(at: cursorFile) }
            report(ReceivingStatus())
        }
    }

    // MARK: 读新消息

    func pollLoop() async {
        while !Task.isCancelled {
            if settings.messaging.isReceiving { await pollOnce() }
            try? await Task.sleep(nanoseconds: UInt64(Self.pollInterval * 1_000_000_000))
        }
    }

    /// 读一次新消息。每条消息单独处理，慢的脚本不会挡住后面的消息。
    @discardableResult
    public func pollOnce() async -> [Task<Void, Never>] {
        do {
            let position = try await startingPosition()
            let batch = try await source.incomingMessages(after: position, limit: 50)
            if batch.cursor != position { moveCursor(to: batch.cursor) }
            report(ReceivingStatus(lastPoll: Date()))
            return batch.messages.map { message in Task { await self.handle(message) } }
        } catch {
            let problem = error as? ChatDatabaseError ?? .queryFailed(error.localizedDescription)
            report(ReceivingStatus(error: problem, lastPoll: Date()))
            return []
        }
    }

    /// 第一次从最新一条之后开始，以前的消息一概不处理。
    private func startingPosition() async throws -> Int64 {
        let latest = try await source.latestRowID()
        if cursor == nil, let cursorFile { cursor = (try? JSONFile.load(Cursor.self, from: cursorFile))?.rowID }
        // 保存的位置比数据库还大，说明数据库被重置过。
        guard let current = cursor, current <= latest else {
            moveCursor(to: latest)
            return latest
        }
        return current
    }

    private func moveCursor(to rowID: Int64) {
        cursor = rowID
        if let cursorFile { try? JSONFile.save(Cursor(rowID: rowID), to: cursorFile) }
    }

    private func report(_ new: ReceivingStatus) {
        let isWorthTelling = new.error != status.error || (new.lastPoll == nil) != (status.lastPoll == nil)
        status = new
        if isWorthTelling { observer?(new) }
    }

    // MARK: 处理一条消息

    public func handle(_ message: IncomingMessage, now: Date = Date()) async {
        guard settings.messaging.isReceiving, !seen.contains(message.guid) else { return }
        seen.append(message.guid)
        if seen.count > 500 { seen.removeFirst(seen.count - 500) }

        // 以下几种都不回复，免得让陌生人知道这台 Mac 会应答；也不记内容，那是别人的私信。
        // 短信的发件号码可以伪造，所以只认 iMessage。
        guard let contact = settings.contact(for: message.senderHandle) else {
            await history.log(.blocked, "不在白名单里", person: message.senderHandle)
            return
        }
        guard message.service.lowercased() == "imessage" else {
            await history.log(.blocked, "不是 iMessage（\(message.service)）", person: contact.name)
            return
        }
        guard !message.isGroup else {
            await history.log(.blocked, "来自群聊", person: contact.name)
            return
        }
        // 自己刚发出去的又收到一遍，不是新的指令。
        guard await !messenger.isEcho(message.text, from: contact.handle, now: now) else { return }

        await messenger.remember(chat: message.chatGUID, for: contact.handle)
        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if now.timeIntervalSince(message.date) > TimeInterval(settings.messaging.maximumAgeSeconds) {
            await history.log(.blocked, "消息太旧，没有处理：\(text)", person: contact.name)
            // 积压很多条时只说一次。
            if limiter.allow("old:\(contact.handle)", limit: 1, now: now) {
                await reply("Mac 刚恢复，之前发的消息太旧，没有处理。需要的话请重发。", to: contact)
            }
            return
        }
        guard limiter.allow("in:\(contact.handle)", limit: settings.messaging.messagesPerMinute, now: now) else {
            await history.log(.blocked, "发得太快，没有处理：\(text)", person: contact.name)
            if limiter.allow("slow:\(contact.handle)", limit: 1, now: now) { await reply("发得太快了，请过一分钟再试。", to: contact) }
            return
        }

        if Self.moreWords.contains(MessageRouter.normalize(text)), let rest = await messenger.takeRest(for: contact.handle) {
            await reply(rest, to: contact)
            return
        }
        switch await questions.receive(text, from: contact.handle, now: now) {
        case .accepted(let note):
            if let note { await reply(note, to: contact) }
        case .unclear(let explanation):
            await reply(explanation, to: contact)
        case .notAnAnswer:
            await route(text, from: contact, now: now)
        }
    }

    private func route(_ text: String, from contact: Contact, now: Date) async {
        guard let match = MessageRouter.match(text, in: settings.scripts) else {
            await history.log(.unmatched, text, person: contact.name)
            if MessageRouter.looksLikeCommand(text) {
                await reply("没有这个指令。" + commandList(for: contact), to: contact)
            } else if !commands(for: contact).isEmpty, now.timeIntervalSince(hinted[contact.handle] ?? .distantPast) > 600 {
                // 可能只是在和人聊天，所以隔一阵才提示一次。
                hinted[contact.handle] = now
                await reply(commandList(for: contact), to: contact)
            }
            return
        }
        guard settings[script: match.script].message?.allowed.contains(contact.id) == true else {
            await history.log(.blocked, "没有允许用“\(match.script)”：\(text)", person: contact.name)
            // 对"其他所有消息"说没有权限会很奇怪，像是在偷听聊天。
            if match.command != nil { await reply("你不能用“\(match.command ?? "")”。可以在 Mac 上的 BubbleShell 里打开。", to: contact) }
            return
        }

        let parameters = (try? library.find(match.script))?.parameters ?? []
        let body = settings.messaging.restoresPunctuation && match.command != nil ? ShellText.undoSmartPunctuation(match.text) : match.text
        let arguments = match.command == nil ? [body] : MessageRouter.arguments(from: body, for: parameters)
        let notice = Task {
            try await Task.sleep(nanoseconds: UInt64(progressDelay * 1_000_000_000))
            guard await self.runs.active.contains(where: { $0.script == match.script && $0.person == contact.name && !$0.isWaiting }) else { return }
            await self.reply("“\(match.command ?? match.script)”还在运行，跑完把结果发给你。", to: contact)
        }
        let report = await runs.run(.init(
            script: match.script, arguments: arguments, origin: .message,
            trigger: .init(contact: contact, message: text, command: match.command)
        ))
        notice.cancel()
        await answer(report, to: contact)
    }

    /// 脚本输出什么就回什么。没有输出时，脚本自己发过消息就不再多说。
    private func answer(_ report: RunCenter.Report, to contact: Contact) async {
        guard !report.isKnownOnPhone else { return }
        let text = report.messageText
        guard !text.isEmpty else {
            if !report.hasSpoken { await reply("完成，没有输出。", to: contact, in: report.run) }
            return
        }
        await reply(text, to: contact, in: report.run)
    }

    private func reply(_ text: String, to contact: Contact, in run: Int64? = nil) async {
        let receipt = await messenger.reply(text, to: contact.handle)
        let problem = receipt.status == .failed ? receipt.detail ?? "没发出去" : nil
        if let run {
            await history.note(.sent, text, person: contact.name, in: run, problem: problem)
        } else if let problem {
            await history.log(.error, "没能回复 \(contact.name)：\(problem)")
        }
    }

    // MARK: 能用的指令

    /// 这个人能用的指令和说明：先是指令名，再是关键词，最后是接其他话的那一个。
    private func commands(for contact: Contact) -> [(word: String, summary: String)] {
        let summaries = Dictionary(library.list().map { ($0.fileName, $0.summary) }, uniquingKeysWith: { first, _ in first })
        var groups: [MessageTrigger.Kind: [(word: String, summary: String)]] = [:]
        for (name, script) in settings.scripts.sorted(by: { $0.key < $1.key }) {
            guard script.isEnabled, let trigger = script.message, trigger.allowed.contains(contact.id), let summary = summaries[name] else { continue }
            switch trigger.kind {
            case .command: if let word = trigger.words.first { groups[.command, default: []].append((word, summary)) }
            case .keyword: if let word = trigger.words.first { groups[.keyword, default: []].append(("带“\(word)”的话", summary)) }
            case .anything: groups[.anything] = groups[.anything] ?? [("其他的话", summary)]
            }
        }
        return MessageTrigger.Kind.allCases.flatMap { groups[$0] ?? [] }
    }

    /// bubble commands 输出的就是它。
    public func commandList(for contact: Contact) -> String {
        let commands = commands(for: contact)
        guard !commands.isEmpty else { return "现在没有你能用的指令。" }
        return "能用的指令：\n" + commands.map { $0.summary.isEmpty ? $0.word : "\($0.word)：\($0.summary)" }.joined(separator: "\n")
    }
}
