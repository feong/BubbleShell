import XCTest
@testable import AgentCore

final class APITests: XCTestCase {
    private let secrets = InMemorySecretStore([.apiToken: "token-a", .webhookToken: "token-b"])
    private let sender = FakeSender()

    private func makeRouter(_ change: (inout AppSettings) -> Void = { _ in }) -> APIRouter {
        var settings = Harness.settings
        settings.api.defaultRecipient = Harness.owner.handle
        change(&settings)
        let gateway = MessageGateway(sender: sender, source: FakeMessageSource(), confirmationTimeout: 0.1, confirmationInterval: 0.02)
        let history = HistoryStore(file: nil)
        return APIRouter(
            settings: settings, secrets: secrets, messenger: Messenger(gateway: gateway, settings: settings, history: history), history: history
        )
    }

    private func post(_ path: String, _ body: String, token: String? = nil, type: String = "application/json") -> HTTPRequest {
        var headers = ["content-type": type]
        if let token { headers["authorization"] = "Bearer \(token)" }
        return HTTPRequest(method: "POST", path: path, headers: headers, body: Data(body.utf8))
    }

    func testSendsMessage() async throws {
        let response = await makeRouter().respond(
            to: post("/v1/messages", #"{"to": "+86 138 0013 8000", "text": "备份完成"}"#, token: "token-a"), remote: "192.168.1.5"
        )
        XCTAssertEqual(response.status, 200)
        let result = try JSONDecoder().decode(APIRouter.SendResult.self, from: response.body)
        XCTAssertEqual(result, .init(ok: true, status: "sent", to: Harness.owner.handle, detail: nil))
        let sent = await sender.sent
        XCTAssertEqual(sent, [OutgoingMessage(recipient: Harness.owner.handle, text: "备份完成")])
    }

    func testMessagesToMeWaitDuringQuietTime() async throws {
        let quiet = QuietMode(file: nil)
        await quiet.mute(nil, until: nil)
        var settings = Harness.settings
        settings.api.defaultRecipient = Harness.owner.handle
        let history = HistoryStore(file: nil)
        let router = APIRouter(
            settings: settings, secrets: secrets,
            messenger: Messenger(
                gateway: MessageGateway(sender: sender, source: FakeMessageSource()), settings: settings, quiet: quiet, history: history
            ),
            history: history
        )
        // 不是出错，调用的一方不用重试。
        let mine = await router.respond(to: post("/hook/token-b", #"{"text": "洗好了"}"#), remote: "10.0.0.2")
        XCTAssertEqual(mine.status, 202)
        let result = try JSONDecoder().decode(APIRouter.SendResult.self, from: mine.body)
        XCTAssertEqual(result, .init(ok: true, status: "muted", to: Harness.owner.handle, detail: nil))
        let theirs = await router.respond(
            to: post("/v1/messages", #"{"to": "xiaoming@example.com", "text": "y"}"#, token: "token-a"), remote: "10.0.0.2"
        )
        XCTAssertEqual(theirs.status, 200)
        let texts = await sender.texts
        XCTAssertEqual(texts, ["y"])
        let events = await history.events([.api])
        XCTAssertEqual(events.last?.text, "免打扰，没有发给 我：洗好了")
        let chat = await history.latestMessages().first { $0.peer == Harness.owner.peer }
        XCTAssertEqual(chat?.direction, .muted)
        XCTAssertEqual(chat?.text, "洗好了")
        XCTAssertEqual(chat?.via, "局域网接口")
        let held = await quiet.current.all?.held
        XCTAssertEqual(held, [.init(script: nil, count: 1, failures: 0)])
    }

    func testTokensAreRequiredAndNotInterchangeable() async {
        let router = makeRouter()
        let body = #"{"text": "x"}"#
        for (path, token) in [("/v1/messages", nil), ("/v1/messages", "wrong"), ("/v1/messages", "token-b"), ("/hook/token-a", nil), ("/hook/", nil), ("/hook", nil)] as [(String, String?)] {
            let response = await router.respond(to: post(path, body, token: token), remote: "10.0.0.2")
            XCTAssertEqual(response.status, 401, path)
        }
        let sent = await sender.sent
        XCTAssertTrue(sent.isEmpty)
    }

    func testEmptyStoredTokenNeverMatches() async {
        let history = HistoryStore(file: nil)
        let router = APIRouter(
            settings: Harness.settings, secrets: InMemorySecretStore(),
            messenger: Messenger(gateway: MessageGateway(sender: sender, source: FakeMessageSource()), settings: Harness.settings, history: history),
            history: history
        )
        let response = await router.respond(to: post("/v1/messages", "{}", token: ""), remote: "10.0.0.2")
        XCTAssertEqual(response.status, 401)
    }

    func testRecipientsAreLimitedToContacts() async {
        let body = #"{"to": "+8613900139000", "text": "x"}"#
        let blocked = await makeRouter().respond(to: post("/v1/messages", body, token: "token-a"), remote: "10.0.0.2")
        XCTAssertEqual(blocked.status, 403)
        let allowed = await makeRouter { $0.api.allowsAnyRecipient = true }
            .respond(to: post("/v1/messages", body, token: "token-a"), remote: "10.0.0.2")
        XCTAssertEqual(allowed.status, 200)
    }

    func testBadInput() async {
        let router = makeRouter()
        for body in ["not json", "{}", #"{"to": "13800138000", "text": "x"}"#, #"{"text": "   "}"#] {
            let response = await router.respond(to: post("/v1/messages", body, token: "token-a"), remote: "10.0.0.2")
            XCTAssertEqual(response.status, 400, body)
        }
        let wrongPath = await router.respond(to: post("/nope", "", token: "token-a"), remote: "10.0.0.2")
        XCTAssertEqual(wrongPath.status, 404)
        let wrongMethod = await router.respond(
            to: HTTPRequest(method: "GET", path: "/v1/messages", headers: ["authorization": "Bearer token-a"]), remote: "10.0.0.2"
        )
        XCTAssertEqual(wrongMethod.status, 405)
    }

    func testRateLimit() async {
        let router = makeRouter { $0.api.requestsPerMinute = 2 }
        var statuses: [Int] = []
        for _ in 0..<3 {
            statuses.append(await router.respond(to: post("/v1/messages", "{}", token: "wrong"), remote: "10.0.0.2").status)
        }
        XCTAssertEqual(statuses, [401, 401, 429])
    }

    func testWebhookBodies() {
        func text(_ body: String, _ type: String) -> String? { WebhookBody.text(from: post("/hook/x", body, type: type)) }
        XCTAssertEqual(text(#"{"title": "NAS", "message": "硬盘已满"}"#, "application/json"), "NAS\n硬盘已满")
        XCTAssertEqual(text(#"{"Text": "hi", "other": 1}"#, "application/json; charset=utf-8"), "hi")
        XCTAssertEqual(text("直接写的文字", "text/plain"), "直接写的文字")
        XCTAssertEqual(text("title=A+B&content=%E4%BD%A0%E5%A5%BD", "application/x-www-form-urlencoded"), "A B\n你好")
        XCTAssertEqual(text(#"{"text": "忘了写类型"}"#, "application/x-www-form-urlencoded"), "忘了写类型")
        XCTAssertEqual(text("只有一句话", "application/x-www-form-urlencoded"), "只有一句话")
        XCTAssertEqual(text("text=100%", "application/x-www-form-urlencoded"), "100%")
        XCTAssertEqual(text("12345", "text/plain"), "12345")
        XCTAssertNil(text(#"{"other": 1}"#, "application/json"))
        XCTAssertNil(text("broken", "application/json"))
        XCTAssertNil(text("  ", "text/plain"))
    }

    func testWebhookAlwaysGoesToTheDefaultRecipient() async {
        let response = await makeRouter().respond(
            to: post("/hook/token-b", #"{"to": "+8613900139000", "text": "x"}"#), remote: "10.0.0.2"
        )
        XCTAssertEqual(response.status, 200)
        let sent = await sender.sent
        XCTAssertEqual(sent.map(\.recipient), [Harness.owner.handle])
    }

    // MARK: 解析请求

    private func feed(_ text: String, chunk: Int) -> HTTPRequestParser.Outcome {
        var parser = HTTPRequestParser()
        var outcome = HTTPRequestParser.Outcome.needsMore(sendContinue: false)
        var data = Data(text.utf8)
        while !data.isEmpty {
            outcome = parser.consume(Data(data.prefix(chunk)))
            guard case .needsMore = outcome else { return outcome }
            data = Data(data.dropFirst(chunk))
        }
        return outcome
    }

    func testParsesRequestInAnyChunkSize() {
        let text = "POST /hook/abc?x=1%202 HTTP/1.1\r\nHost: a\r\nContent-Length: 6\r\n\r\n你好"
        for chunk in [1, 3, 1000] {
            guard case .request(let request) = feed(text, chunk: chunk) else { return XCTFail("没解析出来") }
            XCTAssertEqual(request.method, "POST")
            XCTAssertEqual(request.path, "/hook/abc")
            XCTAssertEqual(request.query, ["x": "1 2"])
            XCTAssertEqual(String(decoding: request.body, as: UTF8.self), "你好")
        }
    }

    func testRejectsBadRequests() {
        func status(_ text: String) -> Int? {
            if case .failure(let status, _) = feed(text, chunk: 4096) { return status }
            return nil
        }
        XCTAssertEqual(status("garbage\r\n\r\n"), 400)
        XCTAssertEqual(status("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"), 411)
        XCTAssertEqual(status("POST / HTTP/1.1\r\nContent-Length: 999999\r\n\r\n"), 413)
        XCTAssertEqual(status("POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n"), 400)
        XCTAssertEqual(status("POST / HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\n"), 400)
        XCTAssertEqual(status("GET / HTTP/1.1\r\nX: " + String(repeating: "a", count: 20_000)), 431)
    }

    func testAsksToContinue() {
        var parser = HTTPRequestParser()
        let head = "POST / HTTP/1.1\r\nExpect: 100-continue\r\nContent-Length: 2\r\n\r\n"
        XCTAssertEqual(parser.consume(Data(head.utf8)), .needsMore(sendContinue: true))
        XCTAssertEqual(parser.consume(Data("a".utf8)), .needsMore(sendContinue: false))
    }

    // MARK: 来访地址

    func testAddressRules() {
        let lan = NetworkInterface(
            name: "en0", address: "2408:8000::1", isLoopback: false,
            addressBytes: [0x24, 0x08, 0x80, 0] + [UInt8](repeating: 0, count: 11) + [1],
            maskBytes: [UInt8](repeating: 0xFF, count: 8) + [UInt8](repeating: 0, count: 8)
        )
        func allowed(_ bytes: [UInt8], lan allowsLAN: Bool = true) -> Bool {
            LANPolicy.isAllowed(bytes, allowsLAN: allowsLAN, interfaces: [lan])
        }
        for good in [[127, 0, 0, 1], [192, 168, 1, 5], [10, 1, 2, 3], [172, 31, 0, 1], [169, 254, 1, 1]] as [[UInt8]] {
            XCTAssertTrue(allowed(good), "\(good)")
        }
        for bad in [[8, 8, 8, 8], [172, 32, 0, 1], [192, 169, 0, 1], [100, 64, 0, 1]] as [[UInt8]] {
            XCTAssertFalse(allowed(bad), "\(bad)")
        }
        XCTAssertFalse(allowed([192, 168, 1, 5], lan: false))
        XCTAssertTrue(allowed([127, 0, 0, 1], lan: false))
        let mapped = [UInt8](repeating: 0, count: 10) + [0xFF, 0xFF, 192, 168, 1, 5]
        XCTAssertTrue(allowed(mapped))
        XCTAssertTrue(allowed([0x24, 0x08, 0x80, 0] + [UInt8](repeating: 0, count: 11) + [9]))
        XCTAssertFalse(allowed([0x24, 0x08, 0x80, 1] + [UInt8](repeating: 0, count: 11) + [9]))
        XCTAssertTrue(allowed([0xFE, 0x80] + [UInt8](repeating: 0, count: 13) + [9]))
    }

    // MARK: 真的开端口

    func testServerAnswersOverTheNetwork() async throws {
        let server = HTTPServer(router: makeRouter())
        let port = 18765
        let ready = expectation(description: "端口打开")
        ready.assertForOverFulfill = false
        server.setObserver { state in if state == .running(port: port) { ready.fulfill() } }
        server.start(port: port, allowsLAN: false)
        await fulfillment(of: [ready], timeout: 10)
        defer { server.stop() }

        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)"))
        let (_, health) = try await URLSession.shared.data(from: base.appendingPathComponent("v1/health"))
        XCTAssertEqual((health as? HTTPURLResponse)?.statusCode, 200)

        var request = URLRequest(url: base.appendingPathComponent("hook/token-b"))
        request.httpMethod = "POST"
        request.httpBody = Data("从网络发来".utf8)
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let texts = await sender.texts
        XCTAssertEqual(texts, ["从网络发来"])
    }
}
