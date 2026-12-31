import Foundation

public enum DeliveryStatus: String, Codable, Sendable {
    /// 对方设备已收到。
    case delivered
    /// 已经发出，还没有送达回执。
    case sent
    /// "信息"接受了，但在等待时间内没有查到结果。
    case unconfirmed
    case failed
    /// 正在免打扰，没有发。
    case muted
}

public struct SendReceipt: Equatable, Sendable {
    public var status: DeliveryStatus
    public var detail: String?
    /// 这条消息在"信息"里的编号，对方点赞时靠它对上。
    public var guid: String?

    public init(status: DeliveryStatus, detail: String? = nil, guid: String? = nil) {
        self.status = status
        self.detail = detail
        self.guid = guid
    }

    /// 没发出去的原因。因为免打扰没发的不算。
    var problem: String? { status == .failed ? detail ?? "没发出去" : nil }
}

/// 所有发送都经过这里：一次只发一条，发完回数据库里查结果。
///
/// "信息"的脚本接口就算没真正发出去也可能不报错，所以要查数据库才算数。
public actor MessageGateway {
    private let sender: MessageSending
    private let source: MessageSource
    private let confirmationTimeout: TimeInterval
    private let confirmationInterval: TimeInterval
    private var tail: Task<Void, Never>?

    public init(
        sender: MessageSending,
        source: MessageSource,
        confirmationTimeout: TimeInterval = 12,
        confirmationInterval: TimeInterval = 0.5
    ) {
        self.sender = sender
        self.source = source
        self.confirmationTimeout = confirmationTimeout
        self.confirmationInterval = confirmationInterval
    }

    public func send(_ message: OutgoingMessage) async -> SendReceipt {
        let previous = tail
        let work = Task { () -> SendReceipt in
            await previous?.value
            return await self.deliver(message)
        }
        tail = Task { _ = await work.value }
        return await work.value
    }

    private func deliver(_ message: OutgoingMessage) async -> SendReceipt {
        let baseline = try? await source.latestRowID()
        do {
            try await sender.send(message)
        } catch {
            return SendReceipt(status: .failed, detail: error.localizedDescription)
        }
        guard let before = baseline else {
            return SendReceipt(status: .unconfirmed, detail: "读不到“信息”的数据库，无法确认")
        }

        let deadline = Date().addingTimeInterval(confirmationTimeout)
        var last = OutgoingRecord(status: .notFound)
        while Date() < deadline {
            last = (try? await source.outgoingRecord(
                after: before, recipient: message.recipient, text: message.text
            )) ?? OutgoingRecord(status: .notFound)
            switch last.status {
            case .delivered: return SendReceipt(status: .delivered, guid: last.guid)
            case .sent: return SendReceipt(status: .sent, guid: last.guid)
            case .failed(let code):
                // 22 是最常见的一种：对方没有 iMessage，或地址不对。
                let hint = code == 22 ? "对方可能没有开通 iMessage" : "“信息”报错"
                return SendReceipt(status: .failed, detail: "\(hint)（错误 \(code)）")
            case .pending, .notFound:
                try? await Task.sleep(nanoseconds: UInt64(confirmationInterval * 1_000_000_000))
            }
        }
        let detail = last.status == .pending ? "还在发送中" : "数据库里没有找到这条消息"
        return SendReceipt(status: .unconfirmed, detail: detail, guid: last.guid)
    }
}
