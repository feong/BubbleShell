import Foundation

/// 局域网接口的全部规则：谁能调用、能发给谁、返回什么。
public actor APIRouter {
    private struct MessageBody: Decodable {
        var to: String?
        var text: String?
    }

    struct SendResult: Codable, Equatable {
        var ok: Bool
        var status: String
        var to: String
        var detail: String?
    }

    struct ErrorBody: Codable, Equatable {
        var ok = false
        var error: String
    }

    private struct Health: Codable {
        var ok = true
        var name = "BubbleShell"
    }

    public static let maxTextCharacters = 5000

    private var configuration: AgentConfiguration
    private let secrets: SecretStoring
    private let gateway: MessageGateway
    private let history: HistoryStore
    private var limiter = RateLimiter()

    public init(configuration: AgentConfiguration, secrets: SecretStoring, gateway: MessageGateway, history: HistoryStore) {
        self.configuration = configuration
        self.secrets = secrets
        self.gateway = gateway
        self.history = history
    }

    public func update(_ configuration: AgentConfiguration) { self.configuration = configuration }

    /// remote 是来访地址的文字形式，用来限速和记录。
    public func respond(to request: HTTPRequest, remote: String, now: Date = Date()) async -> HTTPResponse {
        if request.path == "/v1/health" {
            guard request.method == "GET" else { return Self.error(405, "这个地址只接受 GET", headers: ["Allow": "GET"]) }
            return .json(200, Health())
        }

        let isWebhook = request.path == "/hook" || request.path.hasPrefix("/hook/")
        guard isWebhook || request.path == "/v1/messages" else { return Self.error(404, "没有这个地址") }

        // 猜令牌也算次数，猜错太多次就先挡住。
        guard limiter.allow("remote:\(remote)", limit: max(1, configuration.api.requestsPerMinute), now: now) else {
            return Self.error(429, "请求太频繁，请过一分钟再试", headers: ["Retry-After": "60"])
        }
        guard isAuthorized(request, isWebhook: isWebhook) else {
            await history.record(.blocked, peer: remote, "接口令牌不对：\(isWebhook ? "/hook" : request.path)")
            return Self.error(401, "令牌不对", headers: ["WWW-Authenticate": "Bearer"])
        }
        guard request.method == "POST" else { return Self.error(405, "这个地址只接受 POST", headers: ["Allow": "POST"]) }

        return isWebhook ? await webhook(request, remote: remote) : await message(request, remote: remote)
    }

    /// /v1/messages 用请求头里的令牌；webhook 的令牌写在地址里，给不能自定义请求头的应用用。
    private func isAuthorized(_ request: HTTPRequest, isWebhook: Bool) -> Bool {
        let header = request.headers["authorization"] ?? ""
        let bearer = header.lowercased().hasPrefix("bearer ")
            ? String(header.dropFirst(7)).trimmingCharacters(in: .whitespaces) : ""
        if !isWebhook {
            return TokenGenerator.matches(bearer, secrets.secret(for: .apiToken) ?? "")
        }
        let fromPath = request.path.hasPrefix("/hook/") ? String(request.path.dropFirst("/hook/".count)) : bearer
        return TokenGenerator.matches(fromPath, secrets.secret(for: .webhookToken) ?? "")
    }

    private func message(_ request: HTTPRequest, remote: String) async -> HTTPResponse {
        guard let body = try? JSONDecoder().decode(MessageBody.self, from: request.body) else {
            return Self.error(400, "内容要是 JSON，例如 {\"to\": \"+8613800138000\", \"text\": \"你好\"}")
        }
        let to = body.to?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return await deliver(body.text ?? "", to: to.isEmpty ? configuration.api.defaultRecipient : to, remote: remote)
    }

    /// webhook 只能发给默认收件人，请求里写了别的收件人也不理会。
    private func webhook(_ request: HTTPRequest, remote: String) async -> HTTPResponse {
        guard let text = WebhookBody.text(from: request) else {
            return Self.error(400, "没找到要发的文字。可以发纯文本，或带 text、message、content、title、body 字段的 JSON 或表单")
        }
        return await deliver(text, to: configuration.api.defaultRecipient, remote: remote)
    }

    private func deliver(_ rawText: String, to rawRecipient: String, remote: String) async -> HTTPResponse {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return Self.error(400, "text 不能为空") }
        guard text.count <= Self.maxTextCharacters else {
            return Self.error(413, "文字太长，最多 \(Self.maxTextCharacters) 字")
        }
        guard !rawRecipient.isEmpty else { return Self.error(400, "没写收件人，app 里也没设默认收件人") }
        guard let recipient = HandleNormalizer.normalize(rawRecipient) else {
            return Self.error(400, "收件人格式不对，手机号要带国家码，例如 +8613800138000")
        }
        guard configuration.api.allowsAnyRecipient || configuration.contact(for: recipient) != nil else {
            await history.record(.blocked, peer: remote, "接口想发给不在白名单里的 \(recipient)", detail: text)
            return Self.error(403, "收件人不在白名单里")
        }

        let receipt = await gateway.send(OutgoingMessage(recipient: recipient, text: text))
        let name = configuration.contact(for: recipient)?.name ?? recipient
        await history.record(
            .api, peer: remote, text, detail: "发给 \(name)。" + (receipt.detail ?? ""),
            outcome: receipt.status == .failed ? .failed : (receipt.status == .unconfirmed ? .noted : .success)
        )
        let result = SendResult(
            ok: receipt.status != .failed, status: receipt.status.rawValue, to: recipient, detail: receipt.detail
        )
        switch receipt.status {
        case .delivered, .sent: return .json(200, result)
        case .unconfirmed: return .json(202, result)
        case .failed: return .json(502, result)
        }
    }

    private static func error(_ status: Int, _ message: String, headers: [String: String] = [:]) -> HTTPResponse {
        .json(status, ErrorBody(error: message), headers: headers)
    }
}

