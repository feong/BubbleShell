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
        await first.note(.received, "备份", with: Harness.owner.peer, in: run)
        await first.start(run, arguments: "照片 7")
        await first.finish(run, output: "很长的\n完整输出", outcome: .success, duration: 1.5)
        await first.note(.sent, "完成", with: Harness.owner.peer, in: run, problem: "没有网络")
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
        await store.note(.received, secret, with: Harness.owner.peer, in: run)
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
        await store.log(.blocked, "旧", date: now.addingTimeInterval(-91 * 86400))
        await store.note(.sent, "旧", with: Harness.owner.peer, date: now.addingTimeInterval(-91 * 86400))
        await store.prune(keepingDays: 0, now: now)
        var runs = await store.runs(of: "a.sh")
        XCTAssertEqual(runs.count, 1)
        await store.prune(keepingDays: 90, now: now)
        runs = await store.runs(of: "a.sh")
        let events = await store.events()
        let messages = await store.latestMessages()
        XCTAssertTrue(runs.isEmpty && events.isEmpty && messages.isEmpty)

        for number in 1...1000 {
            await store.begin("a.sh", origin: .manual, arguments: "\(number)", outcome: .success, output: String(repeating: "x", count: 1000))
        }
        await store.prune(keepingDays: 0)
        runs = await store.runs(of: "a.sh", limit: 2000)
        XCTAssertLessThan(runs.count, 1000)
        XCTAssertEqual(runs.first?.arguments, "1000")
    }

    func testChatShowsRunsBetweenTheMessages() async {
        let store = HistoryStore(file: nil)
        let me = Harness.owner.peer, friend = Harness.friend.peer
        await store.note(.sent, "提醒：开会", with: me)
        let asked = await store.note(.received, "备份", with: me)
        let backup = await store.begin("备份.sh", origin: .message, person: me.name)
        await store.assign(asked, to: backup)
        await store.note(.received, "在吗", with: friend)
        // 没发过消息的运行不出现，自动运行的插在它发的消息前面。
        await store.begin("磁盘.sh", origin: .schedule, outcome: .success)
        let check = await store.begin("检查.sh", origin: .schedule, outcome: .failed)
        await store.note(.muted, "Disk 满了", with: me, in: check)
        await store.note(.sent, "备好了", with: me, in: backup)

        func names(_ entries: [ChatEntry]) -> [String] {
            entries.map { entry in
                switch entry {
                case .message(let message): return message.text
                case .run(let run): return "[\(run.script)]"
                }
            }
        }
        let chat = await store.chat(with: me.id!)
        XCTAssertEqual(names(chat), ["提醒：开会", "备份", "[备份.sh]", "[检查.sh]", "Disk 满了", "备好了"])
        let recent = await store.chat(with: me.id!, limit: 2)
        XCTAssertEqual(names(recent), ["[检查.sh]", "Disk 满了", "[备份.sh]", "备好了"])
        let found = await store.chat(with: me.id!, containing: "disk")
        XCTAssertEqual(names(found), ["[检查.sh]", "Disk 满了"])
        let latest = await store.latestMessages()
        XCTAssertEqual(latest.map(\.text), ["备好了", "在吗"])
        let matching = await store.latestMessages(containing: "吗")
        XCTAssertEqual(matching.map(\.peer), [friend])

        // 清空对话只删消息，脚本的运行记录还在。清空脚本的历史，它的消息也一起删掉。
        await store.clear(chatWith: friend.id!)
        await store.clear(runsOf: "备份.sh")
        let left = await store.latestMessages()
        XCTAssertEqual(left.map(\.text), ["Disk 满了"])
        await store.clear(chatWith: me.id!)
        let nothing = await store.chat(with: me.id!)
        let runs = await store.runs(of: "检查.sh")
        XCTAssertTrue(nothing.isEmpty)
        XCTAssertEqual(runs.count, 1)
    }

    /// 0.2.0 的消息没有记是和谁的对话，而且一定属于某次运行。
    func testMessagesFromTheOldVersionAreKept() async throws {
        let old = try SQLiteDatabase(path: file.path, mode: .readWrite)
        try old.run("""
        CREATE TABLE runs (
            id INTEGER PRIMARY KEY AUTOINCREMENT, date REAL NOT NULL, script TEXT NOT NULL, origin TEXT NOT NULL,
            person TEXT, arguments TEXT NOT NULL, output TEXT, outcome TEXT NOT NULL, duration REAL
        )
        """)
        try old.run("""
        CREATE TABLE messages (
            id INTEGER PRIMARY KEY AUTOINCREMENT, run INTEGER NOT NULL REFERENCES runs (id) ON DELETE CASCADE,
            date REAL NOT NULL, direction TEXT NOT NULL, person TEXT NOT NULL, text TEXT NOT NULL, problem TEXT
        )
        """)
        try old.run("CREATE INDEX messages_run ON messages (run)")
        try old.run("INSERT INTO runs (date, script, origin, person, arguments, outcome) VALUES (1, 'a.sh', 'message', '我', '', 'success')")
        try old.run("INSERT INTO messages (run, date, direction, person, text) VALUES (1, 1, 'received', '我', 'a'), (1, 2, 'answer', '这台 Mac', 'yes')")

        for _ in 1...2 {
            let store = HistoryStore(file: file)
            await store.adopt([Harness.owner, Harness.friend])
            let problem = await store.problem
            XCTAssertNil(problem)
            let all = await store.messages(in: 1)
            XCTAssertEqual(all.map(\.text), ["a", "yes"])
            XCTAssertEqual(all.map(\.peer), [Harness.owner.peer, .thisMac])
            let chat = await store.chat(with: Harness.owner.peer.id!)
            XCTAssertEqual(chat.count, 2)
        }
        // 和脚本无关的消息现在也记得下来。
        let store = HistoryStore(file: file)
        let new = await store.note(.sent, "指令列表", with: Harness.owner.peer)
        XCTAssertEqual(new, 3)
        await store.clear(runsOf: "a.sh")
        let left = await store.chat(with: Harness.owner.peer.id!)
        XCTAssertEqual(left.count, 1)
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
