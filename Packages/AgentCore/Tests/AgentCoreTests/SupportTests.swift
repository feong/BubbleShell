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
        settings[script: "a.sh"].oldReport = .always
        settings.addToPanel("a.sh")
        settings.setHidden("a.sh", true)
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

    /// 0.5.0 里选过的刷新间隔和发不发结果，这一版没有了，留着好说一次。
    func testSettingsThatWentAwayAreRemembered() throws {
        let old = """
        {"panel": [{"script": "a.sh"}, {"script": "b.sh", "interval": 0}, {"script": "c.sh"}],
         "scripts": {
          "a.sh": {"report": "always", "schedules": [{"id": "11111111-1111-4111-8111-111111111111", "spec": {"every": {"seconds": 60}}, "arguments": [], "isPaused": false}]},
          "b.sh": {"report": "always", "schedules": []},
          "c.sh": {"report": "failures", "schedules": [{"id": "22222222-2222-4222-8222-222222222222", "spec": {"every": {"seconds": 60}}, "arguments": [], "isPaused": false}]}
        }}
        """
        var settings = try JSONDecoder().decode(AppSettings.self, from: Data(old.utf8))
        settings = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(settings.panel, [PanelItem(script: "a.sh"), PanelItem(script: "b.sh", hadInterval: true), PanelItem(script: "c.sh")])
        XCTAssertEqual(settings[script: "a.sh"].oldReport, .always)
        XCTAssertNil(settings[script: "b.sh"].oldReport, "没有定时，本来就没发过")
        XCTAssertNil(settings[script: "c.sh"].oldReport)
    }

    /// 隐藏的留在原来的位置上，放回来次序不变。
    func testHiddenCardsKeepTheirPlace() {
        var settings = AppSettings()
        for name in ["a.sh", "b.sh", "c.sh"] { settings.addToPanel(name) }
        settings.setHidden("b.sh", true)
        settings.addToPanel("b.sh")
        XCTAssertFalse(settings.isShownOnPanel("b.sh"))
        settings.addToPanel("d.sh")
        settings.setHidden("b.sh", false)
        XCTAssertEqual(settings.panel, ["a.sh", "b.sh", "c.sh", "d.sh"].map { PanelItem(script: $0) })
    }

    func testRenamingAndForgettingScripts() {
        var settings = Harness.settings
        settings.allow([Harness.owner, Harness.friend], "a.sh")
        settings.addToPanel("a.sh")
        settings.addToPanel("a.sh")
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
