import Foundation

/// AI 工具通过 MCP 对脚本做的事。由 MCP 进程交给正在运行的 app 去做。
public enum AgentRequest: Codable, Equatable, Sendable {
    case list
    case read(String)
    case create(name: String, content: String)
    /// version 是读的时候给的，对不上说明别处改过。
    case update(name: String, content: String, version: String)
    case tryOut(AgentTrial)
    case runs(of: String, limit: Int)
}

/// 试运行一次。
public struct AgentTrial: Codable, Equatable, Sendable {
    public var script: String
    public var arguments: [String] = []
    /// 不为 nil 时运行它，不保存。
    public var content: String?
    /// 脚本用 bubble 提问时，依次用这些回答。
    public var answers: [String] = []
    public var input: String?
    public var timeoutSeconds: Int?
    /// 只给这一次用的设置项。
    public var settings: [String: String]?
    /// 要不要用真的密钥，要的话先问用户。
    public var usesSecrets: Bool?
}

/// 试运行时，bubble 命令里会影响别人和以后的事都不真的做，只记下来。
final class Rehearsal: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String]
    private var notes: [String] = []

    init(answers: [String] = []) { self.answers = answers }

    func note(_ text: String) {
        lock.lock()
        defer { lock.unlock() }
        notes.append(text)
    }

    func nextAnswer() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return answers.isEmpty ? nil : answers.removeFirst()
    }

    var noted: [String] {
        lock.lock()
        defer { lock.unlock() }
        return notes
    }
}
