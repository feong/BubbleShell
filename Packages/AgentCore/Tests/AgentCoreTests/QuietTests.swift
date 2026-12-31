import XCTest
@testable import AgentCore

final class QuietModeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testOneSentenceIsEnough() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 20)))
        func read(_ text: String) -> String {
            let (name, until) = QuietMode.parse(text, now: now, calendar: calendar)
            let parts = until.map { calendar.dateComponents([.day, .hour, .minute], from: $0) }
            return "\(name ?? "全部")|" + (parts.map { "\($0.day ?? 0)日\($0.hour ?? 0):\($0.minute ?? 0)" } ?? "")
        }
        XCTAssertEqual(read(""), "全部|")
        XCTAssertEqual(read("2小时"), "全部|2日22:0")
        XCTAssertEqual(read("2 小时"), "全部|2日22:0")
        XCTAssertEqual(read("到 21:30"), "全部|2日21:30")
        XCTAssertEqual(read("到8:00"), "全部|3日8:0")
        XCTAssertEqual(read("明天 9:15"), "全部|3日9:15")
        XCTAssertEqual(read("磁盘提醒"), "磁盘提醒|")
        XCTAssertEqual(read("磁盘提醒 半小时"), "磁盘提醒|2日20:30")
        XCTAssertEqual(read("我的 脚本.sh 到明天 8:00"), "我的 脚本.sh|3日8:0")
        XCTAssertEqual(read("30m 磁盘提醒"), "磁盘提醒|2日20:30")
    }

    func testHoldsCountsAndEnds() async {
        let quiet = QuietMode(file: nil)
        let off = await quiet.hold("a.sh", isFailure: false, now: now)
        XCTAssertFalse(off)
        await quiet.mute("a.sh", until: now.addingTimeInterval(60))
        let mine = await quiet.hold("a.sh", isFailure: true, now: now)
        let other = await quiet.hold("b.sh", isFailure: false, now: now)
        let api = await quiet.hold(nil, isFailure: false, now: now)
        XCTAssertEqual([mine, other, api], [true, false, false])
        let early = await quiet.collectEnded(now: now.addingTimeInterval(59))
        XCTAssertNil(early)
        // 到点以后，还没收起来也不再拦。
        let late = await quiet.hold("a.sh", isFailure: false, now: now.addingTimeInterval(60))
        XCTAssertFalse(late)
        let summary = await quiet.collectEnded(now: now.addingTimeInterval(60))
        XCTAssertEqual(summary?.text, "“a.sh”的免打扰结束了。期间有 1 条没发，其中 1 条失败：\na.sh：1 条，其中 1 条失败\n全文在 Mac 上 BubbleShell 的“对话”里。")
        let again = await quiet.collectEnded(now: now.addingTimeInterval(61))
        XCTAssertNil(again)
        // 什么都没拦下，到点时不用说。
        await quiet.mute(nil, until: now)
        let silent = await quiet.collectEnded(now: now)
        XCTAssertNil(silent)
        let isOff = await quiet.current.isOff
        XCTAssertTrue(isOff)
    }

    func testEndingOneWhileEverythingIsQuiet() async {
        let quiet = QuietMode(file: nil)
        await quiet.mute(nil, until: nil)
        await quiet.mute("a.sh", until: nil)
        for script in ["a.sh", "a.sh", "b.sh", nil] { _ = await quiet.hold(script, isFailure: false, now: now) }
        let one = await quiet.unmute("a.sh")
        XCTAssertEqual(one?.count, 0)
        XCTAssertTrue(one?.isStillQuiet ?? false)
        // 没发的留到全部结束时一起说。
        let all = await quiet.unmute(nil)
        XCTAssertEqual(all?.count, 4)
        XCTAssertTrue(all?.text.contains("a.sh：2 条") ?? false)
        XCTAssertTrue(all?.text.contains("局域网接口：1 条") ?? false)
        let none = await quiet.unmute(nil)
        XCTAssertNil(none)
    }

    func testSurvivesRestartAndRenaming() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("quiet-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let first = QuietMode(file: file)
        await first.mute(nil, until: now.addingTimeInterval(3600))
        await first.mute("a.sh", until: nil)
        _ = await first.hold("a.sh", isFailure: false, now: now)
        _ = await first.hold("b.sh", isFailure: true, now: now)
        let second = QuietMode(file: file)
        let before = await first.current
        let after = await second.current
        XCTAssertEqual(before, after)
        await second.rename("a.sh", to: "c.sh")
        await second.rename("b.sh", to: "d.sh")
        let renamed = await second.current
        XCTAssertEqual(renamed.scripts["c.sh"]?.count, 1)
        XCTAssertEqual(renamed.all?.held.first?.script, "d.sh")
        await second.forget("c.sh")
        let third = await QuietMode(file: file).current
        XCTAssertTrue(third.scripts.isEmpty)
        // app 关着的时候到点，下次打开时补上汇总。
        let summary = await QuietMode(file: file).collectEnded(now: now.addingTimeInterval(7200))
        XCTAssertEqual(summary?.count, 1)
    }
}

/// 免打扰时，哪些照常发，哪些先不发。用假的执行。
final class QuietSendingTests: XCTestCase {
    private let hourly = ScriptSchedule(spec: .every(seconds: 3600))

