import XCTest
@testable import AgentCore

final class APITests: XCTestCase {
    private var harness: Harness!
    private var secrets: InMemorySecretStore { harness.secrets }

    override func setUp() async throws {
        harness = try Harness()
        try secrets.setSecret("token-a", for: .apiToken)
        try secrets.setSecret("token-b", for: .webhookToken)
    }

    override func tearDown() async throws { harness.cleanUp() }

    private func makeRouter(maximumWait: TimeInterval = 10, _ change: (inout AppSettings) -> Void = { _ in }) async -> APIRouter {
        var settings = Harness.settings
        settings.api.defaultRecipient = Harness.owner.handle
        change(&settings)
        await harness.core.update(settings)
        return APIRouter(settings: settings, secrets: secrets, core: harness.core, maximumWait: maximumWait)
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
        let sent = await harness.sender.sent
        XCTAssertEqual(sent, [OutgoingMessage(recipient: Harness.owner.handle, text: "备份完成")])
    }

    func testMessagesToMeWaitDuringQuietTime() async throws {
        let (quiet, history) = (harness.core.quiet, harness.core.history)
        await quiet.mute(nil, until: nil)
        let router = await makeRouter()
        // 不是出错，调用的一方不用重试。
        let mine = await router.respond(to: post("/hook/token-b", #"{"text": "洗好了"}"#), remote: "10.0.0.2")
        XCTAssertEqual(mine.status, 202)
        let result = try JSONDecoder().decode(APIRouter.SendResult.self, from: mine.body)
        XCTAssertEqual(result, .init(ok: true, status: "muted", to: Harness.owner.handle, detail: nil))
        let theirs = await router.respond(
            to: post("/v1/messages", #"{"to": "xiaoming@example.com", "text": "y"}"#, token: "token-a"), remote: "10.0.0.2"
        )
        XCTAssertEqual(theirs.status, 200)
        let texts = await harness.sender.texts
        XCTAssertEqual(texts, ["y"])
        let events = await history.events([.api])
        XCTAssertEqual(events.last?.text, "免打扰，没有发给 我：洗好了")
        let chat = await history.latestMessages().first { $0.peer == Harness.owner.peer }
        XCTAssertEqual(chat?.direction, .muted)
        XCTAssertEqual(chat?.text, "洗好了")
        XCTAssertEqual(chat?.via, "局域网接口 · Webhook")
        let held = await quiet.current.all?.held
        XCTAssertEqual(held, [.init(script: nil, count: 1, failures: 0)])
    }

    func testTokensAreRequiredAndNotInterchangeable() async {
        let router = await makeRouter()
        let body = #"{"text": "x"}"#
        for (path, token) in [("/v1/messages", nil), ("/v1/messages", "wrong"), ("/v1/messages", "token-b"), ("/hook/token-a", nil), ("/hook/", nil), ("/hook", nil), ("/v1/run", nil), ("/v1/run", "wrong"), ("/v1/run", "token-b")] as [(String, String?)] {
            let response = await router.respond(to: post(path, body, token: token), remote: "10.0.0.2")
            XCTAssertEqual(response.status, 401, path)
        }
        let sent = await harness.sender.sent
        XCTAssertTrue(sent.isEmpty)
    }

    func testEmptyStoredTokenNeverMatches() async {
        let router = APIRouter(settings: Harness.settings, secrets: InMemorySecretStore(), core: harness.core)
        for path in ["/v1/messages", "/v1/run"] {
            let response = await router.respond(to: post(path, "{}", token: ""), remote: "10.0.0.2")
            XCTAssertEqual(response.status, 401)
        }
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
        let router = await makeRouter()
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
        let router = await makeRouter { $0.api.requestsPerMinute = 2 }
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
        let sent = await harness.sender.sent
        XCTAssertEqual(sent.map(\.recipient), [Harness.owner.handle])
    }

    // MARK: 客户端

    /// 每个客户端用自己的令牌，历史、对话和最近的调用里都写着是谁。换掉或删除一个，别的照样能用。
    func testClientsAreToldApart() async throws {
        try harness.add("a.sh")
        let router = await makeRouter { $0[script: "a.sh"].allowsAPI = true }
        let clients = APIClients(store: secrets)
        var all = try clients.add("Home Assistant")
        all = try clients.add("群晖")
        XCTAssertEqual(all.map(\.name), ["原来的令牌", "Home Assistant", "群晖"])
        XCTAssertEqual(Set(all.map(\.token)).count, 3)

        func status(_ token: String, _ path: String = "/v1/run", _ body: String = #"{"script": "a.sh", "async": false}"#) async -> Int {
            await router.respond(to: post(path, body, token: token), remote: "192.168.1.5").status
        }
        for client in all {
            let code = await status(client.token)
            XCTAssertEqual(code, 200, client.name)
        }
        let history = harness.core.history
        let runs = await history.runs(of: "a.sh")
        XCTAssertEqual(runs.map(\.person), ["群晖 · 192.168.1.5", "Home Assistant · 192.168.1.5", "原来的令牌 · 192.168.1.5"])
        let sent = await status(all[1].token, "/v1/messages", #"{"text": "下雨了"}"#)
        XCTAssertEqual(sent, 200)
        let message = await history.latestMessages().first { $0.peer == Harness.owner.peer }
        XCTAssertEqual(message?.via, "局域网接口 · Home Assistant")
        let events = await history.events([.api])
        XCTAssertEqual(events.first?.person, "Home Assistant · 192.168.1.5")

        // 换掉一个，再删掉一个。
        let old = all[1].token
        all = try clients.renew(all[1].id)
        var code = await status(old)
        XCTAssertEqual(code, 401)
        code = await status(all[1].token)
        XCTAssertEqual(code, 200)
        let removed = all[0].token
        all = try clients.remove(all[0].id)
        code = await status(removed)
        XCTAssertEqual(code, 401)
        code = await status(all[1].token)
        XCTAssertEqual(code, 200)
        // 接口的令牌不能当 webhook 的用。
        code = await router.respond(to: post("/hook/\(all[0].token)", #"{"text": "x"}"#), remote: "10.0.0.3").status
        XCTAssertEqual(code, 401)
    }

    /// 更新以前只有一个令牌，存的就是它本身。不改就一直原样放着。
    func testOriginalTokenKeepsWorking() throws {
        let store = InMemorySecretStore([.apiToken: "以前的"])
        let clients = APIClients(store: store)
        XCTAssertEqual(try clients.prepare().map(\.name), ["原来的令牌"])
        XCTAssertEqual(clients.client(with: "以前的")?.name, "原来的令牌")
        XCTAssertEqual(store.secret(for: .apiToken), "以前的")
        let all = try clients.rename(try clients.prepare()[0].id, to: " 家里的 \n 自动化 ")
        XCTAssertEqual(all.map(\.name), ["家里的 自动化"])
        XCTAssertEqual(all.map(\.token), ["以前的"])
        XCTAssertEqual(APIClients(store: store).client(with: "以前的"), all[0])
        XCTAssertNil(clients.client(with: ""))
    }

    func testFirstClientIsReadyMade() throws {
        let store = InMemorySecretStore()
        let clients = APIClients(store: store)
        let first = try clients.prepare()
        XCTAssertEqual(first.map(\.name), ["默认"])
        XCTAssertGreaterThan(first[0].token.count, 40)
        XCTAssertEqual(try clients.prepare(), first)
        // 删光了就是谁都不能用，不会自己再冒出来一个。
        XCTAssertEqual(try clients.remove(first[0].id), [])
        XCTAssertEqual(try clients.prepare(), [])
        XCTAssertNil(clients.client(with: first[0].token))
        XCTAssertNil(clients.client(with: ""))
    }

    func testClientNamesMustDiffer() throws {
        let clients = APIClients(store: InMemorySecretStore([.apiToken: "以前的"]))
        _ = try clients.add("NAS")
        for name in ["", "  \n", "nas", "原来的令牌", String(repeating: "长", count: 31)] { XCTAssertThrowsError(try clients.add(name), name) }
        let id = try clients.prepare()[1].id
        XCTAssertThrowsError(try clients.rename(id, to: "原来的令牌"))
        XCTAssertEqual(try clients.rename(id, to: "nas").map(\.name), ["原来的令牌", "nas"])
    }

    /// 读不出来、读不懂的时候不能盖掉，不然别的设备手里的令牌就都失效了。
    func testUnreadableTokensAreNotOverwritten() throws {
        final class Locked: SecretStoring, @unchecked Sendable {
            var changes = 0
            func secret(for key: SecretKey) -> String? { nil }
            func hasSecret(for key: SecretKey) -> Bool { true }
            func setSecret(_ value: String?, for key: SecretKey) { changes += 1 }
        }
        let locked = Locked()
        XCTAssertThrowsError(try APIClients(store: locked).prepare())
        XCTAssertThrowsError(try APIClients(store: locked).add("NAS"))
        XCTAssertNil(APIClients(store: locked).client(with: ""))
        XCTAssertEqual(locked.changes, 0)
        let newer = InMemorySecretStore([.apiToken: #"[{"以后的": "写法"}]"#])
        XCTAssertThrowsError(try APIClients(store: newer).add("NAS"))
        XCTAssertEqual(newer.secret(for: .apiToken), #"[{"以后的": "写法"}]"#)
    }

    // MARK: 运行脚本

    private func run(_ body: String, _ router: APIRouter) async throws -> (status: Int, result: APIRouter.RunResult) {
        let response = await router.respond(to: post("/v1/run", body, token: "token-a"), remote: "192.168.1.5")
        return (response.status, try JSONDecoder().decode(APIRouter.RunResult.self, from: response.body))
    }

    /// 没运行时只有一句原因。
    private func refusal(_ body: String, _ router: APIRouter) async throws -> (status: Int, error: String) {
        let response = await router.respond(to: post("/v1/run", body, token: "token-a"), remote: "192.168.1.5")
        return (response.status, try JSONDecoder().decode(APIRouter.ErrorBody.self, from: response.body).error)
    }

    func testRunsInTheBackground() async throws {
        try harness.add("电视.py")
        let gate = await harness.runner.hold()
        let router = await makeRouter { $0[script: "电视.py"].allowsAPI = true }
        let (status, result) = try await run(#"{"script": "电视.py", "arguments": ["watch", 5, 0.5]}"#, router)
        XCTAssertEqual(status, 202)
        let id = try XCTUnwrap(result.runId)
        XCTAssertEqual(result, .init(ok: true, runId: id, script: "电视.py", status: "running"))
        try await waitUntil { await self.harness.runner.requests.count == 1 }
        gate.yield()
        let history = harness.core.history
        try await waitUntil { await history.runs(of: "电视.py").first?.outcome == .success }

        let record = await history.runs(of: "电视.py").first
        XCTAssertEqual(record?.id, id)
        XCTAssertEqual(record?.origin, .api)
        XCTAssertEqual(record?.origin.title, "外部接口")
        XCTAssertEqual(record?.person, "原来的令牌 · 192.168.1.5")
        XCTAssertEqual(record?.arguments, "watch 5 0.5")
        let request = await harness.runner.requests.first
        XCTAssertEqual(request?.arguments.suffix(3), ["watch", "5", "0.5"])
        XCTAssertEqual(request?.environment?["BUBBLE_RUN"], "external")
        XCTAssertNil(request?.environment?["BUBBLE_PERSON"])
        let events = await history.events([.api])
        XCTAssertEqual(events.map(\.text), ["运行 电视.py watch 5 0.5"])
        XCTAssertEqual(events.first?.person, "原来的令牌 · 192.168.1.5")
        // 结果只在历史里，不发 iMessage，也不上面板。
        let sent = await harness.sender.sent
        XCTAssertTrue(sent.isEmpty)
    }

    func testWaitsForTheResult() async throws {
        try harness.add("a.sh", "#!/bin/bash\n# @setting TOKEN secret 密钥？\n# @setting KEEP number 几份？\n")
        try harness.core.vault.set("sk-123456789", "TOKEN", of: "a.sh")
        let router = await makeRouter {
            $0[script: "a.sh"].allowsAPI = true
            $0[script: "a.sh"].secrets = ["TOKEN"]
            $0[script: "a.sh"].values = ["KEEP": "3"]
        }
        await harness.runner.setResult(ProcessResult(exitCode: 0, output: "用了 sk-123456789\n"))
        let good = try await run(#"{"script": "a", "async": false}"#, router)
        XCTAssertEqual(good.status, 200)
        XCTAssertEqual(good.result, .init(
            ok: true, runId: good.result.runId, script: "a.sh", status: "success", exitCode: 0, output: "用了 ••••••\n"
        ))
        let environment = await harness.runner.requests.first?.environment
        XCTAssertEqual(environment?["TOKEN"], "sk-123456789")
        XCTAssertEqual(environment?["KEEP"], "3")

        await harness.runner.setResult(ProcessResult(exitCode: 7, output: "一半\n", errorOutput: "坏了\n"))
        let bad = try await run(#"{"script": "a.sh", "async": false}"#, router)
        XCTAssertEqual(bad.status, 200)
        XCTAssertEqual(bad.result, .init(
            ok: false, runId: bad.result.runId, script: "a.sh", status: "failed", exitCode: 7, output: "一半\n", errorOutput: "坏了\n"
        ))
        let sent = await harness.sender.sent
        XCTAssertTrue(sent.isEmpty, "失败了也不发 iMessage")
    }

    func testStopsWaitingButKeepsRunning() async throws {
        try harness.add("a.sh")
        let gate = await harness.runner.hold()
        let router = await makeRouter(maximumWait: 0.2) { $0[script: "a.sh"].allowsAPI = true }
        let slow = try await run(#"{"script": "a.sh", "async": false}"#, router)
        XCTAssertEqual(slow.status, 202)
        XCTAssertEqual(slow.result.status, "running")
        XCTAssertNil(slow.result.exitCode)
        let active = await harness.core.runs.active
        XCTAssertEqual(active.map(\.id), [slow.result.runId])
        gate.yield()
        try await waitUntil { await self.harness.core.history.runs(of: "a.sh").first?.outcome == .success }
    }

    func testOnlyAllowedScriptsRun() async throws {
        for name in ["开.sh", "没开.sh", "关掉.sh"] { try harness.add(name) }
        let router = await makeRouter {
            $0[script: "开.sh"].allowsAPI = true
            $0[script: "关掉.sh"].allowsAPI = true
            $0[script: "关掉.sh"].isEnabled = false
            // 别的触发方式开着也不算。
            $0.allow([Harness.owner], "没开.sh")
        }
        let closed = try await refusal(#"{"script": "没开.sh"}"#, router)
        XCTAssertEqual(closed.status, 403)
        XCTAssertTrue(closed.error.contains("允许外部接口触发"))
        let disabled = try await refusal(#"{"script": "关掉.sh"}"#, router)
        XCTAssertEqual(disabled.status, 403)
        XCTAssertTrue(disabled.error.contains("关掉"))
        for name in ["没有.sh", "../开.sh", "/bin/ls", ".试运行-x"] {
            let missing = try await refusal("{\"script\": \"\(name)\"}", router)
            XCTAssertEqual(missing.status, 404, name)
        }
        let requests = await harness.runner.requests
        XCTAssertTrue(requests.isEmpty)
        let events = await harness.core.history.events([.api])
        XCTAssertEqual(events.map(\.text), ["没有运行 没开.sh，它没有打开“允许外部接口触发”", "没有运行 关掉.sh，它已经关掉了"].reversed())

        // 关上开关马上就不能运行了。
        let open = try await run(#"{"script": "开.sh", "async": false}"#, router)
        XCTAssertEqual(open.status, 200)
        await router.update(Harness.settings)
        let after = try await refusal(#"{"script": "开.sh"}"#, router)
        XCTAssertEqual(after.status, 403)
    }

    func testBadRunRequests() async throws {
        try harness.add("a.sh")
        try harness.add("a.py")
        let router = await makeRouter { $0[script: "a.sh"].allowsAPI = true }
        let bodies = [
            "", "a.sh", "{}", #"{"script": " "}"#, #"{"script": 1}"#, #"{"script": "a.sh", "arguments": "watch"}"#,
            #"{"script": "a.sh", "arguments": [true]}"#, #"{"script": "a.sh", "arguments": ["a\u0000b"]}"#, #"{"script": "a.sh", "async": "no"}"#,
            // 有两个都叫 a 的。
            #"{"script": "a"}"#
        ]
        for body in bodies {
            let response = try await refusal(body, router)
            XCTAssertEqual(response.status, 400, body)
        }
        let get = HTTPRequest(method: "GET", path: "/v1/run", headers: ["authorization": "Bearer token-a"])
        let wrongMethod = await router.respond(to: get, remote: "10.0.0.2")
        XCTAssertEqual(wrongMethod.status, 405)
        let requests = await harness.runner.requests
        XCTAssertTrue(requests.isEmpty)
    }

    /// 说清楚为什么没能运行，也留在历史里。
    func testScriptsThatCannotStart() async throws {
        try harness.add("参数.sh", "#!/bin/bash\n# @param 分钟 number 多久？\n")
        try harness.add("设置.sh", "#!/bin/bash\n# @setting DIR folder 放哪里？\n")
        try harness.add("a.sh")
        let router = await makeRouter {
            for name in ["参数.sh", "设置.sh", "a.sh"] { $0[script: name].allowsAPI = true }
            $0.general.maximumRuns = 1
        }
        for (body, reason) in [
            (#"{"script": "参数.sh"}"#, "缺少参数“分钟”"), (#"{"script": "参数.sh", "arguments": ["很久"]}"#, "参数“分钟”不对"),
            (#"{"script": "设置.sh", "async": false}"#, "放哪里？（DIR）")
        ] {
            let (status, result) = try await run(body, router)
            XCTAssertEqual(status, 409, body)
            XCTAssertFalse(result.ok)
            XCTAssertNil(result.exitCode)
            XCTAssertTrue(result.error?.contains(reason) ?? false, result.error ?? "")
            let record = await harness.core.history.runs(of: result.script, limit: 1).first
            XCTAssertEqual(record?.id, result.runId)
            XCTAssertTrue(record?.output?.contains(reason) ?? false)
        }
        let gate = await harness.runner.hold()
        let first = try await run(#"{"script": "a.sh"}"#, router)
        XCTAssertEqual(first.status, 202)
        let second = try await run(#"{"script": "a.sh"}"#, router)
        XCTAssertEqual(second.status, 409)
        XCTAssertTrue(second.result.error?.contains("上限") ?? false)
        gate.yield()
        try await waitUntil { await self.harness.core.runs.active.isEmpty }
    }

    /// 打开了"自动运行前先问我"的，先告诉对方在等，同意了才运行。
    func testAsksFirst() async throws {
        try harness.add("a.sh")
        let router = await makeRouter {
            $0[script: "a.sh"].allowsAPI = true
            $0[script: "a.sh"].asksFirst = true
        }
        let asked = try await run(#"{"script": "a.sh"}"#, router)
        XCTAssertEqual(asked.status, 202)
        XCTAssertEqual(asked.result.status, "waiting")
        let question = try await harness.nextQuestion()
        var requests = await harness.runner.requests
        XCTAssertTrue(requests.isEmpty)
        await harness.receive("是")
        try await waitUntil { await self.harness.core.history.runs(of: "a.sh").first?.outcome == .success }
        requests = await harness.runner.requests
        XCTAssertEqual(requests.count, 1)

        async let answer = run(#"{"script": "a.sh", "async": false}"#, router)
        _ = try await harness.nextQuestion(after: question.id)
        await harness.receive("否")
        let refused = try await answer
        XCTAssertEqual(refused.status, 409)
        XCTAssertEqual(refused.result.error, "选了不运行。")
    }

    func testFindsScriptsByCommand() async throws {
        try harness.add("tv.sh")
        try harness.add("电视.py", "#!/usr/bin/env python3\n# @command tv watch\n# @command 播放 alias=play\n")
        try harness.add("音乐.sh", command: "播放")
        try harness.add("甲.sh", command: "重名")
        try harness.add("乙.sh", command: "重名")
        func script(_ name: String, _ change: (inout AppSettings) -> Void = { _ in }) async throws -> String {
            let router = await makeRouter {
                for script in ["tv.sh", "电视.py", "音乐.sh", "甲.sh", "乙.sh"] { $0[script: script].allowsAPI = true }
                change(&$0)
            }
            let response = await router.respond(to: post("/v1/run", "{\"script\": \"\(name)\", \"async\": false}", token: "token-a"), remote: "10.0.0.\(name.count)")
            guard response.status == 200 else { return "\(response.status)" }
            return try JSONDecoder().decode(APIRouter.RunResult.self, from: response.body).script
        }
        // 文件名优先。
        var found = try await script("tv")
        XCTAssertEqual(found, "tv.sh")
        found = try await script("PLAY")
        XCTAssertEqual(found, "电视.py")
        // 几个都声明了的，归 iMessage 里先用的那个；都没有用来收消息的，说不清就不运行。
        found = try await script("播放") { $0.allow([Harness.owner], "音乐.sh") }
        XCTAssertEqual(found, "音乐.sh")
        found = try await script("播放") {
            $0.allow([Harness.owner], "音乐.sh")
            $0.allow([Harness.owner], "电视.py")
            $0.commandOrder = ["播放": ["电视.py", "音乐.sh"]]
        }
        XCTAssertEqual(found, "电视.py")
        found = try await script("重名")
        XCTAssertEqual(found, "400")
        // 归了没打开开关的脚本，不会换成另一个。
        found = try await script("播放") {
            $0.allow([Harness.owner], "音乐.sh")
            $0[script: "音乐.sh"].allowsAPI = false
        }
        XCTAssertEqual(found, "403")
    }

    /// 更新以前的设置里没有这个开关，读出来是关着的。
    func testSwitchIsOffUntilTurnedOn() throws {
        let old = try JSONDecoder().decode(ScriptSettings.self, from: Data(#"{"isEnabled": true, "schedules": []}"#.utf8))
        XCTAssertFalse(old.allowsAPI)
        var settings = AppSettings()
        settings[script: "a.sh"].allowsAPI = true
        let saved = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertTrue(saved[script: "a.sh"].allowsAPI)
        settings.rename("a.sh", to: "b.sh")
        XCTAssertTrue(settings[script: "b.sh"].allowsAPI)
        settings.forget("b.sh")
        XCTAssertFalse(settings[script: "b.sh"].allowsAPI)
    }

    /// 拷出去的例子贴进终端，curl 收到的正好是这些，内容是能用的 JSON。
    func testExampleSurvivesOddNames() async throws {
        let odd = "小 明's \"$HOME\".sh"
        try harness.add(odd, "#!/bin/bash\n# @param 名字 text 谁？\n# @param 份数 number 几份？ default=3\n# @param 哪个 choice 选哪个？ 甲 乙\n# @param 备注 text 说点什么？ optional\n")
        let script = try harness.core.library.find(odd)
        let example = APIExample.run(script, base: "http://192.168.1.10:8765", token: "abc")
        let result = try await SystemProcessRunner().run(ProcessRequest(
            executable: URL(fileURLWithPath: "/bin/zsh"),
            arguments: ["-fc", "curl() { for word in \"$@\"; do printf '%s\\n' \"$word\"; done }; \(example)"], environment: ["LANG": "zh_CN.UTF-8"]
        ))
        let words = result.output.components(separatedBy: "\n")
        XCTAssertEqual(words.prefix(5), ["-X", "POST", "http://192.168.1.10:8765/v1/run", "-H", "Authorization: Bearer abc"])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(words[8].utf8)) as? [String: Any])
        XCTAssertEqual(body["script"] as? String, odd)
        XCTAssertEqual(body["arguments"] as? [String], ["名字", "3", "甲"])
        try harness.add("电视.py")
        let plain = APIExample.run(try harness.core.library.find("电视.py"), base: "http://a", token: "t")
        XCTAssertTrue(plain.hasSuffix(#"-d '{"script": "电视.py", "arguments": []}'"#), plain)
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
        let server = HTTPServer(router: await makeRouter())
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
        let texts = await harness.sender.texts
        XCTAssertEqual(texts, ["从网络发来"])
    }
}
