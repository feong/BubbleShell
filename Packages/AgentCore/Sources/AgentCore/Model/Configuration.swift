import Foundation

/// 联系人能用哪些功能。每一项单独开关，执行任意命令默认关闭。
public enum Permission: String, Codable, CaseIterable, Hashable, Sendable {
    /// 查询 Mac 状态
    case query
    /// 运行脚本目录里的脚本
    case script
    /// 执行任意 shell 命令
    case shell
    /// 创建和管理定时任务
    case schedule
    /// 调用大模型
    case ai

    public var title: String {
        switch self {
        case .query: return "查询状态"
        case .script: return "运行脚本"
        case .shell: return "执行命令"
        case .schedule: return "定时任务"
        case .ai: return "大模型"
        }
    }
}

/// 白名单里的一个人。只有白名单里的 iMessage 地址能遥控这台 Mac。
public struct Contact: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// 规范化后的地址：带国家码的手机号（+8613800138000）或小写邮箱。
    public var handle: String
    public var permissions: Set<Permission>

    public static let defaultPermissions: Set<Permission> = [.query, .script, .schedule, .ai]

    public init(
        id: UUID = UUID(),
        name: String,
        handle: String,
        permissions: Set<Permission> = Contact.defaultPermissions
    ) {
        self.id = id
        self.name = name
        self.handle = handle
        self.permissions = permissions
    }
}

public struct ShellConfiguration: Codable, Equatable, Sendable {
    /// 用哪个 shell 执行命令，以登录方式启动，这样能读到你的 PATH。
    public var shellPath: String = "/bin/zsh"
    /// 空字符串表示用户主目录。
    public var workingDirectory: String = ""
    public var timeoutSeconds: Int = 120
    public var maxConcurrentJobs: Int = 4
    /// iPhone 键盘会把 " 换成 “”、把 -- 换成 —，执行前换回来。
    public var fixSmartPunctuation: Bool = true

    public init() {}

    enum CodingKeys: String, CodingKey {
        case shellPath, workingDirectory, timeoutSeconds, maxConcurrentJobs, fixSmartPunctuation
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ShellConfiguration()
        shellPath = try c.decodeIfPresent(String.self, forKey: .shellPath) ?? d.shellPath
        workingDirectory = try c.decodeIfPresent(String.self, forKey: .workingDirectory) ?? d.workingDirectory
        timeoutSeconds = try c.decodeIfPresent(Int.self, forKey: .timeoutSeconds) ?? d.timeoutSeconds
        maxConcurrentJobs = try c.decodeIfPresent(Int.self, forKey: .maxConcurrentJobs) ?? d.maxConcurrentJobs
        fixSmartPunctuation = try c.decodeIfPresent(Bool.self, forKey: .fixSmartPunctuation) ?? d.fixSmartPunctuation
    }
}

public enum LLMProvider: String, Codable, CaseIterable, Sendable {
    /// 兼容 OpenAI Chat Completions 的接口，包括多数云服务和本地的 Ollama、LM Studio。
    case openAICompatible
    /// Anthropic Messages 接口。
    case anthropic

    public var title: String {
        switch self {
        case .openAICompatible: return "OpenAI 兼容接口"
        case .anthropic: return "Anthropic 接口"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .openAICompatible: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com"
        }
    }
}

public struct LLMConfiguration: Codable, Equatable, Sendable {
    public var enabled: Bool = false
    public var provider: LLMProvider = .openAICompatible
    public var baseURL: String = LLMProvider.openAICompatible.defaultBaseURL
    /// 模型名没有默认值，由用户填写。
    public var model: String = ""
    public var systemPrompt: String = "你在通过 iMessage 回答用户。回答简短直接，用纯文本，不要用 Markdown。"
    public var maxTokens: Int = 4096
    /// 带上最近几轮对话作为上下文。
    public var historyTurns: Int = 10
    public var timeoutSeconds: Int = 180
    /// 不带斜杠的普通消息直接交给大模型回答。
    public var answersPlainText: Bool = true

    public init() {}

    enum CodingKeys: String, CodingKey {
        case enabled, provider, baseURL, model, systemPrompt, maxTokens, historyTurns, timeoutSeconds, answersPlainText
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LLMConfiguration()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        provider = try c.decodeIfPresent(LLMProvider.self, forKey: .provider) ?? d.provider
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? d.baseURL
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        systemPrompt = try c.decodeIfPresent(String.self, forKey: .systemPrompt) ?? d.systemPrompt
        maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens) ?? d.maxTokens
        historyTurns = try c.decodeIfPresent(Int.self, forKey: .historyTurns) ?? d.historyTurns
        timeoutSeconds = try c.decodeIfPresent(Int.self, forKey: .timeoutSeconds) ?? d.timeoutSeconds
        answersPlainText = try c.decodeIfPresent(Bool.self, forKey: .answersPlainText) ?? d.answersPlainText
    }
}

