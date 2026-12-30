import Foundation

/// 发 iMessage 的唯一出口：限速，记住自己发过什么，太长的回复分段。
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
    private var maximumReplyLength: Int
    private var limiter = RateLimiter()
    private var recent: [Sent] = []
    private var chats: [String: String] = [:]
    private var rest: [String: String] = [:]

    public init(gateway: MessageGateway, settings: AppSettings) {
        self.gateway = gateway
        maximumReplyLength = settings.messaging.maximumReplyLength
    }

    public func update(_ settings: AppSettings) { maximumReplyLength = settings.messaging.maximumReplyLength }

    /// 收到消息时记下会话，回复就回到原来的会话里。
    public func remember(chat: String?, for handle: String) { chats[handle] = chat }

    public func send(_ text: String, to handle: String, now: Date = Date()) async -> SendReceipt {
        guard limiter.allow(handle, limit: Self.maximumPerMinute, now: now) else {
            return SendReceipt(status: .failed, detail: "一分钟内发得太多，已停止发送")
        }
        // 要在发之前记，不然回声可能先到。
        recent.removeAll { now.timeIntervalSince($0.date) > Self.echoWindow }
        recent.append(Sent(handle: handle, text: Self.key(text), date: now))
        return await gateway.send(OutgoingMessage(recipient: handle, chatGUID: chats[handle], text: text))
    }

    /// 回复太长时先发一段，剩下的等对方回复"更多"再发。
    public func reply(_ text: String, to handle: String) async -> SendReceipt {
        let part = ReplySplitter.split(text, limit: max(200, maximumReplyLength))
        rest[handle] = part.rest
        let tail = part.rest.map { "\n…还有 \($0.count) 字，回复“更多”接着看。" } ?? ""
        return await send(part.head + tail, to: handle)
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

    public func outgoingStatus(after rowID: Int64, recipient: String, text: String) async throws -> OutgoingStatus {
        try await open().outgoingStatus(after: rowID, recipient: recipient, text: text)
    }
}
