import Foundation

/// bubble 命令发给 app 的请求。
public struct ToolRequest: Codable, Equatable, Sendable {
    public enum Action: Codable, Equatable, Sendable {
        case run(script: String, arguments: [String], input: Data?)
        case send(text: String, to: String?)
        case ask(question: String, options: [String], type: AnswerType, to: String?, timeout: Int?)
        case ai(prompt: String, system: String?, isChat: Bool)
        case forgetChat
        case remind(text: String, to: String?)
        case listReminders
        case cancelReminder(Int)
        /// 能用的命令，或者其中一条的全部用法。
        case commands(String?)
        /// 过多少秒再运行一次，带上这些参数。
        case next(seconds: Int, arguments: [String])
        case cancelNext
        /// 多久、哪个脚本，一句话写在一起。
        case mute(String)
        case unmute(String)
        case listQuiet
        case checkQuiet
        /// 从 MCP 来的，client 是对方报的名字。
        case agent(AgentRequest, client: String?)

        /// 把要发出去的文字过一遍。
        func masked(by mask: (String) -> String) -> Action {
            switch self {
            case .send(let text, let person): return .send(text: mask(text), to: person)
            case .ask(let question, let options, let type, let person, let timeout):
                return .ask(question: mask(question), options: options.map(mask), type: type, to: person, timeout: timeout)
            case .ai(let prompt, let system, let isChat): return .ai(prompt: mask(prompt), system: system.map(mask), isChat: isChat)
            case .remind(let text, let person): return .remind(text: mask(text), to: person)
            default: return self
            }
        }
    }

    public enum AnswerType: String, Codable, Sendable { case text, number, yesNo }

    /// 这次运行的令牌。从快捷指令、终端和 MCP 来的没有，只能用来运行和读写脚本。
    public var token: String?
    public var action: Action

    public init(token: String? = nil, action: Action) {
        self.token = token
        self.action = action
    }
}

/// bubble 命令的结果，照样打印出来、照样退出。
public struct ExternalResult: Codable, Equatable, Sendable {
    /// 没能开始运行：没有这个脚本、缺参数、没有同意等。
    public static let couldNotRun: Int32 = 125
    /// 运行太久或者被停掉。
    public static let wasStopped: Int32 = 124

    public var output: String
    public var errorOutput: String
    public var exitCode: Int32

    public init(output: String = "", errorOutput: String = "", exitCode: Int32 = 0) {
        self.output = output
        self.errorOutput = errorOutput
        self.exitCode = exitCode
    }

    /// 打印一行并正常退出。
    static func line(_ text: String) -> ExternalResult { ExternalResult(output: text.hasSuffix("\n") ? text : text + "\n") }

    static func failure(_ reason: String, exitCode: Int32 = 1) -> ExternalResult {
        ExternalResult(errorOutput: reason + "\n", exitCode: exitCode)
    }
}
