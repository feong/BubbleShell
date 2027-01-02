import Foundation

/// 脚本运行了一次。
public struct RunRecord: Identifiable, Equatable, Sendable {
    /// 怎么运行起来的。
    public enum Origin: String, CaseIterable, Sendable {
        case manual, trial, schedule, message, external, script, panel
        /// 局域网里的设备通过接口运行。
        case api
        /// AI 工具通过 MCP 试运行。
        case agent

        public var title: String {
            switch self {
            case .manual: return "手动"
            case .trial: return "试运行"
            case .schedule: return "定时"
            case .message: return "iMessage"
            case .external: return "快捷指令或终端"
            case .script: return "其他脚本"
            case .panel: return "面板"
            case .api: return "外部接口"
            case .agent: return "AI 试运行"
            }
        }

        /// 脚本里 BUBBLE_RUN 的值。谁在试运行、从外面的哪里来，对脚本来说都一样。
        var variable: String {
            switch self {
            case .agent: return Self.trial.rawValue
            case .api: return Self.external.rawValue
            default: return rawValue
            }
        }

        /// 不是你当面点的，所以"先询问"对它有效。
        public var isAutomatic: Bool {
            switch self {
            case .schedule, .message, .external, .script, .api, .agent: return true
            case .manual, .trial, .panel: return false
            }
        }
    }

    public enum Outcome: String, Sendable {
        /// 在等用户回答，还没开始运行。
        case waiting
        case running
        case success
        case failed
        /// 没同意运行、被停掉，或者运行到一半 app 退出了。
        case stopped

        public var title: String {
            switch self {
            case .waiting: return "等回答"
            case .running: return "运行中"
            case .success: return "成功"
            case .failed: return "失败"
            case .stopped: return "已停止"
            }
        }

        public var isFinished: Bool { self != .waiting && self != .running }
    }

    public var id: Int64
    public var date: Date
    public var script: String
    public var origin: Origin
    /// 谁发的消息触发的。从接口来的，是哪个客户端和它的地址。
    public var person: String?
    public var arguments: String
    /// 完整结果：输出、错误信息、没有运行的原因。
    public var output: String?
    public var outcome: Outcome
    public var duration: TimeInterval?
}

/// 和谁来往。
public struct Peer: Equatable, Sendable {
    /// 对话按它分开：联系人的编号，不在白名单里的用地址。nil 表示不属于哪个对话，例如人就在 Mac 前面。
    public var id: String?
    public var name: String

    public init(id: String?, name: String) {
        self.id = id
        self.name = name
    }

    public static let thisMac = Peer(id: nil, name: "这台 Mac")
}

extension Contact {
    public var peer: Peer { Peer(id: id.uuidString, name: name) }
}

/// 和人来往的一条。
public struct ChatMessage: Identifiable, Equatable, Sendable {
    public enum Direction: String, Sendable {
        case received, sent, muted, question, answer
        /// 问了没等到回答，没有正文。
        case unanswered

        public var title: String {
            switch self {
            case .received: return "收到"
            case .sent: return "发出"
            case .muted: return "免打扰，没有发"
            case .question: return "提问"
            case .answer: return "回答"
            case .unanswered: return "没有回答"
            }
        }
    }

    public static let tapped = "点赞"

    public var id: Int64
    /// 属于哪次运行。nil 表示和脚本无关，例如命令列表、提醒。
    public var run: Int64?
    public var date: Date
    public var direction: Direction
    public var peer: Peer
    public var text: String
    /// 不是这个人发的、也不是脚本发的，是从哪里来的，例如"局域网接口"。不是发来的消息而是点的赞时，是 tapped。
    public var via: String?
    /// 没发出去或者没有处理的原因。
    public var problem: String?
    /// 在"信息"里的编号，表情靠它对上。nil 表示还不知道。
    public var guid: String?
    /// 现在贴在它上面的表情，先点的在前。
    public var reactions: [Reaction] = []
}

/// 对话里的一项：一条消息，或者脚本运行了一次。
public enum ChatEntry: Identifiable, Equatable, Sendable {
    case message(ChatMessage)
    case run(RunRecord)

    public var id: String {
        switch self {
        case .message(let message): return "m\(message.id)"
        case .run(let run): return "r\(run.id)"
        }
    }

    public var date: Date {
        switch self {
        case .message(let message): return message.date
        case .run(let run): return run.date
        }
    }
}

/// AI 工具新建或改了一个脚本，或者更新后第一次打开时 BubbleShell 自己改的。
public struct ScriptEdit: Identifiable, Equatable, Sendable {
    /// BubbleShell 自己改的，author 是它。
    public static let update = "BubbleShell 更新时"

    public var id: Int64
    public var date: Date
    public var script: String
    /// 是哪个工具，它自己报的名字。
    public var author: String
    /// 新建的没有改之前的内容。
    public var isNew: Bool
}

/// 不属于哪个对话的事：拦下的消息、接口调用。
public struct AppEvent: Identifiable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case blocked, api

        public var title: String {
            switch self {
            case .blocked: return "已拦截"
            case .api: return "接口"
            }
        }
    }

    public var id: Int64
    public var date: Date
    public var kind: Kind
    public var person: String?
    public var text: String
}
