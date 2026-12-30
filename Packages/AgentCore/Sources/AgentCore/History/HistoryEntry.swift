import Foundation

/// 历史里的一条。
public struct HistoryEntry: Identifiable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Hashable, Sendable {
        case received, sent, command, script, schedule, ai, api, blocked, error, info

        public var title: String {
            switch self {
            case .received: return "收到"
            case .sent: return "发出"
            case .command: return "命令"
            case .script: return "脚本"
            case .schedule: return "定时任务"
            case .ai: return "大模型"
            case .api: return "接口"
            case .blocked: return "拦截"
            case .error: return "错误"
            case .info: return "信息"
            }
        }
    }

    public enum Outcome: String, Sendable {
        /// 没有成败之分，例如收到一条消息。
        case noted
        case running
        case success
        case failed
        /// 被停掉，或者运行到一半 app 退出了。
        case stopped
    }

    public var id: Int64
    public var date: Date
    public var kind: Kind
    /// 对方是谁：联系人的称呼、来访地址，或者"这台 Mac"。
    public var peer: String?
    /// 消息原文、命令、问题等。
    public var text: String
    /// 完整结果：命令输出、模型回答、失败原因等。
    public var detail: String?
    public var outcome: Outcome
    public var duration: TimeInterval?

    public init(
        id: Int64, date: Date, kind: Kind, peer: String? = nil, text: String,
        detail: String? = nil, outcome: Outcome = .noted, duration: TimeInterval? = nil
    ) {
        self.id = id
        self.date = date
        self.kind = kind
        self.peer = peer
        self.text = text
        self.detail = detail
        self.outcome = outcome
        self.duration = duration
    }
}

/// 历史页上的筛选项。
public enum HistoryCategory: String, CaseIterable, Identifiable, Sendable {
    case all, messages, commands, schedule, ai, api, problems

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "全部"
        case .messages: return "收发的消息"
        case .commands: return "命令和脚本"
        case .schedule: return "定时任务"
        case .ai: return "大模型"
        case .api: return "接口"
        case .problems: return "拦截和错误"
        }
    }

    var kinds: [HistoryEntry.Kind] {
        switch self {
        case .all: return HistoryEntry.Kind.allCases
        case .messages: return [.received, .sent]
        case .commands: return [.command, .script]
        case .schedule: return [.schedule]
        case .ai: return [.ai]
        case .api: return [.api]
        case .problems: return [.blocked, .error]
        }
    }
}
