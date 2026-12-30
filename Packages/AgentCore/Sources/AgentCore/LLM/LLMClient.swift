import Foundation

public struct ChatTurn: Equatable, Sendable {
    public enum Role: String, Sendable { case user, assistant }
    public var role: Role
    public var text: String

    public init(role: Role, text: String) {
        self.role = role
        self.text = text
    }
}

public enum LLMError: LocalizedError, Equatable {
    case notConfigured(String)
    case badURL(String)
    case http(status: Int, message: String)
    case refused
    case emptyAnswer
    case unexpectedResponse

    public var errorDescription: String? {
        switch self {
        case .notConfigured(let what): return "大模型还没设置好：\(what)。"
        case .badURL(let url): return "大模型的接口地址不对：\(url)"
        case .http(let status, let message): return "大模型接口返回错误 \(status)：\(message)"
        case .refused: return "模型拒绝回答这个问题。"
        case .emptyAnswer: return "模型没有给出文字回答。"
        case .unexpectedResponse: return "看不懂大模型接口返回的内容，请检查接口类型和地址。"
        }
    }
}

public protocol LLMClient: Sendable {
    func answer(system: String, turns: [ChatTurn]) async throws -> String
}

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (data: Data, status: Int)
}

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    public func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

public enum LLMClientFactory {
    /// 设置不完整时抛出错误，说明缺什么。
    public static func make(
        configuration: LLMConfiguration, apiKey: String?, transport: HTTPTransport = URLSessionTransport()
    ) throws -> LLMClient {
        guard configuration.enabled else { throw LLMError.notConfigured("在 app 的“大模型”页打开它") }
        let model = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { throw LLMError.notConfigured("还没填模型名") }
        let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch configuration.provider {
        case .openAICompatible:
            // 本地的 Ollama、LM Studio 不需要密钥，所以这里不强制。
            return OpenAICompatibleClient(configuration: configuration, model: model, apiKey: key, transport: transport)
        case .anthropic:
            guard !key.isEmpty else { throw LLMError.notConfigured("还没填 API 密钥") }
            return AnthropicClient(configuration: configuration, model: model, apiKey: key, transport: transport)
        }
    }
}

enum LLMHTTP {
    static func endpoint(_ base: String, _ path: String) throws -> URL {
        var trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        // 有人会直接填完整地址，那就按填的用。
        let full = trimmed.hasSuffix(path) ? trimmed : trimmed + path
        guard let url = URL(string: full), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host != nil
        else { throw LLMError.badURL(base) }
        return url
    }

    static func post<Body: Encodable, Response: Decodable>(
        _ url: URL, body: Body, headers: [String: String], timeout: Int, transport: HTTPTransport, as type: Response.Type
    ) async throws -> Response {
        var request = URLRequest(url: url, timeoutInterval: TimeInterval(timeout))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = try JSONEncoder().encode(body)

        let (data, status) = try await transport.send(request)
        guard (200..<300).contains(status) else {
            throw LLMError.http(status: status, message: errorMessage(in: data))
        }
        guard let decoded = try? JSONDecoder().decode(type, from: data) else { throw LLMError.unexpectedResponse }
        return decoded
    }

    /// 两类接口的错误都长这样：{"error": {"message": "..."}}，也有直接给字符串的。
    static func errorMessage(in data: Data) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = object["error"] as? [String: Any], let message = error["message"] as? String { return message }
            if let message = object["error"] as? String { return message }
            if let message = object["message"] as? String { return message }
        }
        return String(decoding: data.prefix(200), as: UTF8.self)
    }
}

/// POST {base}/chat/completions
struct OpenAICompatibleClient: LLMClient {
    let configuration: LLMConfiguration
    let model: String
    let apiKey: String
    let transport: HTTPTransport

    private struct Request: Encodable {
        struct Message: Encodable {
            var role: String
            var content: String
        }
        var model: String
        var messages: [Message]
        var stream = false
    }

    private struct Response: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                var content: String?
                var refusal: String?
            }
            var message: Message
        }
        var choices: [Choice]
    }

    func answer(system: String, turns: [ChatTurn]) async throws -> String {
        var messages: [Request.Message] = []
        if !system.isEmpty { messages.append(.init(role: "system", content: system)) }
        messages += turns.map { .init(role: $0.role.rawValue, content: $0.text) }

        // 不传输出长度上限：各家对这个字段的叫法不同，传错会直接报错。
        let response = try await LLMHTTP.post(
            LLMHTTP.endpoint(configuration.baseURL, "/chat/completions"),
            body: Request(model: model, messages: messages),
            headers: apiKey.isEmpty ? [:] : ["Authorization": "Bearer \(apiKey)"],
            timeout: configuration.timeoutSeconds,
            transport: transport,
            as: Response.self
        )
        guard let message = response.choices.first?.message else { throw LLMError.unexpectedResponse }
        if let refusal = message.refusal, !refusal.isEmpty { throw LLMError.refused }
        let text = Self.withoutThinking(message.content ?? "")
        guard !text.isEmpty else { throw LLMError.emptyAnswer }
        return text
    }

    /// 有些本地推理模型把思考过程写在 <think> 里一起返回，发到手机上没有用。
    static func withoutThinking(_ text: String) -> String {
        text.replacingOccurrences(of: "(?s)^\\s*<think>.*?</think>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// POST {base}/v1/messages
struct AnthropicClient: LLMClient {
    let configuration: LLMConfiguration
    let model: String
    let apiKey: String
    let transport: HTTPTransport

    private struct Request: Encodable {
        struct Message: Encodable {
            var role: String
            var content: String
        }
        var model: String
        var maxTokens: Int
        var system: String?
        var messages: [Message]

        enum CodingKeys: String, CodingKey {
            case model, system, messages
            case maxTokens = "max_tokens"
        }
    }

    private struct Response: Decodable {
        struct Block: Decodable {
            var type: String
            var text: String?
        }
        var content: [Block]
        var stopReason: String?

        enum CodingKeys: String, CodingKey {
            case content
            case stopReason = "stop_reason"
        }
    }

    func answer(system: String, turns: [ChatTurn]) async throws -> String {
        let response = try await LLMHTTP.post(
            LLMHTTP.endpoint(configuration.baseURL, "/v1/messages"),
            body: Request(
                model: model,
                maxTokens: max(1, configuration.maxTokens),
                system: system.isEmpty ? nil : system,
                messages: turns.map { .init(role: $0.role.rawValue, content: $0.text) }
            ),
            headers: ["x-api-key": apiKey, "anthropic-version": "2026-10-21"],
            timeout: configuration.timeoutSeconds,
            transport: transport,
            as: Response.self
        )
        if response.stopReason == "refusal" { throw LLMError.refused }
        // 回答里可能有思考等其他类型的块，只取文字。
        let text = response.content.filter { $0.type == "text" }.compactMap(\.text).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw LLMError.emptyAnswer }
        return response.stopReason == "max_tokens" ? text + "\n…（到了长度上限，回答没写完）" : text
    }
}
