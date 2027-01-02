import Foundation

/// 每个脚本自己的设置：什么时候自动运行，运行前问不问。
public struct ScriptSettings: Codable, Equatable, Sendable {
    /// 0.5.0 以前，定时的结果发不发可以选。现在只在失败时发，选过别的要说一次。
    public enum OldReport: String, Codable, Sendable { case never, always }

    /// 关掉后，定时、消息、接口和面板都不会运行它，自己点运行还可以。
    public var isEnabled = true
    public var schedules: [ScriptSchedule] = []
    /// nil 表示收到消息不会运行。
    public var message: MessageTrigger?
    /// 局域网接口能不能运行它。默认不能，拿着令牌的设备不会因为换了新版就多出本事来。
    public var allowsAPI = false
    /// 自动运行前先问一声。自己点运行时不问，因为那本来就是你要运行。
    public var asksFirst = false
    public var oldReport: OldReport?
    /// 最长运行多少秒，0 表示不限，nil 表示按"通用"里的设置。
    public var timeoutSeconds: Int?
    /// 在界面上填的设置项，按名字存。用默认值的不存。
    public var values: [String: String] = [:]
    /// 填过的密钥，这里只有名字，内容在钥匙串里。
    public var secrets: Set<String> = []

    public init() {}

    enum CodingKeys: String, CodingKey { case isEnabled, schedules, message, allowsAPI, asksFirst, oldReport, report, timeoutSeconds, values, secrets }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.value(.isEnabled, or: isEnabled)
        schedules = try c.value(.schedules, or: schedules)
        message = try c.decodeIfPresent(MessageTrigger.self, forKey: .message)
        allowsAPI = try c.value(.allowsAPI, or: allowsAPI)
        asksFirst = try c.value(.asksFirst, or: asksFirst)
        oldReport = try c.decodeIfPresent(OldReport.self, forKey: .oldReport)
        // 没有定时的，这一项本来就没有用上。
        if !schedules.isEmpty, let report = try c.decodeIfPresent(String.self, forKey: .report) { oldReport = OldReport(rawValue: report) }
        timeoutSeconds = try c.decodeIfPresent(Int.self, forKey: .timeoutSeconds)
        values = try c.value(.values, or: values)
        secrets = try c.value(.secrets, or: secrets)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(isEnabled, forKey: .isEnabled)
        try c.encode(schedules, forKey: .schedules)
        try c.encodeIfPresent(message, forKey: .message)
        try c.encode(allowsAPI, forKey: .allowsAPI)
        try c.encode(asksFirst, forKey: .asksFirst)
        try c.encodeIfPresent(oldReport, forKey: .oldReport)
        try c.encodeIfPresent(timeoutSeconds, forKey: .timeoutSeconds)
        try c.encode(values, forKey: .values)
        try c.encode(secrets, forKey: .secrets)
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

/// 收到 iMessage 时运行，以及谁发的才算。认哪些命令写在脚本里，见 CommandTable。
public struct MessageTrigger: Codable, Equatable, Sendable {
    /// 哪些人发的才算，存的是联系人的 id。空的就是谁都不行。
    public var allowed: Set<UUID>

    // 0.4.0 以前，收到什么消息时运行是填在设置里的。
    /// 还没写进脚本的命令，见 moveCommands。
    var oldCommands: [String] = []
    /// 接别的脚本都没接的消息，也还没写进脚本。
    var takesAnything = false
    /// 填过的关键词。现在没有这种触发方式了，留着给用户看一眼。
    public var oldKeywords: [String] = []

    public init(allowed: Set<UUID> = []) { self.allowed = allowed }

    enum CodingKeys: String, CodingKey { case allowed, oldCommands, takesAnything, oldKeywords, kind, words }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        allowed = try c.value(.allowed, or: [])
        oldCommands = try c.value(.oldCommands, or: [])
        takesAnything = try c.value(.takesAnything, or: false)
        oldKeywords = try c.value(.oldKeywords, or: [])
        let words: [String] = try c.value(.words, or: [])
        switch try c.decodeIfPresent(String.self, forKey: .kind) {
        case "command": oldCommands = words
        case "keyword": oldKeywords = words
        case "anything": takesAnything = true
        default: break
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(allowed, forKey: .allowed)
        if !oldCommands.isEmpty { try c.encode(oldCommands, forKey: .oldCommands) }
        if takesAnything { try c.encode(true, forKey: .takesAnything) }
        if !oldKeywords.isEmpty { try c.encode(oldKeywords, forKey: .oldKeywords) }
    }
}
