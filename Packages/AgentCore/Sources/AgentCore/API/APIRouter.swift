import Foundation

/// 局域网接口的全部规则：谁能调用、能发给谁、能运行什么、返回什么。
public actor APIRouter {
    /// 谁在调用：哪个客户端，从哪个地址来。
    private struct Caller {
        var name: String
        var address: String

        /// 记在历史和最近的调用里。
        var title: String { "\(name) · \(address)" }
    }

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

    private struct RunBody: Decodable {
        /// 家里的自动化里，参数常常写成数字。
        struct Argument: Decodable {
            var text: String

            init(from decoder: Decoder) throws {
                let value = try decoder.singleValueContainer()
                if let text = try? value.decode(String.self) {
                    self.text = text
                } else if let whole = try? value.decode(Int.self) {
                    text = String(whole)
                } else {
                    text = String(try value.decode(Double.self))
                }
            }
        }

        var script: String?
        var arguments: [Argument]?
        var isAsync: Bool?

        enum CodingKeys: String, CodingKey { case script, arguments, isAsync = "async" }
    }

    struct RunResult: Codable, Equatable {
        var ok: Bool
        /// 在历史里的编号。
        var runId: Int64?
        var script: String
        /// 和历史里的一样：waiting、running、success、failed、stopped。
        var status: String
        /// 运行过才有。
        var exitCode: Int32?
        var output: String?
        var errorOutput: String?
        /// 没能运行的原因。
        var error: String?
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
    /// 要结果的最多等这么久。没跑完的不会停，接着在后台跑。
    public static let maximumWait: TimeInterval = 60

    private var settings: AppSettings
    private let secrets: SecretStoring
    private let clients: APIClients
    private let messenger: Messenger
    private let history: HistoryStore
    private let library: ScriptLibrary
    private let runs: RunCenter
    private let maximumWait: TimeInterval
    private var limiter = RateLimiter()

    public init(settings: AppSettings, secrets: SecretStoring, core: BubbleCore, maximumWait: TimeInterval = APIRouter.maximumWait) {
        self.settings = settings
        self.secrets = secrets
        clients = APIClients(store: secrets)
        self.maximumWait = maximumWait
        messenger = core.messenger
        history = core.history
        library = core.library
        runs = core.runs
    }

    public func update(_ settings: AppSettings) { self.settings = settings }

    /// remote 是来访地址的文字形式，用来限速和记录。
    public func respond(to request: HTTPRequest, remote: String, now: Date = Date()) async -> HTTPResponse {
        if request.path == "/v1/health" {
            guard request.method == "GET" else { return Self.error(405, "这个地址只接受 GET", headers: ["Allow": "GET"]) }
            return .json(200, Health())
        }

        let isWebhook = request.path == "/hook" || request.path.hasPrefix("/hook/")
        guard isWebhook || ["/v1/messages", "/v1/run"].contains(request.path) else { return Self.error(404, "没有这个地址") }

        // 猜令牌也算次数，猜错太多次就先挡住。
        guard limiter.allow("remote:\(remote)", limit: max(1, settings.api.requestsPerMinute), now: now) else {
            return Self.error(429, "请求太频繁，请过一分钟再试", headers: ["Retry-After": "60"])
        }
        guard let name = callerName(of: request, isWebhook: isWebhook) else {
            await history.log(.blocked, "接口令牌不对：\(isWebhook ? "/hook" : request.path)", person: remote)
            return Self.error(401, "令牌不对", headers: ["WWW-Authenticate": "Bearer"])
        }
        guard request.method == "POST" else { return Self.error(405, "这个地址只接受 POST", headers: ["Allow": "POST"]) }

        let caller = Caller(name: name, address: remote)
        if isWebhook { return await webhook(request, from: caller) }
        return request.path == "/v1/run" ? await run(request, from: caller) : await message(request, from: caller)
    }

    /// /v1/messages 和 /v1/run 用请求头里的令牌，每个客户端一个；webhook 的令牌写在地址里，给不能自定义请求头的应用用，只有一个。
    /// 令牌不对时是 nil。
    private func callerName(of request: HTTPRequest, isWebhook: Bool) -> String? {
        let header = request.headers["authorization"] ?? ""
        let bearer = header.lowercased().hasPrefix("bearer ")
            ? String(header.dropFirst(7)).trimmingCharacters(in: .whitespaces) : ""
        if !isWebhook { return clients.client(with: bearer)?.name }
        let fromPath = request.path.hasPrefix("/hook/") ? String(request.path.dropFirst("/hook/".count)) : bearer
        return TokenGenerator.matches(fromPath, secrets.secret(for: .webhookToken) ?? "") ? "Webhook" : nil
    }

    private func message(_ request: HTTPRequest, from caller: Caller) async -> HTTPResponse {
        guard let body = try? JSONDecoder().decode(MessageBody.self, from: request.body) else {
            return Self.error(400, "内容要是 JSON，例如 {\"to\": \"+8613800138000\", \"text\": \"你好\"}")
        }
        let to = body.to?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return await deliver(body.text ?? "", to: to.isEmpty ? settings.api.defaultRecipient : to, from: caller)
    }

    /// webhook 只能发给默认收件人，请求里写了别的收件人也不理会。
    private func webhook(_ request: HTTPRequest, from caller: Caller) async -> HTTPResponse {
        guard let text = WebhookBody.text(from: request) else {
            return Self.error(400, "没找到要发的文字。可以发纯文本，或带 text、message、content、title、body 字段的 JSON 或表单")
        }
        return await deliver(text, to: settings.api.defaultRecipient, from: caller)
    }

    private func deliver(_ rawText: String, to rawRecipient: String, from caller: Caller) async -> HTTPResponse {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return Self.error(400, "text 不能为空") }
        guard text.count <= Self.maxTextCharacters else {
            return Self.error(413, "文字太长，最多 \(Self.maxTextCharacters) 字")
        }
        guard !rawRecipient.isEmpty else { return Self.error(400, "没写收件人，app 里也没设默认收件人") }
        guard let recipient = HandleNormalizer.normalize(rawRecipient) else {
            return Self.error(400, "收件人格式不对，手机号要带国家码，例如 +8613800138000")
        }
        guard settings.api.allowsAnyRecipient || settings.contact(for: recipient) != nil else {
            await history.log(.blocked, "接口想发给不在白名单里的 \(recipient)：\(text)", person: caller.title)
            return Self.error(403, "收件人不在白名单里")
        }

        let receipt = await messenger.send(text, to: recipient, because: .unprompted(script: nil), via: "局域网接口 · \(caller.name)")
        let name = settings.contact(for: recipient)?.name ?? recipient
        let note: String
        switch receipt.status {
        case .muted: note = "免打扰，没有"
        case .failed: note = "没发出去，\(receipt.detail ?? "")。"
        case .delivered, .sent, .unconfirmed: note = ""
        }
        await history.log(.api, "\(note)发给 \(name)：\(text)", person: caller.title)
        let result = SendResult(
            ok: receipt.status != .failed, status: receipt.status.rawValue, to: recipient, detail: receipt.detail
        )
        switch receipt.status {
        case .delivered, .sent: return .json(200, result)
        case .unconfirmed, .muted: return .json(202, result)
        case .failed: return .json(502, result)
        }
    }

    // MARK: 运行脚本

    /// 只运行列表里的、你在它的页面上打开了开关的脚本。输出只还给对方，不发 iMessage。
    private func run(_ request: HTTPRequest, from caller: Caller) async -> HTTPResponse {
        guard let body = try? JSONDecoder().decode(RunBody.self, from: request.body) else {
            return Self.error(400, "内容要是 JSON，例如 {\"script\": \"电视.py\", \"arguments\": [\"watch\"], \"async\": true}")
        }
        let wanted = body.script?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !wanted.isEmpty else { return Self.error(400, "没写要运行哪个脚本，script 填文件名") }
        let arguments = (body.arguments ?? []).map(\.text)
        guard !arguments.contains(where: { $0.contains("\0") }) else { return Self.error(400, "arguments 里有不是文字的内容") }

        let script: String
        do { script = try library.find(wanted, orCommandIn: settings).fileName } catch ScriptError.notFound(_) {
            return Self.error(404, "没有叫“\(wanted.prefix(100))”的脚本，也没有脚本声明这个命令")
        } catch {
            return Self.error(400, error.localizedDescription)
        }
        // 只为了在“最近的调用”里认得出来，完整的参数在历史里。
        let call = String(([script] + arguments.map(ShellText.quote)).joined(separator: " ").prefix(500))
        let options = settings[script: script]
        let reason: String? = options.allowsAPI ? (options.isEnabled ? nil : "已经关掉了") : "没有打开“允许外部接口触发”"
        if let reason {
            await history.log(.api, "没有运行 \(call)，它\(reason)", person: caller.title)
            return Self.error(403, "“\(script)”\(reason)，请在 BubbleShell 里这个脚本的页面上打开")
        }

        var wantedRun = RunCenter.Request(script: script, arguments: arguments, origin: .api)
        wantedRun.caller = caller.title
        switch await runs.start(wantedRun, waiting: body.isAsync ?? true ? 0 : maximumWait) {
        case .going(let run, let isWaiting):
            await history.log(.api, "运行 \(call)", person: caller.title)
            let status: RunRecord.Outcome = isWaiting ? .waiting : .running
            return .json(202, RunResult(ok: true, runId: run, script: script, status: status.rawValue))
        case .finished(let report):
            var result = RunResult(
                ok: report.outcome == .success, runId: report.run, script: script, status: report.outcome.rawValue, exitCode: report.exitCode
            )
            guard report.exitCode != nil else {
                await history.log(.api, "没能运行 \(call)：\(report.text)", person: caller.title)
                result.error = report.text
                return .json(409, result)
            }
            await history.log(.api, "运行 \(call)", person: caller.title)
            result.output = report.output
            if !report.errorOutput.isEmpty { result.errorOutput = report.errorOutput }
            return .json(200, result)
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
