import XCTest
@testable import AgentCore

final class SupportTests: XCTestCase {
    func testConfigurationSurvivesMissingFields() throws {
        let old = #"{"contacts": [], "api": {"enabled": true}}"#
        let configuration = try JSONDecoder().decode(AgentConfiguration.self, from: Data(old.utf8))
        XCTAssertTrue(configuration.api.enabled)
        XCTAssertEqual(configuration.api.port, 8765)
        XCTAssertEqual(configuration.shell.shellPath, "/bin/zsh")
    }

    func testConfigurationRoundTripAndFilePermissions() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let configuration = Harness.configuration()
        try JSONFile.save(configuration, to: file)
        XCTAssertEqual(try JSONFile.load(AgentConfiguration.self, from: file), configuration)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
    }

    func testDefaultsAreSafe() {
        let configuration = AgentConfiguration()
        XCTAssertTrue(configuration.contacts.isEmpty)
        XCTAssertFalse(configuration.api.enabled)
        XCTAssertFalse(configuration.api.allowsAnyRecipient)
        XCTAssertFalse(configuration.llm.enabled)
        XCTAssertTrue(configuration.llm.model.isEmpty)
        XCTAssertEqual(configuration.historyRetentionDays, 90)
    }

    func testTokens() {
        let token = TokenGenerator.make()
        XCTAssertEqual(token.count, 43)
        XCTAssertNotEqual(token, TokenGenerator.make())
        XCTAssertNil(token.rangeOfCharacter(from: CharacterSet(charactersIn: "+/= ")))
        XCTAssertTrue(TokenGenerator.matches("abc", "abc"))
        XCTAssertFalse(TokenGenerator.matches("abc", "abd"))
        XCTAssertFalse(TokenGenerator.matches("", ""))
    }

    func testRateLimiterRecovers() {
        var limiter = RateLimiter()
        let now = Date()
        XCTAssertTrue(limiter.allow("a", limit: 1, now: now))
        XCTAssertFalse(limiter.allow("a", limit: 1, now: now.addingTimeInterval(1)))
        XCTAssertTrue(limiter.allow("b", limit: 1, now: now))
        XCTAssertTrue(limiter.allow("a", limit: 1, now: now.addingTimeInterval(61)))
    }

    func testKeychainStoresReplacesAndDeletes() throws {
        let service = "io.github.feong.BubbleShell.unit-test.\(UUID().uuidString)"
        let store = KeychainSecretStore(service: service)
        defer { try? store.setSecret(nil, for: .apiToken) }
        XCTAssertFalse(store.hasSecret(for: .apiToken))
        XCTAssertNil(store.secret(for: .apiToken))
        do { try store.setSecret("第一个", for: .apiToken) } catch {
            throw XCTSkip("这台机器上用不了钥匙串：\(error.localizedDescription)")
        }
        try store.setSecret("第二个", for: .apiToken)
        XCTAssertTrue(store.hasSecret(for: .apiToken))
        XCTAssertFalse(store.hasSecret(for: .webhookToken))
        // 换一个实例读，确认真的写进了钥匙串，不是内存里的。
        XCTAssertEqual(KeychainSecretStore(service: service).secret(for: .apiToken), "第二个")
        try store.setSecret("", for: .apiToken)
        XCTAssertNil(KeychainSecretStore(service: service).secret(for: .apiToken))
    }
}
