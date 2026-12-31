import XCTest
@testable import AgentCore

final class SupportTests: XCTestCase {
    func testSettingsSurviveMissingFields() throws {
        let partial = #"{"contacts": [], "api": {"isEnabled": true}, "scripts": {"a.sh": {"asksFirst": true}}}"#
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(partial.utf8))
        XCTAssertTrue(settings.api.isEnabled)
        XCTAssertEqual(settings.api.port, 8765)
        XCTAssertEqual(settings.general.timeoutSeconds, 600)
        XCTAssertTrue(settings[script: "a.sh"].asksFirst)
        XCTAssertTrue(settings[script: "a.sh"].isEnabled)
    }

    func testSettingsRoundTripAndFilePermissions() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        var settings = Harness.settings
        settings.allow([Harness.owner], "a.sh")
        settings[script: "a.sh"].schedules = [ScriptSchedule(spec: .every(seconds: 60), arguments: ["a b"])]
        settings.setOnPanel("a.sh", true)
        try JSONFile.save(settings, to: file)
        XCTAssertEqual(try JSONFile.load(AppSettings.self, from: file), settings)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
    }

    func testDefaultsAreSafe() {
        let settings = AppSettings()
        XCTAssertTrue(settings.contacts.isEmpty)
        XCTAssertFalse(settings.messaging.isReceiving)
        XCTAssertFalse(settings.api.isEnabled)
        XCTAssertFalse(settings.api.allowsAnyRecipient)
        XCTAssertFalse(settings.llm.isEnabled)
        XCTAssertTrue(settings.llm.model.isEmpty)
        // 新脚本不会因为消息运行，新加的触发也没有人能用。
        XCTAssertNil(ScriptSettings().message)
        XCTAssertTrue(MessageTrigger().allowed.isEmpty)
    }

    func testRenamingAndForgettingScripts() {
        var settings = Harness.settings
        settings.allow([Harness.owner, Harness.friend], "a.sh")
        settings.setOnPanel("a.sh", true)
        settings.setOnPanel("a.sh", true)
        settings.commandOrder = ["a": ["a.sh", "c.sh"], "b": ["c.sh"], "c": ["a.sh"]]
        settings.rename("a.sh", to: "b.sh")
        XCTAssertEqual(settings.panel.map(\.script), ["b.sh"])
        XCTAssertEqual(settings.commandOrder, ["a": ["b.sh", "c.sh"], "b": ["c.sh"], "c": ["b.sh"]])
        XCTAssertNil(settings[script: "a.sh"].message)
        settings.remove(Harness.friend)
        XCTAssertEqual(settings[script: "b.sh"].message?.allowed, [Harness.owner.id])
        settings.forget("b.sh")
        XCTAssertTrue(settings.scripts.isEmpty)
        XCTAssertTrue(settings.panel.isEmpty)
        XCTAssertEqual(settings.commandOrder, ["a": ["c.sh"], "b": ["c.sh"]])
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