/// 从各种应用的 webhook 里找出要发的文字。
public enum WebhookBody {
    static let titleFields = ["title", "subject"]
    static let textFields = ["text", "message", "msg", "content", "body", "description"]

    public static func text(from request: HTTPRequest) -> String? {
        let type = request.headers["content-type"]?.lowercased() ?? ""
        // 先按 JSON 试：很多工具发 JSON 时忘了写类型，curl -d 默认还会标成表单。
        if let object = try? JSONSerialization.jsonObject(with: request.body, options: [.fragmentsAllowed]) {
            if let fields = object as? [String: Any] {
                return compose(Dictionary(fields.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first }))
            }
            if let text = object as? String { return nonEmpty(text) }
        }
        guard !type.contains("json"), let body = String(data: request.body, encoding: .utf8) else { return nil }
        if type.contains("application/x-www-form-urlencoded"), body.contains("=") { return compose(formFields(body)) }
        return nonEmpty(body)
    }

    /// 自己拆表单：系统的 URLComponents 遇到写坏的百分号编码会直接让程序崩溃。
    private static func formFields(_ body: String) -> [String: Any] {
        func decode(_ part: Substring) -> String {
            let spaced = part.replacingOccurrences(of: "+", with: " ")
            return spaced.removingPercentEncoding ?? spaced
        }
        var fields: [String: Any] = [:]
        for pair in body.split(separator: "&") {
            let sides = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard sides.count == 2 else { continue }
            fields[decode(sides[0]).lowercased()] = decode(sides[1])
        }
        return fields
    }

    private static func compose(_ fields: [String: Any]) -> String? {
        let title = titleFields.lazy.compactMap { (fields[$0] as? String).flatMap(nonEmpty) }.first
        let text = textFields.lazy.compactMap { (fields[$0] as? String).flatMap(nonEmpty) }.first
        let parts = [title, text].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    private static func nonEmpty(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
