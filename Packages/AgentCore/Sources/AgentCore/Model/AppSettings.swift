import Foundation

/// 全部设置，存在 settings.json 里，只能在这台 Mac 上改。密钥和令牌不在这里，在钥匙串里。
public struct AppSettings: Codable, Equatable, Sendable {
    public var general = GeneralSettings()
    public var messaging = MessagingSettings()
    /// 白名单。只有这里的人能触发脚本，脚本也只能给这里的人发消息。
    public var contacts: [Contact] = []
    public var llm = LLMSettings()
    public var api = APISettings()
    public var agent = AgentSettings()
    /// 按脚本文件名存，没有的就是默认设置。
    public var scripts: [String: ScriptSettings] = [:]
    public var panel: [PanelItem] = []
    /// 几个脚本共用的变量。
    public var variables: [SharedVariable] = []
    /// 每条命令排着哪些脚本，先用上的在前，只有第一个响应。见 CommandTable。
    public var commandOrder: [String: [String]] = [:]

    public init() {}

    enum CodingKeys: String, CodingKey { case general, messaging, contacts, llm, api, agent, scripts, panel, variables, commandOrder }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        general = try c.value(.general, or: general)
        messaging = try c.value(.messaging, or: messaging)
        contacts = try c.value(.contacts, or: contacts)
        llm = try c.value(.llm, or: llm)
        api = try c.value(.api, or: api)
        agent = try c.value(.agent, or: agent)
        scripts = try c.value(.scripts, or: scripts)
        panel = try c.value(.panel, or: panel)
        variables = try c.value(.variables, or: variables)
        commandOrder = try c.value(.commandOrder, or: commandOrder)
    }

    // MARK: 联系人

    public func contact(for handle: String) -> Contact? {
        guard let normalized = HandleNormalizer.normalize(handle) else { return nil }
        return contacts.first { $0.handle == normalized }
    }

    /// 按称呼或地址找人，bubble send --to 用。
    public func contact(named text: String) -> Contact? {
        contacts.first { $0.name.caseInsensitiveCompare(text) == .orderedSame } ?? contact(for: text)
    }

    /// 你自己。脚本没指定发给谁、要问谁时，就是他。
    public var owner: Contact? { contacts.first(where: \.isOwner) }

    // MARK: 脚本

    public subscript(script name: String) -> ScriptSettings {
        get { scripts[name] ?? ScriptSettings() }
        set { scripts[name] = newValue == ScriptSettings() ? nil : newValue }
    }

    /// 在面板上，而且没有隐藏。
    public func isShownOnPanel(_ script: String) -> Bool { panel.contains { $0.script == script && !$0.isHidden } }

    /// 脚本第一次输出卡片时放上去，排在最后。隐藏过的还隐藏着。
    public mutating func addToPanel(_ script: String) {
        if !panel.contains(where: { $0.script == script }) { panel.append(PanelItem(script: script)) }
    }

    /// 隐藏一张卡片，或者放回来。位置不变。
    public mutating func setHidden(_ script: String, _ isHidden: Bool) {
        if let index = panel.firstIndex(where: { $0.script == script }) { panel[index].isHidden = isHidden }
    }

    /// 脚本删掉以后，它的设置和卡片也不留。以后有同名的脚本，不会莫名其妙自己运行起来。
    public mutating func forget(_ script: String) {
        scripts[script] = nil
        panel.removeAll { $0.script == script }
        commandOrder = commandOrder.mapValues { $0.filter { $0 != script } }.filter { !$0.value.isEmpty }
    }

    public mutating func rename(_ script: String, to name: String) {
        scripts[name] = scripts.removeValue(forKey: script)
        for index in panel.indices where panel[index].script == script { panel[index].script = name }
        // 换个名字不算后来的，占着的命令还是它的。
        commandOrder = commandOrder.mapValues { $0.map { $0 == script ? name : $0 } }
    }

    /// 移除一个人时，把他从所有脚本的名单里也去掉。
    public mutating func remove(_ contact: Contact) {
        contacts.removeAll { $0.id == contact.id }
        for name in scripts.keys { scripts[name]?.message?.allowed.remove(contact.id) }
        if api.defaultRecipient == contact.handle { api.defaultRecipient = "" }
    }
}

/// 白名单里的一个人。能触发哪些脚本，记在各个脚本的设置里。
public struct Contact: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// 规范化后的地址：带国家码的手机号（+8613800138000）或小写邮箱。
    public var handle: String
    /// 是不是你自己。最多一个人是。
    public var isOwner: Bool

    public init(id: UUID = UUID(), name: String, handle: String, isOwner: Bool = false) {
        self.id = id
        self.name = name
        self.handle = handle
        self.isOwner = isOwner
    }
}

public struct GeneralSettings: Codable, Equatable, Sendable {
    /// 关掉后所有定时都不运行。
    public var runsSchedules = true
    /// 防止 Mac 因为空闲而睡眠，不然睡着时到点的定时会错过。
    public var preventsSleep = false
    /// 空字符串表示用户主目录。
    public var workingDirectory = ""
    /// 脚本最长运行多少秒，0 表示不限。
    public var timeoutSeconds = 600
    public var maximumRuns = 6
    /// 问了多少分钟没人回答就算取消。
    public var questionTimeoutMinutes = 30
    /// 历史保留多少天，0 表示一直保留。
    public var historyDays = 90

