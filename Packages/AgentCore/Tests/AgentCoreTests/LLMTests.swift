import XCTest
@testable import AgentCore

final class LLMTests: XCTestCase {
    private actor FakeTransport: HTTPTransport {
        private(set) var requests: [URLRequest] = []
        private let answer: String
        private let status: Int

        init(_ answer: String, status: Int = 200) {
            self.answer = answer
            self.status = status
        }

        func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
            requests.append(request)
            return (Data(answer.utf8), status)
        }
    }

    private func configuration(_ provider: LLMProvider, base: String? = nil) -> LLMConfiguration {
        var configuration = LLMConfiguration()
        configuration.enabled = true
        configuration.provider = provider
        configuration.baseURL = base ?? provider.defaultBaseURL
        configuration.model = "test-model"
        return configuration
    }

    private func ask(_ configuration: LLMConfiguration, key: String?, _ transport: FakeTransport) async throws -> String {
        try await LLMClientFactory.make(configuration: configuration, apiKey: key, transport: transport)
            .answer(system: "简短", turns: [ChatTurn(role: .user, text: "你好")])
    }

    private func body(_ transport: FakeTransport) async throws -> [String: Any] {
        let requests = await transport.requests
        let data = try XCTUnwrap(requests.first?.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testOpenAICompatible() async throws {
        let transport = FakeTransport(#"{"choices": [{"message": {"role": "assistant", "content": "<think>嗯</think>\n你好！"}}]}"#)
        let answer = try await ask(configuration(.openAICompatible, base: "http://localhost:11434/v1/"), key: nil, transport)
        XCTAssertEqual(answer, "你好！")
        let request = await transport.requests.first
        XCTAssertEqual(request?.url?.absoluteString, "http://localhost:11434/v1/chat/completions")
        XCTAssertNil(request?.value(forHTTPHeaderField: "Authorization"))
        let sent = try await body(transport)
        XCTAssertEqual(sent["model"] as? String, "test-model")
        XCTAssertEqual((sent["messages"] as? [[String: String]])?.map { $0["role"] }, ["system", "user"])
    }

    func testAnthropic() async throws {
        let transport = FakeTransport(#"{"content": [{"type": "thinking", "thinking": ""}, {"type": "text", "text": "你好"}], "stop_reason": "end_turn"}"#)
        let answer = try await ask(configuration(.anthropic), key: "k", transport)
        XCTAssertEqual(answer, "你好")
        let request = await transport.requests.first
        XCTAssertEqual(request?.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(request?.value(forHTTPHeaderField: "x-api-key"), "k")
        XCTAssertNotNil(request?.value(forHTTPHeaderField: "anthropic-version"))
        let sent = try await body(transport)
        XCTAssertEqual(sent["system"] as? String, "简短")
        XCTAssertEqual(sent["max_tokens"] as? Int, 4096)
        XCTAssertEqual((sent["messages"] as? [[String: String]])?.count, 1)
    }

    func testProblemsAreExplained() async {
        func failure(_ configuration: LLMConfiguration, key: String?, _ transport: FakeTransport) async -> LLMError? {
            do {
                _ = try await ask(configuration, key: key, transport)
                return nil
            } catch { return error as? LLMError }
        }
        let refusal = await failure(configuration(.anthropic), key: "k", FakeTransport(#"{"content": [], "stop_reason": "refusal"}"#))
        XCTAssertEqual(refusal, .refused)
        let http = await failure(configuration(.openAICompatible), key: "k", FakeTransport(#"{"error": {"message": "bad key"}}"#, status: 401))
        XCTAssertEqual(http, .http(status: 401, message: "bad key"))
        let garbage = await failure(configuration(.openAICompatible), key: "k", FakeTransport("<html>"))
        XCTAssertEqual(garbage, .unexpectedResponse)
        let url = await failure(configuration(.openAICompatible, base: "ftp://x"), key: "k", FakeTransport("{}"))
        XCTAssertEqual(url, .badURL("ftp://x"))
        let noKey = await failure(configuration(.anthropic), key: nil, FakeTransport("{}"))
        XCTAssertEqual(noKey, .notConfigured("还没填 API 密钥"))
    }
}
