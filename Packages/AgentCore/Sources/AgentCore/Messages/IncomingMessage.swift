import Foundation

/// 从"信息"数据库里读到的一条收到的消息，或者点在一条消息上的 👍 或 👎。
public struct IncomingMessage: Equatable, Sendable {
    public var rowID: Int64
    public var guid: String
    public var text: String
    /// 发件人的手机号或邮箱，来自 iMessage 本身，不是消息里写的。
    public var senderHandle: String
    /// iMessage、SMS 或 RCS。
    public var service: String
    public var date: Date
    /// 会话标识，回复时用。
    public var chatGUID: String?
    public var isGroup: Bool
    /// 是点赞时，点在哪条消息上（那条的 guid）。
    public var tapped: String?

    public init(
        rowID: Int64, guid: String, text: String, senderHandle: String, service: String,
        date: Date, chatGUID: String?, isGroup: Bool, tapped: String? = nil
    ) {
        self.rowID = rowID
        self.guid = guid
        self.text = text
        self.senderHandle = senderHandle
        self.service = service
        self.date = date
        self.chatGUID = chatGUID
        self.isGroup = isGroup
        self.tapped = tapped
    }
}

/// 发出去的消息在数据库里的状态。
public enum OutgoingStatus: Equatable, Sendable {
    /// 数据库里还没有对应的记录。
    case notFound
    case pending
    case sent
    case delivered
    case failed(code: Int)
}

/// 发出去的一条，在数据库里的样子。
public struct OutgoingRecord: Equatable, Sendable {
    public var status: OutgoingStatus
    public var guid: String?

    public init(status: OutgoingStatus, guid: String? = nil) {
        self.status = status
        self.guid = guid
    }
}

public protocol MessageSource: Sendable {
    func latestRowID() async throws -> Int64
    /// 返回 rowID 之后收到的消息，按先后排好，以及读到了哪一行。
    func incomingMessages(after rowID: Int64, limit: Int) async throws -> MessageBatch
    func outgoingRecord(after rowID: Int64, recipient: String, text: String) async throws -> OutgoingRecord
    /// 在这些消息上点表情的每一次动作，按先后排好。只看一对一的 iMessage；"信息"里已经没有的消息不在结果里。
    func tapbacks(on guids: [String]) async throws -> [String: [Tapback]]
    /// 从 date 起，有人在哪些消息上点过或取消过表情。
    func tappedMessages(since date: Date) async throws -> [String]
    /// 从 date 起，和一个人一对一来往的文字消息，按先后排好。
    func conversation(with handle: String, since date: Date) async throws -> [StoredMessage]
}

public struct MessageBatch: Equatable, Sendable {
    public var messages: [IncomingMessage]
    public var cursor: Int64
    /// 这期间有人在哪些消息上点了或取消了表情，自己点的也算。
    public var tapped: [String]

    public init(messages: [IncomingMessage], cursor: Int64, tapped: [String] = []) {
        self.messages = messages
        self.cursor = cursor
        self.tapped = tapped
    }
}
