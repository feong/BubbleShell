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
    private let reactions: ReactionKeeper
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
        reactions = ReactionKeeper(source: source, history: history, settings: settings)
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
        await reactions.update(settings)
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
            let tasks = batch.messages.map { message in Task { await self.handle(message) } }
            await reactions.refresh(batch.tapped)
            return tasks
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
        // 点赞在这里只用来回答提问。点在别处的和运行无关，只由 ReactionKeeper 贴到那条消息上。
        if let target = message.tapped, await !questions.canTap(target) { return }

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
        // 自己刚发出去的又收到一遍，不是新的命令。
        if message.tapped == nil, await messenger.isEcho(message.text, from: contact.handle, now: now) { return }

        await messenger.remember(chat: message.chatGUID, for: contact.handle)
        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let isTap = message.tapped != nil
        let entry = await history.note(
            .received, text, with: contact.peer, via: isTap ? ChatMessage.tapped : nil, guid: isTap ? nil : message.guid, date: now
        )
        if now.timeIntervalSince(message.date) > TimeInterval(settings.messaging.maximumAgeSeconds) {
            await history.fail(entry, "太旧了，没有处理")
            // 积压很多条时只说一次。
            if limiter.allow("old:\(contact.handle)", limit: 1, now: now) {
                await reply("Mac 刚恢复，之前发的消息太旧，没有处理。需要的话请重发。", to: contact)
            }
            return
        }
        guard limiter.allow("in:\(contact.handle)", limit: settings.messaging.messagesPerMinute, now: now) else {
            await history.fail(entry, "发得太快，没有处理")
            if limiter.allow("slow:\(contact.handle)", limit: 1, now: now) { await reply("发得太快了，请过一分钟再试。", to: contact) }
            return
        }

        if Self.moreWords.contains(MessageRouter.normalize(text)), let rest = await messenger.takeRest(for: contact.handle) {
            await reply(rest, to: contact)
            return
        }
        let answer: QuestionCenter.Reply
        if let target = message.tapped {
            answer = await questions.receive(thumb: text, on: target, from: contact.handle)
        } else {
            answer = await questions.receive(text, from: contact.handle, now: now)
        }
        switch answer {
        case .accepted(let note, let run):
            await history.assign(entry, to: run, as: .answer)
            if let note { await reply(note, to: contact) }
        case .unclear(let explanation):
            await reply(explanation, to: contact)
        case .notAnAnswer where message.tapped != nil: break
        case .notAnAnswer:
            await route(text, from: contact, entry: entry, now: now)
        }
    }

    /// entry 是这条消息在历史里的编号。
    private func route(_ text: String, from contact: Contact, entry: Int64, now: Date) async {
        guard let match = MessageRouter.match(text, in: table) else {
            if MessageRouter.looksLikeCommand(text) {
                await reply("没有这个命令。" + commandList(for: contact), to: contact)
            } else if !commands(for: contact).isEmpty, now.timeIntervalSince(hinted[contact.handle] ?? .distantPast) > 600 {
                // 可能只是在和人聊天，所以隔一阵才提示一次。
                hinted[contact.handle] = now
                await reply(commandList(for: contact), to: contact)
            }
            return
        }
        guard settings[script: match.script].message?.allowed.contains(contact.id) == true else {
            await history.fail(entry, "没有允许这个人用“\(match.script)”")
            // 对不是命令的话说没有权限会很奇怪，像是在偷听聊天。
            if match.command != nil { await reply("你不能用“\(match.command ?? "")”。可以在 Mac 上的 BubbleShell 里打开。", to: contact) }
            return
        }

        let script = try? library.find(match.script)
        var body = settings.messaging.restoresPunctuation && match.command != nil ? ShellText.undoSmartPunctuation(match.text) : match.text
        // 发的是别名时，脚本拿到的还是它自己声明的写法。
        let command = match.command.map { script?.official($0) ?? $0 }
        if let command { body = script?.official(body, after: command) ?? body }
        let arguments = command == nil ? [body] : MessageRouter.arguments(from: body, for: script?.parameters ?? [])
        let notice = Task {
            try await Task.sleep(nanoseconds: UInt64(progressDelay * 1_000_000_000))
            let active = await self.runs.active.last(where: { $0.script == match.script && $0.person == contact.name })
            guard let active, !active.isWaiting else { return }
            await self.reply("“\(match.command ?? match.script)”还在运行，跑完把结果发给你。", to: contact, in: active.id)
        }
        let report = await runs.run(.init(
            script: match.script, arguments: arguments, origin: .message,
            trigger: .init(contact: contact, message: text, command: command, entry: entry)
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
        await messenger.reply(text, to: contact.handle, because: .expected, in: run)
    }

    // MARK: 能用的命令

    /// 脚本随时可能在别处改过，所以每次都重新看一遍。
    private var table: CommandTable { CommandTable(scripts: library.list(), settings: settings) }

    /// 帮助里的一行。
    private struct Line {
        var word: String
        var summary: String
        /// 后面还能跟子命令。
        var hasMore = false

        var text: String { word + (hasMore ? " …" : "") + (summary.isEmpty ? "" : "：\(summary)") }
    }

    /// 自带的“帮助”声明的命令。
    private static let helpWord = "帮助"

    /// 这个人能用的命令和说明，最后是接其他话的那一个。
    private func commands(for contact: Contact) -> [Line] {
        let scripts = library.list()
        let table = CommandTable(scripts: scripts, settings: settings)
        let infos = Dictionary(scripts.map { ($0.fileName, $0) }, uniquingKeysWith: { first, _ in first })
        // 一个脚本有几条命令时，只列第一条。
        var listed: Set<String> = []
        var result = table.commands.filter { isAllowed(contact, $0.script) && listed.insert($0.script).inserted }.map { command in
            let info = infos[command.script]
            let hasMore = info?.commands(under: command.word).contains { $0.subcommand != nil } ?? false
            return Line(word: command.word, summary: info?.summary ?? "", hasMore: hasMore)
        }
        if let fallback = table.fallback, isAllowed(contact, fallback) {
            result.append(Line(word: "其他的话", summary: infos[fallback]?.summary ?? ""))
        }
        return result
    }

    private func isAllowed(_ contact: Contact, _ script: String) -> Bool {
        settings[script: script].message?.allowed.contains(contact.id) ?? false
    }

    /// bubble commands 输出的就是它。
    public func commandList(for contact: Contact) -> String {
        let commands = commands(for: contact)
        guard !commands.isEmpty else { return "现在没有你能用的命令。" }
        var lines = ["能用的命令："] + commands.map(\.text)
        if let example = commands.first(where: \.hasMore), commands.contains(where: { $0.word == Self.helpWord }) {
            lines.append("带“…”的后面还能跟别的，例如发“\(Self.helpWord) \(example.word)”看全部用法。")
        }
        return lines.joined(separator: "\n")
    }

    /// bubble commands tv：一条命令的全部用法，包括子命令和别名。
    public func commandList(for contact: Contact, about text: String) -> String {
        let word = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix { !$0.isWhitespace })
        guard let command = table.script(for: word), isAllowed(contact, command.script), let script = try? library.find(command.script) else {
            return "没有“\(word)”这条命令。" + commandList(for: contact)
        }
        let commands = script.commands(under: command.word)
        let lines = commands.map { command in
            let head = [command.name, script.arguments(of: command)].filter { !$0.isEmpty }.joined(separator: " ")
            let summary = command.subcommand == nil ? script.summary : command.summary
            let aliases = command.aliases.isEmpty ? "" : "（也可以写\(command.aliases.joined(separator: "、"))）"
            return head + (summary.isEmpty ? "" : "：\(summary)") + aliases
        }
        // 没有单独那一条时，先说这个脚本是做什么的。
        let title = commands.contains { $0.subcommand == nil } || script.summary.isEmpty ? [] : ["\(commands.first?.word ?? word)：\(script.summary)"]
        return (title + lines).joined(separator: "\n")
    }
}