    public init() {}

    enum CodingKeys: String, CodingKey {
        case runsSchedules, preventsSleep, workingDirectory, timeoutSeconds, maximumRuns, questionTimeoutMinutes, historyDays
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        runsSchedules = try c.value(.runsSchedules, or: runsSchedules)
        preventsSleep = try c.value(.preventsSleep, or: preventsSleep)
        workingDirectory = try c.value(.workingDirectory, or: workingDirectory)
        timeoutSeconds = try c.value(.timeoutSeconds, or: timeoutSeconds)
        maximumRuns = try c.value(.maximumRuns, or: maximumRuns)
        questionTimeoutMinutes = try c.value(.questionTimeoutMinutes, or: questionTimeoutMinutes)
        historyDays = try c.value(.historyDays, or: historyDays)
    }
}

public struct MessagingSettings: Codable, Equatable, Sendable {
    /// 收 iMessage 要读"信息"的数据库，需要系统授权，所以默认关着，用到时才打开。
    public var isReceiving = false
    public var opensMessagesAtLaunch = true
    /// 比这更早的消息不处理，避免 Mac 睡醒后补跑几小时前的命令。
    public var maximumAgeSeconds = 600
    /// 每个人每分钟最多处理多少条。
    public var messagesPerMinute = 30
    /// 单条回复最多多少字，超出的部分回复"更多"接着看。
    public var maximumReplyLength = 1500
    /// iPhone 键盘会把 " 换成 “”、把 -- 换成 —，交给脚本前换回来。
    public var restoresPunctuation = true

    public init() {}

    enum CodingKeys: String, CodingKey {
        case isReceiving, opensMessagesAtLaunch, maximumAgeSeconds, messagesPerMinute, maximumReplyLength, restoresPunctuation
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isReceiving = try c.value(.isReceiving, or: isReceiving)
        opensMessagesAtLaunch = try c.value(.opensMessagesAtLaunch, or: opensMessagesAtLaunch)
        maximumAgeSeconds = try c.value(.maximumAgeSeconds, or: maximumAgeSeconds)
        messagesPerMinute = try c.value(.messagesPerMinute, or: messagesPerMinute)
        maximumReplyLength = try c.value(.maximumReplyLength, or: maximumReplyLength)
        restoresPunctuation = try c.value(.restoresPunctuation, or: restoresPunctuation)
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

public struct LLMSettings: Codable, Equatable, Sendable {
    public var isEnabled = false
    public var provider = LLMProvider.openAICompatible
    public var baseURL = LLMProvider.openAICompatible.defaultBaseURL
    /// 模型名没有默认值，由用户填写。
    public var model = ""
    public var systemPrompt = "回答简短直接，用纯文本，不要用 Markdown。"
    public var maxTokens = 4096
    /// bubble ai --chat 带上最近几轮对话。
    public var historyTurns = 10
    public var timeoutSeconds = 180

    public init() {}

    enum CodingKeys: String, CodingKey { case isEnabled, provider, baseURL, model, systemPrompt, maxTokens, historyTurns, timeoutSeconds }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.value(.isEnabled, or: isEnabled)
        provider = try c.value(.provider, or: provider)
        baseURL = try c.value(.baseURL, or: baseURL)
        model = try c.value(.model, or: model)
        systemPrompt = try c.value(.systemPrompt, or: systemPrompt)
        maxTokens = try c.value(.maxTokens, or: maxTokens)
        historyTurns = try c.value(.historyTurns, or: historyTurns)
        timeoutSeconds = try c.value(.timeoutSeconds, or: timeoutSeconds)
    }
}

/// 局域网里的其他应用用来发消息、运行脚本的接口。能运行哪些脚本，在各个脚本的设置里一个一个打开。
public struct APISettings: Codable, Equatable, Sendable {
    public var isEnabled = false
    public var port = 8765
    /// false 时只有这台 Mac 自己能访问，true 时同一局域网里的设备也能访问。
    public var allowsLAN = true
    /// false 时只能发给白名单里的联系人。
    public var allowsAnyRecipient = false
    /// webhook 地址和没写收件人的请求发给谁。
    public var defaultRecipient = ""
    public var requestsPerMinute = 60

    public init() {}

    enum CodingKeys: String, CodingKey { case isEnabled, port, allowsLAN, allowsAnyRecipient, defaultRecipient, requestsPerMinute }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.value(.isEnabled, or: isEnabled)
        port = try c.value(.port, or: port)
        allowsLAN = try c.value(.allowsLAN, or: allowsLAN)
        allowsAnyRecipient = try c.value(.allowsAnyRecipient, or: allowsAnyRecipient)
        defaultRecipient = try c.value(.defaultRecipient, or: defaultRecipient)
        requestsPerMinute = try c.value(.requestsPerMinute, or: requestsPerMinute)
    }
}

/// AI 工具通过 MCP 读写和试运行脚本。
public struct AgentSettings: Codable, Equatable, Sendable {
    /// 试运行会真的执行命令，所以要用的人自己打开。
    public var isEnabled = false

    public init() {}

    enum CodingKeys: String, CodingKey { case isEnabled }

    public init(from decoder: Decoder) throws {
        isEnabled = try decoder.container(keyedBy: CodingKeys.self).value(.isEnabled, or: isEnabled)
    }
}
