import XCTest
@testable import AgentCore

final class HistoryTests: XCTestCase {
    private var file = URL(fileURLWithPath: "/")

    override func setUp() {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sqlite")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: file) }

    func testSurvivesRestart() async throws {
        let first = HistoryStore(file: file)
        await first.record(.received, peer: "我", "/sh df", date: Date(timeIntervalSince1970: 1_800_000_000))
        let id = await first.record(.command, peer: "我", "df", outcome: .running)
        await first.finish(id, detail: "很长的\n完整输出", outcome: .success, duration: 1.5)

        let second = HistoryStore(file: file)
        let entries = await second.entries()
        XCTAssertEqual(entries.map(\.text), ["df", "/sh df"])
        XCTAssertEqual(entries[0].detail, "很长的\n完整输出")
        XCTAssertEqual(entries[0].outcome, .success)
        XCTAssertEqual(entries[0].duration, 1.5)
        XCTAssertEqual(entries[1].date, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertNil(entries[1].detail)
        let problem = await second.problem
        XCTAssertNil(problem)
    }

    func testUnfinishedCommandsAreMarkedAfterRestart() async {
        await HistoryStore(file: file).record(.command, "sleep 100", outcome: .running)
        let entries = await HistoryStore(file: file).entries()
        XCTAssertEqual(entries.map(\.outcome), [.stopped])
    }

    func testFileIsPrivate() async throws {
        await HistoryStore(file: file).record(.info, "x")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
    }

    func testCategories() async {
        let store = HistoryStore(file: nil)
        for kind in HistoryEntry.Kind.allCases { await store.record(kind, kind.rawValue) }
        let expected: [HistoryCategory: Set<String>] = [
            .messages: ["received", "sent"], .commands: ["command", "script"], .schedule: ["schedule"],
            .ai: ["ai"], .api: ["api"], .problems: ["blocked", "error"]
        ]
        for (category, kinds) in expected {
            let found = await store.entries(in: category)
            XCTAssertEqual(Set(found.map(\.text)), kinds)
        }
        let all = await store.entries()
        XCTAssertEqual(all.count, HistoryEntry.Kind.allCases.count)
    }

    func testSearchLooksEverywhereAndTreatsSymbolsLiterally() async {
        let store = HistoryStore(file: nil)
        await store.record(.command, peer: "我", "df -h", detail: "磁盘还剩 50% 空间")
        await store.record(.command, peer: "小明", "uptime", detail: "up 3 days")
        await store.record(.sent, peer: "我", "it's a_b \\ done")
        func find(_ text: String, in category: HistoryCategory = .all) async -> [String] {
            await store.entries(in: category, matching: text).map(\.text)
        }
        let byOutput = await find("磁盘")
        XCTAssertEqual(byOutput, ["df -h"])
        let byPeer = await find("小明")
        XCTAssertEqual(byPeer, ["uptime"])
        let twoWords = await find("空间 df")
        XCTAssertEqual(twoWords, ["df -h"])
        let percent = await find("50%")
        XCTAssertEqual(percent, ["df -h"])
        let onlyPercent = await find("%")
        XCTAssertEqual(onlyPercent, ["df -h"])
        let underscore = await find("a_b")
        XCTAssertEqual(underscore, ["it's a_b \\ done"])
        let backslash = await find("\\")
        XCTAssertEqual(backslash, ["it's a_b \\ done"])
        let injection = await find("' OR 1=1 --")
        XCTAssertEqual(injection, [])
        let filtered = await find("我", in: .messages)
        XCTAssertEqual(filtered, ["it's a_b \\ done"])
    }

    func testPaging() async {
        let store = HistoryStore(file: nil)
        for number in 1...25 { await store.record(.info, "\(number)") }
        let first = await store.entries(limit: 10)
        XCTAssertEqual(first.map(\.text), (16...25).reversed().map(String.init))
        let second = await store.entries(before: first.last?.id, limit: 10)
        XCTAssertEqual(second.map(\.text), (6...15).reversed().map(String.init))
        let third = await store.entries(before: second.last?.id, limit: 10)
        XCTAssertEqual(third.count, 5)
    }

    func testDeleteAndClear() async throws {
        let store = HistoryStore(file: file)
        let secret = "只此一条的秘密内容"
        let id = await store.record(.command, "a", detail: secret)
        await store.record(.command, "b", detail: secret)
        await store.delete(id)
        let left = await store.entries()
        XCTAssertEqual(left.map(\.text), ["b"])
        await store.clear()
        let none = await store.entries()
        XCTAssertTrue(none.isEmpty)
        // 清空后，文件里也找不到原来的内容。
        let data = try Data(contentsOf: file)
        XCTAssertNil(data.range(of: Data(secret.utf8)))
    }

    func testPruneByAge() async {
        let store = HistoryStore(file: nil)
        let now = Date()
        await store.record(.info, "旧", date: now.addingTimeInterval(-91 * 86400))
        await store.record(.info, "新", date: now.addingTimeInterval(-89 * 86400))
        await store.prune(keepingDays: 0, now: now)
        let untouched = await store.entries()
        XCTAssertEqual(untouched.count, 2)
        await store.prune(keepingDays: 90, now: now)
        let left = await store.entries()
        XCTAssertEqual(left.map(\.text), ["新"])
    }

    func testPruneBySizeDropsTheOldestFirst() async {
        let store = HistoryStore(file: nil, maximumBytes: 400_000)
        for number in 1...1000 { await store.record(.command, "\(number)", detail: String(repeating: "x", count: 1000)) }
        await store.prune(keepingDays: 0)
        let left = await store.entries(limit: 2000)
        XCTAssertLessThan(left.count, 1000)
        XCTAssertGreaterThan(left.count, 0)
        XCTAssertEqual(left.first?.text, "1000")
    }

    func testObserverHearsAboutChanges() async {
        let store = HistoryStore(file: nil)
        let changed = expectation(description: "收到变化")
        changed.expectedFulfillmentCount = 2
        await store.setObserver { changed.fulfill() }
        let id = await store.record(.info, "x")
        await store.delete(id)
        await fulfillment(of: [changed], timeout: 5)
    }

    func testUnusableFileFallsBackAndSaysSo() async {
        let store = HistoryStore(file: URL(fileURLWithPath: "/nonexistent/history.sqlite"))
        await store.record(.info, "x")
        let entries = await store.entries()
        XCTAssertEqual(entries.count, 1)
        let problem = await store.problem
        XCTAssertNotNil(problem)
    }
}
