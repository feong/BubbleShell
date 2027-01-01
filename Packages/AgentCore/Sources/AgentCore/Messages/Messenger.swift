import Foundation

/// 发 iMessage 的唯一出口：免打扰时拦下主动发给你的，限速，太长的回复分段。发的每一条都在这里记进历史。
public actor Messenger {
    private struct Sent {
        var handle: String
        var text: String
        var date: Date
    }

    /// 给同一个人每分钟最多发多少条。
    private static let maximumPerMinute = 30
    /// 自己发的消息多久以内又收到，就当作是回声。
    private static let echoWindow: TimeInterval = 180

    private let gateway: MessageGateway
    private let quiet: QuietMode
    private let history: HistoryStore
    private var settings: AppSettings
    private var limiter = RateLimiter()
    private var recent: [Sent] = []
    private var chats: [String: String] = [:]
    private var rest: [String: String] = [:]

    public init(gateway: MessageGateway, settings: AppSettings, quiet: QuietMode = QuietMode(file: nil), history: HistoryStore) {
        self.gateway = gateway
        self.quiet = quiet
        self.history = history
        self.settings = settings
    }

    public func update(_ settings: AppSettings) { self.settings = settings }

    /// 收到消息时记下会话，回复就回到原来的会话里。
    public func remember(chat: String?, for handle: String) { chats[handle] = chat }

    /// run 是哪次运行发的，via 是脚本以外的什么让发的，都只用来记历史。
    public func send(
        _ text: String, to handle: String, because reason: SendReason, in run: Int64? = nil, as direction: ChatMessage.Direction = .sent,
        via: String? = nil, now: Date = Date()
    ) async -> SendReceipt {
        guard await !isHeld(handle, reason, now: now) else {
            await history.note(.muted, text, with: peer(handle), in: run, via: via, date: now)
            return SendReceipt(status: .muted)
        }
        return await deliver(text, to: handle, in: run, as: direction, via: via, now: now)
    }

    /// 回复太长时先发一段，剩下的等对方回复"更多"再发。
    @discardableResult
    public func reply(_ text: String, to handle: String, because reason: SendReason, in run: Int64? = nil, now: Date = Date()) async -> SendReceipt {
        guard await !isHeld(handle, reason, now: now) else {
            await history.note(.muted, text, with: peer(handle), in: run, date: now)
            return SendReceipt(status: .muted)
        }
        let part = ReplySplitter.split(text, limit: max(200, settings.messaging.maximumReplyLength))
        rest[handle] = part.rest
        let tail = part.rest.map { "\n…还有 \($0.count) 字，回复“更多”接着看。" } ?? ""
        return await deliver(part.head + tail, to: handle, in: run, now: now)
    }

    private func peer(_ handle: String) -> Peer { settings.contact(for: handle)?.peer ?? Peer(id: handle, name: handle) }

    /// 免打扰只管发给你自己的，发给别人的不受影响。
    private func isHeld(_ handle: String, _ reason: SendReason, now: Date) async -> Bool {
        guard case .unprompted(let script, let isFailure) = reason, handle == settings.owner?.handle else { return false }
        return await quiet.hold(script, isFailure: isFailure, now: now)
    }

    private func deliver(
        _ text: String, to handle: String, in run: Int64?, as direction: ChatMessage.Direction = .sent, via: String? = nil, now: Date
    ) async -> SendReceipt {
        // 先记下再发，不然对方回得快时，次序会反过来。
        let entry = await history.note(direction, text, with: peer(handle), in: run, via: via, date: now)
        let receipt = await pass(text, to: handle, now: now)
        if let guid = receipt.guid { await history.identify(entry, as: guid) }
        if let problem = receipt.problem { await history.fail(entry, problem) }
        return receipt
    }

    private func pass(_ text: String, to handle: String, now: Date) async -> SendReceipt {
        guard limiter.allow(handle, limit: Self.maximumPerMinute, now: now) else {
            return SendReceipt(status: .failed, detail: "一分钟内发得太多，已停止发送")
        }
        // 要在发之前记，不然回声可能先到。
        recent.removeAll { now.timeIntervalSince($0.date) > Self.echoWindow }
        recent.append(Sent(handle: handle, text: Self.key(text), date: now))
        return await gateway.send(OutgoingMessage(recipient: handle, chatGUID: chats[handle], text: text))
    }

    /// 免打扰结束后，把期间没发的汇总成一条发给你。什么都没拦下就不发，返回 nil。
    @discardableResult
    public func tell(_ summary: QuietSummary) async -> SendReceipt? {
        guard summary.count > 0, let owner = settings.owner else { return nil }
        return await reply(summary.text, to: owner.handle, because: .expected)
    }

    /// 还没发完的内容。取走后就不再留着。
    public func takeRest(for handle: String) -> String? { rest.removeValue(forKey: handle) }

    /// 和自己聊天，或者两台 Mac 登录同一个账号时，自己发的消息会再收到一次。不挡住的话，脚本会被自己的回复再触发。
    public func isEcho(_ text: String, from handle: String, now: Date = Date()) -> Bool {
        let key = Self.key(text)
        return recent.contains { $0.handle == handle && $0.text == key && abs(now.timeIntervalSince($0.date)) <= Self.echoWindow }
    }

    private static func key(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// 没打开"收 iMessage"时，不去碰"信息"的数据库，也就不需要那项系统授权。
public final class GatedMessageSource: MessageSource, @unchecked Sendable {
    private let source: MessageSource
    private let lock = NSLock()
    private var isOpen: Bool

    public init(_ source: MessageSource, isOpen: Bool) {
        self.source = source
        self.isOpen = isOpen
    }

    public func setOpen(_ open: Bool) {
        lock.lock()
        defer { lock.unlock() }
        isOpen = open
    }

    private func open() throws -> MessageSource {
        lock.lock()
        defer { lock.unlock() }
        guard isOpen else { throw ChatDatabaseError.noPermission }
        return source
    }

    public func latestRowID() async throws -> Int64 { try await open().latestRowID() }

    public func incomingMessages(after rowID: Int64, limit: Int) async throws -> MessageBatch {
        try await open().incomingMessages(after: rowID, limit: limit)
    }

    public func outgoingRecord(after rowID: Int64, recipient: String, text: String) async throws -> OutgoingRecord {
        try await open().outgoingRecord(after: rowID, recipient: recipient, text: text)
    }

    public func tapbacks(on guids: [String]) async throws -> [String: [Tapback]] { try await open().tapbacks(on: guids) }

    public func tappedMessages(since date: Date) async throws -> [String] { try await open().tappedMessages(since: date) }

    public func conversation(with handle: String, since date: Date) async throws -> [StoredMessage] {
        try await open().conversation(with: handle, since: date)
    }
}
