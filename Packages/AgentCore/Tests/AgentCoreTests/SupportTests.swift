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

    func testLogKeepsRecentEntriesAndWritesFile() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: file) }
        let log = ActivityLog(file: file)
        for number in 0..<3 { await log.record(.info, "第 \(number) 条") }
        let recent = await log.recent()
        XCTAssertEqual(recent.count, 3)
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
    }
}