    private func harness(_ change: (inout AppSettings) -> Void = { _ in }) throws -> Harness {
        var settings = Harness.settings
        settings.allow([Harness.owner, Harness.friend], "a.sh")
        change(&settings)
        let harness = try Harness(settings: settings)
        try harness.add("a.sh", command: "a")
        try harness.add("b.sh")
        addTeardownBlock { harness.cleanUp() }
        return harness
    }

    func testOnlyUnpromptedMessagesToMeAreHeld() async throws {
        let harness = try harness()
        await harness.core.quiet.mute(nil, until: nil)
        await harness.runner.setResult(ProcessResult(exitCode: 1, output: "坏了"))
        await harness.core.runNow(hourly, of: "a.sh")
        await harness.runner.setResult(ProcessResult(exitCode: 0, output: "ok"))
        let nothing = await harness.sender.texts
        XCTAssertEqual(nothing, [])
        // 全文记在历史里，标明没发。
        let run = await harness.core.history.runs(of: "a.sh").first
        let messages = await harness.core.history.messages(in: run?.id ?? 0)
        XCTAssertEqual(messages.map(\.direction), [.muted])
        XCTAssertNil(messages.first?.problem)
        XCTAssertTrue(messages.first?.text.contains("坏了") ?? false)

        // 我发的命令、写错的命令，都照常回复。
        await harness.receive("a")
        await harness.receive("/没有这个")
        await harness.receive("a", from: Harness.friend)
        let replies = await harness.sender.sent
        XCTAssertEqual(replies.map(\.recipient), [Harness.owner.handle, Harness.owner.handle, Harness.friend.handle])
        XCTAssertEqual(replies.first?.text, "ok")

        // 自己设的提醒照常发。
        _ = try await harness.core.reminders.add("关火", at: Date(), for: Harness.owner.handle)
        for task in await harness.core.runDue(now: Date().addingTimeInterval(1)) { await task.value }
        let last = await harness.sender.texts.last
        XCTAssertEqual(last, "提醒：关火")
        let held = await harness.core.quiet.current.all?.count
        XCTAssertEqual(held, 1)
    }

    func testOneScriptOnly() async throws {
        let harness = try harness()
        await harness.core.quiet.mute("a.sh", until: nil)
        await harness.runner.setResult(ProcessResult(exitCode: 1, output: "坏了"))
        await harness.core.runNow(hourly, of: "a.sh")
        await harness.core.runNow(hourly, of: "b.sh")
        let texts = await harness.sender.texts
        XCTAssertEqual(texts, ["“b.sh”\n失败，退出码 1。\n坏了"])
    }

    func testEndsByItselfWithOneSummary() async throws {
        let harness = try harness()
        let end = Date().addingTimeInterval(600)
        await harness.core.quiet.mute(nil, until: end)
        _ = await harness.core.messenger.send("脚本自己发的", to: Harness.owner.handle, because: .unprompted(script: "a.sh"))
        await harness.runner.setResult(ProcessResult(exitCode: 1, output: ""))
        await harness.core.runNow(hourly, of: "b.sh")
        for task in await harness.core.runDue(now: end.addingTimeInterval(-1)) { await task.value }
        let before = await harness.sender.texts
        XCTAssertEqual(before, [])
        for task in await harness.core.runDue(now: end) { await task.value }
        for task in await harness.core.runDue(now: end.addingTimeInterval(1)) { await task.value }
        let after = await harness.sender.texts
        XCTAssertEqual(after.count, 1)
        XCTAssertTrue(after.first?.contains("期间有 2 条没发，其中 1 条失败") ?? false, after.first ?? "")
        // 之后恢复正常。
        await harness.core.runNow(hourly, of: "a.sh")
        let count = await harness.sender.sent.count
        XCTAssertEqual(count, 2)
        // 在 Mac 上结束也一样，没有东西要说时就不发。
        await harness.core.quiet.mute(nil, until: nil)
        await harness.core.unmute(nil)
        let same = await harness.sender.sent.count
        XCTAssertEqual(same, 2)
    }

    func testQuestionsStayOnTheMac() async throws {
        let harness = try harness { $0[script: "a.sh"].asksFirst = true }
        await harness.core.quiet.mute("a.sh", until: nil)
        // 定时的只在 Mac 上问。
        let scheduled = Task { await harness.core.runNow(self.hourly, of: "a.sh") }
        let first = try await harness.nextQuestion()
        XCTAssertNil(first.handle)
        _ = try await harness.core.questions.answer(first.id, ScriptParameter.yes)
        await scheduled.value
        let nothing = await harness.sender.texts
        XCTAssertEqual(nothing, [])
        // 别人发起、要问我的，也只在 Mac 上问。
        let theirs = Task { await harness.receive("a", from: Harness.friend) }
        let second = try await harness.nextQuestion(after: first.id)
        XCTAssertNil(second.handle)
        _ = try await harness.core.questions.answer(second.id, ScriptParameter.yes)
        await theirs.value
        // 我从 iPhone 上发起的，照常问到 iPhone 上。
        let mine = Task { await harness.receive("a") }
        let third = try await harness.nextQuestion(after: second.id)
        XCTAssertEqual(third.handle, Harness.owner.handle)
        try await waitUntil { await harness.sender.sent.last?.recipient == Harness.owner.handle }
        await harness.receive("是")
        await mine.value
        let texts = await harness.sender.sent.filter { $0.recipient == Harness.owner.handle }.map(\.text)
        XCTAssertEqual(texts.count, 2)
        XCTAssertEqual(texts.last, "ok")
    }
}
