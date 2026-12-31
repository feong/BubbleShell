import Foundation

/// 脚本运行了一次。
public struct RunRecord: Identifiable, Equatable, Sendable {
    /// 怎么运行起来的。
    public enum Origin: String, CaseIterable, Sendable {
        case manual, trial, schedule, message, external, script, panel

        public var title: String {
            switch self {
            case .manual: return "手动"
            case .trial: return "试运行"
            case .schedule: return "定时"
            case .message: return "iMessage"
            case .external: return "快捷指令或终端"
            case .script: return "其他脚本"
            case .panel: return "面板"
            }
        }

        /// 不是你当面点的，所以"先询问"对它有效。
        public var isAutomatic: Bool {
            switch self {
            case .schedule, .message, .external, .script: return true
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
    /// 谁发的消息触发的。
    public var person: String?
    public var arguments: String
    /// 完整结果：输出、错误信息、没有运行的原因。
    public var output: String?
    public var outcome: Outcome
    public var duration: TimeInterval?
}

/// 一次运行期间和人的来往。
public struct RunMessage: Identifiable, Equatable, Sendable {
    public enum Direction: String, Sendable {
        case received, sent, muted, question, answer

        public var title: String {
            switch self {
            case .received: return "收到"
            case .sent: return "发出"
            case .muted: return "免打扰，没有发"
            case .question: return "提问"
            case .answer: return "回答"
            }
        }
    }

    public var id: Int64
    public var date: Date
    public var direction: Direction
    public var person: String
    public var text: String
    /// 没发出去的原因。
    public var problem: String?
}

/// 不属于某次运行的事：拦下的消息、接口调用、出错。
public struct AppEvent: Identifiable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case blocked, unmatched, api, error

        public var title: String {
            switch self {
            case .blocked: return "已拦截"
            case .unmatched: return "没有对应的脚本"
            case .api: return "接口"
            case .error: return "出错"
            }
        }
    }

    public var id: Int64
    public var date: Date
    public var kind: Kind
    public var person: String?
    public var text: String
}
