import Foundation

/// 每个脚本自己的设置：什么时候自动运行，运行前问不问，结果告诉谁。
public struct ScriptSettings: Codable, Equatable, Sendable {
    /// 定时运行的结果发不发到你的 iPhone。
    public enum Report: String, Codable, CaseIterable, Identifiable, Sendable {
        case never, failures, always

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .never: return "不发"
            case .failures: return "只在失败时发"
            case .always: return "每次都发"
            }
        }
    }

    /// 关掉后，定时、消息和面板都不会运行它，自己点运行还可以。
    public var isEnabled = true
    public var schedules: [ScriptSchedule] = []
    /// nil 表示收到消息不会运行。
    public var message: MessageTrigger?
    /// 自动运行前先问一声。自己点运行时不问，因为那本来就是你要运行。
    public var asksFirst = false
    public var report = Report.failures
    /// 最长运行多少秒，0 表示不限，nil 表示按"通用"里的设置。
    public var timeoutSeconds: Int?
    /// 在界面上填的设置项，按名字存。用默认值的不存。
    public var values: [String: String] = [:]
    /// 填过的密钥，这里只有名字，内容在钥匙串里。
    public var secrets: Set<String> = []

    public init() {}

    enum CodingKeys: String, CodingKey { case isEnabled, schedules, message, asksFirst, report, timeoutSeconds, values, secrets }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.value(.isEnabled, or: isEnabled)
        schedules = try c.value(.schedules, or: schedules)
        message = try c.decodeIfPresent(MessageTrigger.self, forKey: .message)
        asksFirst = try c.value(.asksFirst, or: asksFirst)
        report = try c.value(.report, or: report)
        timeoutSeconds = try c.decodeIfPresent(Int.self, forKey: .timeoutSeconds)
        values = try c.value(.values, or: values)
        secrets = try c.value(.secrets, or: secrets)
    }
}

/// 一条定时。一个脚本可以有几条。
public struct ScriptSchedule: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var spec: ScheduleSpec
    public var arguments: [String]
    public var isPaused: Bool
    /// 间隔跟着哪个设置项。跟着的时候，spec 是它现在的值。
    public var follows: String?

    public init(id: UUID = UUID(), spec: ScheduleSpec, arguments: [String] = [], isPaused: Bool = false, follows: String? = nil) {
        self.id = id
        self.spec = spec
        self.arguments = arguments
        self.isPaused = isPaused
        self.follows = follows
    }
}

/// 收到什么样的 iMessage 时运行，以及谁发的才算。
public struct MessageTrigger: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        /// 第一个词是指令名，后面的是参数。
        case command
        /// 消息里出现关键词。
        case keyword
        /// 别的脚本都没接的消息。
        case anything

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .command: return "以指令名开头"
            case .keyword: return "包含关键词"
            case .anything: return "其他所有消息"
            }
        }
    }

    public var kind: Kind
    /// 指令名或关键词，任何一个对上就算。
    public var words: [String]
    /// 哪些人发的才算，存的是联系人的 id。空的就是谁都不行。
    public var allowed: Set<UUID>

    public init(kind: Kind = .command, words: [String] = [], allowed: Set<UUID> = []) {
        self.kind = kind
        self.words = words
        self.allowed = allowed
    }

    enum CodingKeys: String, CodingKey { case kind, words, allowed }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.value(.kind, or: .command)
        words = try c.value(.words, or: [])
        allowed = try c.value(.allowed, or: [])
    }
}