public struct APIConfiguration: Codable, Equatable, Sendable {
    /// 接口默认关闭，在 app 里打开。
    public var enabled: Bool = false
    public var port: Int = 8765
    /// false 时只有这台 Mac 自己能访问，true 时同一局域网里的设备也能访问。
    public var allowsLAN: Bool = true
    /// false 时只能发给白名单里的联系人。
    public var allowsAnyRecipient: Bool = false
    /// webhook 地址和没写收件人的请求发给谁。
    public var defaultRecipient: String = ""
    public var requestsPerMinute: Int = 60

    public init() {}

    enum CodingKeys: String, CodingKey {
        case enabled, port, allowsLAN, allowsAnyRecipient, defaultRecipient, requestsPerMinute
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = APIConfiguration()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? d.port
        allowsLAN = try c.decodeIfPresent(Bool.self, forKey: .allowsLAN) ?? d.allowsLAN
        allowsAnyRecipient = try c.decodeIfPresent(Bool.self, forKey: .allowsAnyRecipient) ?? d.allowsAnyRecipient
        defaultRecipient = try c.decodeIfPresent(String.self, forKey: .defaultRecipient) ?? d.defaultRecipient
        requestsPerMinute = try c.decodeIfPresent(Int.self, forKey: .requestsPerMinute) ?? d.requestsPerMinute
    }
}

public struct AgentConfiguration: Codable, Equatable, Sendable {
    /// 总开关：关闭后不处理任何收到的消息，也不跑定时任务。
    public var remoteControlEnabled: Bool = true
    public var contacts: [Contact] = []
    public var shell = ShellConfiguration()
    public var llm = LLMConfiguration()
    public var api = APIConfiguration()
    public var pollIntervalSeconds: Double = 1.5
    /// 比这更早的消息不执行，避免 Mac 睡醒后补跑几小时前的命令。
    public var maxMessageAgeSeconds: Int = 600
    /// 单条回复最多多少字，超出的部分用 /more 继续看。
    public var maxReplyCharacters: Int = 1500
    public var commandsPerMinute: Int = 30
    public var preventsSleep: Bool = true
    public var opensMessagesAtLaunch: Bool = true
    /// 历史保留多少天，0 表示一直保留。
    public var historyRetentionDays: Int = 90

    public init() {}

    enum CodingKeys: String, CodingKey {
        case remoteControlEnabled, contacts, shell, llm, api, pollIntervalSeconds, maxMessageAgeSeconds
        case maxReplyCharacters, commandsPerMinute, preventsSleep, opensMessagesAtLaunch, historyRetentionDays
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AgentConfiguration()
        remoteControlEnabled = try c.decodeIfPresent(Bool.self, forKey: .remoteControlEnabled) ?? d.remoteControlEnabled
        contacts = try c.decodeIfPresent([Contact].self, forKey: .contacts) ?? d.contacts
        shell = try c.decodeIfPresent(ShellConfiguration.self, forKey: .shell) ?? d.shell
        llm = try c.decodeIfPresent(LLMConfiguration.self, forKey: .llm) ?? d.llm
        api = try c.decodeIfPresent(APIConfiguration.self, forKey: .api) ?? d.api
        pollIntervalSeconds = try c.decodeIfPresent(Double.self, forKey: .pollIntervalSeconds) ?? d.pollIntervalSeconds
        maxMessageAgeSeconds = try c.decodeIfPresent(Int.self, forKey: .maxMessageAgeSeconds) ?? d.maxMessageAgeSeconds
        maxReplyCharacters = try c.decodeIfPresent(Int.self, forKey: .maxReplyCharacters) ?? d.maxReplyCharacters
        commandsPerMinute = try c.decodeIfPresent(Int.self, forKey: .commandsPerMinute) ?? d.commandsPerMinute
        preventsSleep = try c.decodeIfPresent(Bool.self, forKey: .preventsSleep) ?? d.preventsSleep
        opensMessagesAtLaunch = try c.decodeIfPresent(Bool.self, forKey: .opensMessagesAtLaunch) ?? d.opensMessagesAtLaunch
        historyRetentionDays = try c.decodeIfPresent(Int.self, forKey: .historyRetentionDays) ?? d.historyRetentionDays
    }

    /// 按发件地址找联系人，必须和白名单里的地址完全一致。
    public func contact(for rawHandle: String) -> Contact? {
        guard let handle = HandleNormalizer.normalize(rawHandle) else { return nil }
        return contacts.first { HandleNormalizer.normalize($0.handle) == handle }
    }
}
