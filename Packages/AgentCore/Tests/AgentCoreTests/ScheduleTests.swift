import XCTest
@testable import AgentCore

final class ScheduleTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    private func date(_ text: String) -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: text)!
    }

    private func next(_ cron: String, after start: String) throws -> Date? {
        try CronExpression(cron).next(after: date(start), calendar: calendar)
    }

    func testCronNextRun() throws {
        // 2027-01-01 是星期五。
        XCTAssertEqual(try next("0 9 * * 1-5", after: "2027-01-01 09:00"), date("2027-01-04 09:00"))
        XCTAssertEqual(try next("*/15 * * * *", after: "2027-01-01 10:07"), date("2027-01-01 10:15"))
        XCTAssertEqual(try next("30 8 1 * *", after: "2027-01-01 08:30"), date("2027-02-01 08:30"))
        XCTAssertEqual(try next("0 0 29 2 *", after: "2027-01-01 00:00"), date("2028-02-29 00:00"))
        XCTAssertEqual(try next("0 12 * * 7", after: "2027-01-01 00:00"), date("2027-01-03 12:00"))
        XCTAssertEqual(try next("0 0 13 * 5", after: "2027-01-01 01:00"), date("2027-01-08 00:00"))
        XCTAssertNil(try next("0 0 30 2 *", after: "2027-01-01 00:00"))
    }

    func testCronRejectsNonsense() {
        for bad in ["", "* * * *", "60 * * * *", "* 24 * * *", "* * 0 * *", "5-1 * * * *", "*/0 * * * *", "a * * * *", "1,,2 * * * *", "-5 * * * *"] {
            XCTAssertThrowsError(try CronExpression(bad), bad)
        }
    }

    func testIntervalKeepsItsRhythm() {
        let start = date("2027-01-01 10:00")
        let spec = ScheduleSpec.every(seconds: 600)
        XCTAssertEqual(spec.nextRun(afterScheduled: start, now: start.addingTimeInterval(5)), start.addingTimeInterval(600))
        XCTAssertEqual(spec.nextRun(afterScheduled: start, now: start.addingTimeInterval(3601)), start.addingTimeInterval(4200))
    }

    // MARK: 安排

    private func settings(_ schedules: [ScriptSchedule]) -> AppSettings {
        var settings = AppSettings()
        settings[script: "a.sh"].schedules = schedules
        return settings
    }

    func testDueAndMissed() async throws {
        let scheduler = Scheduler(file: nil, calendar: calendar)
        let now = date("2027-01-01 10:00")
        let once = ScriptSchedule(spec: .once(now.addingTimeInterval(60)))
        let loop = ScriptSchedule(spec: .every(seconds: 60), arguments: ["x"])
        await scheduler.update(settings([once, loop]), now: now)

        let early = await scheduler.collectDue(now: now)
        XCTAssertTrue(early.isEmpty)
        let due = await scheduler.collectDue(now: now.addingTimeInterval(61))
        XCTAssertEqual(due.map(\.schedule), [once, loop])
        XCTAssertEqual(due.map(\.wasMissed), [false, false])
        let next = await scheduler.nextRuns
        XCTAssertEqual(next, [loop.id: now.addingTimeInterval(120)])
        let late = await scheduler.collectDue(now: now.addingTimeInterval(7200))
        XCTAssertEqual(late.map(\.wasMissed), [true])
    }

    func testChangesOnlyAffectWhatChanged() async throws {
        let scheduler = Scheduler(file: nil, calendar: calendar)
        let now = date("2027-01-01 10:00")
        var first = ScriptSchedule(spec: .every(seconds: 3600))
        let second = ScriptSchedule(spec: .every(seconds: 3600))
        await scheduler.update(settings([first, second]), now: now)
        first.spec = .every(seconds: 600)
        await scheduler.update(settings([first, second]), now: now.addingTimeInterval(300))
        var next = await scheduler.nextRuns
        XCTAssertEqual(next, [first.id: now.addingTimeInterval(900), second.id: now.addingTimeInterval(3600)])
        // 暂停再恢复，从恢复时算起，暂停期间错过的不补。
        first.isPaused = true
        await scheduler.update(settings([first, second]), now: now.addingTimeInterval(400))
        let paused = await scheduler.collectDue(now: now.addingTimeInterval(1000))
        XCTAssertTrue(paused.isEmpty)
        first.isPaused = false
        await scheduler.update(settings([first, second]), now: now.addingTimeInterval(2000))
        next = await scheduler.nextRuns
        XCTAssertEqual(next[first.id], now.addingTimeInterval(2600))
    }

    func testDisabledScriptsAndTheMasterSwitch() async {
        let scheduler = Scheduler(file: nil)
        let now = Date()
        var changed = settings([ScriptSchedule(spec: .every(seconds: 60))])
        changed[script: "a.sh"].isEnabled = false
        await scheduler.update(changed, now: now)
        var due = await scheduler.collectDue(now: now.addingTimeInterval(100))
        XCTAssertTrue(due.isEmpty)
        changed[script: "a.sh"].isEnabled = true
        changed.general.runsSchedules = false
        await scheduler.update(changed, now: now)
        due = await scheduler.collectDue(now: now.addingTimeInterval(100))
        XCTAssertTrue(due.isEmpty)
    }

    func testMissedRunsAreNoticedAfterRestart() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let now = Date()
        let schedule = ScriptSchedule(spec: .every(seconds: 600))
        await Scheduler(file: file).update(settings([schedule]), now: now)
        let second = Scheduler(file: file)
        await second.update(settings([schedule]), now: now.addingTimeInterval(5000))
        let due = await second.collectDue(now: now.addingTimeInterval(5000))
        XCTAssertEqual(due.map(\.wasMissed), [true])
    }

    func testDurationsInPlainWords() {
        for (text, seconds) in [
            ("半小时", 1800), ("半个小时", 1800), ("一个半小时", 5400), ("两小时", 7200), ("十分钟", 600), ("二十五分钟", 1500),
            ("三 天", 259_200), ("1h30m", 5400), ("2小时", 7200)
        ] {
            XCTAssertEqual(ScheduleParser.duration(text), seconds, text)
        }
        for text in ["两", "十", "明天", "小时", "三只猫", ""] { XCTAssertNil(ScheduleParser.duration(text), text) }
    }

    func testReminderText() {
        let now = date("2027-01-01 10:00")
        func parse(_ text: String) -> String? {
            ScheduleParser.reminder(text, now: now, calendar: calendar).map { "\(Int($0.date.timeIntervalSince(now) / 60)) \($0.content)" }
        }
        XCTAssertEqual(parse("18:30 关 火"), "510 关 火")
        XCTAssertEqual(parse("明天 9：00 开会"), "1380 开会")
        XCTAssertEqual(parse("10分钟后 关火"), "10 关火")
        XCTAssertEqual(parse("1h30m 看烤箱"), "90 看烤箱")
        XCTAssertNil(parse("关火"))
        XCTAssertNil(parse(""))
    }

    func testRemindersAreStoredPerPersonAndSentOnce() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let now = Date()
        let store = ReminderStore(file: file)
        _ = try await store.add("晚的", at: now.addingTimeInterval(600), for: "a")
        let early = try await store.add("早的", at: now.addingTimeInterval(60), for: "b")
        let again = ReminderStore(file: file)
        let all = await again.list()
        XCTAssertEqual(all.map(\.text), ["早的", "晚的"])
        let notMine = try await again.remove(early.id, for: "a")
        XCTAssertNil(notMine)
        let due = await again.collectDue(now: now.addingTimeInterval(61))
        XCTAssertEqual(due.map(\.text), ["早的"])
        let none = await ReminderStore(file: file).collectDue(now: now.addingTimeInterval(61))
        XCTAssertTrue(none.isEmpty)
    }

    func testCronIsDescribedInPlainWords() throws {
        XCTAssertEqual(try CronExpression("5 9 * * *").summary, "每天 9:05")
        XCTAssertEqual(try CronExpression("30 18 * * 1-5").summary, "周一到周五 18:30")
        XCTAssertEqual(try CronExpression("0 8 * * 0,3").summary, "每周三、日 8:00")
        XCTAssertEqual(try CronExpression("*/10 8 * * *").summary, "cron */10 8 * * *")
        XCTAssertEqual(try CronExpression("0 8 1 * *").summary, "cron 0 8 1 * *")
    }
}
