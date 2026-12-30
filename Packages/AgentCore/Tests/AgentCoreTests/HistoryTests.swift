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
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let run = await first.begin("a.sh", origin: .message, person: "我", outcome: .waiting, date: date)
        await first.note(.received, "备份", person: "我", in: run)
        await first.start(run, arguments: "照片 7")
        await first.finish(run, output: "很长的\n完整输出", outcome: .success, duration: 1.5)
        await first.note(.sent, "完成", person: "我", in: run, problem: "没有网络")
        await first.log(.blocked, "不在白名单里", person: "+8613900139000")

        let second = HistoryStore(file: file)
        let runs = await second.runs(of: "a.sh")
        XCTAssertEqual(runs, [RunRecord(
            id: run, date: date, script: "a.sh", origin: .message, person: "我", arguments: "照片 7",
            output: "很长的\n完整输出", outcome: .success, duration: 1.5
        )])
        let messages = await second.messages(in: run)
        XCTAssertEqual(messages.map(\.direction), [.received, .sent])
        XCTAssertEqual(messages.map(\.problem), [nil, "没有网络"])
        let events = await second.events([.blocked])
        XCTAssertEqual(events.map(\.person), ["+8613900139000"])
        let problem = await second.problem
        XCTAssertNil(problem)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
    }

    func testUnfinishedRunsAreMarkedAfterRestart() async {
        let first = HistoryStore(file: file)
        await first.begin("a.sh", origin: .manual, outcome: .running)
        await first.begin("a.sh", origin: .schedule, outcome: .waiting)
        let runs = await HistoryStore(file: file).runs(of: "a.sh")
        XCTAssertEqual(runs.map(\.outcome), [.stopped, .stopped])
    }

    func testLatestRunsAndRenaming() async {
        let store = HistoryStore(file: nil)
        await store.begin("a.sh", origin: .manual, outcome: .success)
        await store.begin("a.sh", origin: .manual, outcome: .failed)
        await store.begin("b.sh", origin: .manual, outcome: .success)
        await store.rename("a.sh", to: "c.sh")
        let latest = await store.latestRuns()
        XCTAssertEqual(latest.mapValues(\.outcome), ["c.sh": .failed, "b.sh": .success])
    }

    func testClearingRemovesTheMessagesToo() async throws {
        let store = HistoryStore(file: file)
        let secret = "只此一条的秘密内容"
        let run = await store.begin("a.sh", origin: .message, outcome: .success, output: secret)
        await store.note(.received, secret, person: "我", in: run)
        await store.begin("b.sh", origin: .manual, outcome: .success)
        await store.clear(runsOf: "a.sh")
        let messages = await store.messages(in: run)
        XCTAssertTrue(messages.isEmpty)
        let left = await store.runs(of: "b.sh")
        XCTAssertEqual(left.count, 1)
        // 清空后，文件里也找不到原来的内容。
        let data = try Data(contentsOf: file)
        XCTAssertNil(data.range(of: Data(secret.utf8)))
    }

    func testPruneByAgeAndSize() async {
        let store = HistoryStore(file: nil, maximumBytes: 400_000)
        let now = Date()
        await store.begin("a.sh", origin: .manual, outcome: .success, date: now.addingTimeInterval(-91 * 86400))
        await store.log(.error, "旧", date: now.addingTimeInterval(-91 * 86400))
        await store.prune(keepingDays: 0, now: now)
        var runs = await store.runs(of: "a.sh")
        XCTAssertEqual(runs.count, 1)
        await store.prune(keepingDays: 90, now: now)
        runs = await store.runs(of: "a.sh")
        let events = await store.events()
        XCTAssertTrue(runs.isEmpty && events.isEmpty)

        for number in 1...1000 {
            await store.begin("a.sh", origin: .manual, arguments: "\(number)", outcome: .success, output: String(repeating: "x", count: 1000))
        }
        await store.prune(keepingDays: 0)
        runs = await store.runs(of: "a.sh", limit: 2000)
        XCTAssertLessThan(runs.count, 1000)
        XCTAssertEqual(runs.first?.arguments, "1000")
    }

    func testUnusableFileFallsBackAndSaysSo() async {
        let store = HistoryStore(file: URL(fileURLWithPath: "/nonexistent/history.sqlite"))
        await store.begin("a.sh", origin: .manual)
        let runs = await store.runs(of: "a.sh")
        XCTAssertEqual(runs.count, 1)
        let problem = await store.problem
        XCTAssertNotNil(problem)
    }
}
