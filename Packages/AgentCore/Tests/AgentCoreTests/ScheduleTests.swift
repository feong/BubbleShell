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
        XCTAssertEqual(next, [loop.id: .init(now.addingTimeInterval(120))])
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
        XCTAssertEqual(next, [first.id: .init(now.addingTimeInterval(900)), second.id: .init(now.addingTimeInterval(3600))])
        // 暂停再恢复，从恢复时算起，暂停期间错过的不补。
        first.isPaused = true
        await scheduler.update(settings([first, second]), now: now.addingTimeInterval(400))
        let paused = await scheduler.collectDue(now: now.addingTimeInterval(1000))
        XCTAssertTrue(paused.isEmpty)
        first.isPaused = false
        await scheduler.update(settings([first, second]), now: now.addingTimeInterval(2000))
        next = await scheduler.nextRuns
        XCTAssertEqual(next[first.id], .init(now.addingTimeInterval(2600)))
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
        for (cron, words) in [
            ("* 15-20 * * 1-5", "周一到周五 15:00–21:00，每分钟"), ("*/5 9-17 * * *", "每天 9:00–18:00，每 5 分钟"),
            ("*/10 8 * * *", "每天 8:00–9:00，每 10 分钟"), ("0 9-18 * * 1-5", "周一到周五 9:00–18:00，每小时"),
            ("0 9,12,18 * * *", "每天 9:00、12:00、18:00"), ("0,30 9 * * 6,0", "周末 9:00、9:30"),
            ("* * * * *", "每分钟"), ("*/15 * * * *", "每 15 分钟"), ("0 * * * *", "每小时"), ("*/5 * * * 1-5", "周一到周五，每 5 分钟"),
            ("0 8 1 * *", "每月 1 日 8:00"), ("0 8 1,15 * *", "每月 1、15 日 8:00"),
            // 说不清楚的照原样写。
            ("0 0 13 * 5", "cron 0 0 13 * 5"), ("*/7 9-17 * * *", "cron */7 9-17 * * *"), ("* 9,18 * * *", "cron * 9,18 * * *"),
            ("0 8 * 1 *", "cron 0 8 * 1 *"), ("0 8 */2 * *", "cron 0 8 */2 * *")
        ] { XCTAssertEqual(try CronExpression(cron).summary, words, cron) }
        for (cron, words) in [
            ("* 15-20 * * 1-5", "周一到周五 每分钟"), ("*/5 9-17 * * *", "每 5 分钟"), ("5 9 * * *", "每天 9:05"), ("*/7 9-17 * * *", "cron */7 9-17 * * *")
        ] { XCTAssertEqual(try CronExpression(cron).brief, words, cron) }
    }

    // MARK: 脚本推迟下一次

    private func postpone(_ spec: ScheduleSpec, at start: String, by seconds: Int, now: String? = nil) async throws -> (Scheduler, ScriptSchedule, Date?) {
        let scheduler = Scheduler(file: nil, calendar: calendar)
        let schedule = ScriptSchedule(spec: spec)
        var interval = 60
        if case .every(let seconds) = spec { interval = seconds }
        await scheduler.update(settings([schedule]), now: date(start).addingTimeInterval(TimeInterval(-interval)))
        let due = await scheduler.collectDue(now: date(start).addingTimeInterval(1))
        let slot = try XCTUnwrap(due.first?.slot)
        let result = await scheduler.postpone(slot, by: seconds, now: now.map(date) ?? date(start).addingTimeInterval(4))
        return (scheduler, schedule, result)
    }

    func testPostponingOnlyAffectsTheNextRun() async throws {
        // 2027-01-04 是星期一。
        let (scheduler, schedule, date) = try await postpone(.cron(CronExpression("* 15-20 * * 1-5")), at: "2027-01-04 20:30", by: 300)
        XCTAssertEqual(date, self.date("2027-01-04 20:35"))
        var next = await scheduler.nextRuns[schedule.id]
        XCTAssertEqual(next, .init(self.date("2027-01-04 20:35"), original: self.date("2027-01-04 20:31")))
        // 这中间不运行，到点以后回到原来的节奏。
        for minute in 31...34 {
            let due = await scheduler.collectDue(now: self.date("2027-01-04 20:\(minute)").addingTimeInterval(2))
            XCTAssertTrue(due.isEmpty)
        }
        let due = await scheduler.collectDue(now: self.date("2027-01-04 20:35").addingTimeInterval(1))
        XCTAssertEqual(due.map(\.planned), [self.date("2027-01-04 20:35")])
        next = await scheduler.nextRuns[schedule.id]
        XCTAssertEqual(next, .init(self.date("2027-01-04 20:36")))
    }

    func testPostponingStaysInsideTheSchedule() async throws {
        // 今天的时间窗到 20:59，推到窗外就等下一次开始。
        let late = try await postpone(.cron(CronExpression("* 15-20 * * 1-5")), at: "2027-01-08 20:58", by: 300)
        XCTAssertEqual(late.2, date("2027-01-11 15:00"))
        // 两分钟一次的，不会落在单数的分钟上。
        let even = try await postpone(.cron(CronExpression("*/2 * * * *")), at: "2027-01-04 10:00", by: 300)
        XCTAssertEqual(even.2, date("2027-01-04 10:06"))
        let loop = try await postpone(.every(seconds: 60), at: "2027-01-04 10:00", by: 300)
        XCTAssertEqual(loop.2, date("2027-01-04 10:05"))
        let slow = try await postpone(.every(seconds: 120), at: "2027-01-04 10:00", by: 300)
        XCTAssertEqual(slow.2, date("2027-01-04 10:06"))
    }

    func testPostponingNeverMakesItEarlier() async throws {
        let (scheduler, schedule, date) = try await postpone(.every(seconds: 3600), at: "2027-01-04 10:00", by: 300)
        XCTAssertNil(date)
        let next = await scheduler.nextRuns[schedule.id]
        XCTAssertEqual(next, .init(self.date("2027-01-04 11:00")))
        // 只运行一次的，没有下一次可推。
        let once = try await postpone(.once(self.date("2027-01-04 10:00")), at: "2027-01-04 10:00", by: 300)
        XCTAssertNil(once.2)
    }

    /// 同一次里说了两遍，以后说的为准，所以也能收回来。
    func testTheLastWordWinsAndItCanBeCancelled() async throws {
        let (scheduler, schedule, _) = try await postpone(.every(seconds: 60), at: "2027-01-04 10:00", by: 3600)
        let slot = Scheduler.Slot(schedule: schedule.id, start: date("2027-01-04 10:00"))
        let now = date("2027-01-04 10:00").addingTimeInterval(5)
        let second = await scheduler.postpone(slot, by: 180, now: now)
        XCTAssertEqual(second, date("2027-01-04 10:03"))
        let back = await scheduler.postpone(slot, by: 60, now: now)
        XCTAssertNil(back)
        await scheduler.postpone(slot, by: 3600, now: now)
        await scheduler.cancelPostponement(of: schedule.id, now: now)
        var next = await scheduler.nextRuns[schedule.id]
        XCTAssertEqual(next, .init(date("2027-01-04 10:01")))
        // 原来的时间已经过了，就是再往后的第一次。
        await scheduler.postpone(slot, by: 3600, now: now)
        await scheduler.cancelPostponement(of: schedule.id, now: date("2027-01-04 10:07").addingTimeInterval(5))
        next = await scheduler.nextRuns[schedule.id]
        XCTAssertEqual(next, .init(date("2027-01-04 10:08")))
    }

    func testPostponementSurvivesRestartButNotAChangedSchedule() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let start = date("2027-01-04 10:00")
        var schedule = ScriptSchedule(spec: .every(seconds: 60))
        let first = Scheduler(file: file, calendar: calendar)
        await first.update(settings([schedule]), now: start.addingTimeInterval(-60))
        _ = await first.collectDue(now: start)
        await first.postpone(.init(schedule: schedule.id, start: start), by: 600, now: start)
        let second = Scheduler(file: file, calendar: calendar)
        let (seen, told) = AsyncStream.makeStream(of: [UUID: NextRun].self)
        await second.setObserver { told.yield($0) }
        await second.update(settings([schedule]), now: start.addingTimeInterval(120))
        told.finish()
        var next = await second.nextRuns[schedule.id]
        XCTAssertEqual(next, .init(start.addingTimeInterval(600), original: start.addingTimeInterval(60)))
        // 和存着的一样，界面也要知道。
        var shown: [UUID: NextRun] = [:]
        for await runs in seen { shown = runs }
        XCTAssertEqual(shown[schedule.id], next)
        schedule.spec = .every(seconds: 120)
        await second.update(settings([schedule]), now: start.addingTimeInterval(180))
        next = await second.nextRuns[schedule.id]
        XCTAssertEqual(next, .init(start.addingTimeInterval(300)))
    }

    /// 晚了一会儿才运行的，从真的开始时算起。
    func testLateRunsCountFromWhenTheyStarted() async throws {
        let scheduler = Scheduler(file: nil, calendar: calendar)
        let schedule = ScriptSchedule(spec: .every(seconds: 60))
        let start = date("2027-01-04 10:00")
        await scheduler.update(settings([schedule]), now: start.addingTimeInterval(-60))
        let due = await scheduler.collectDue(now: start.addingTimeInterval(200))
        XCTAssertEqual(due.first?.slot?.start, start.addingTimeInterval(200))
        XCTAssertEqual(due.first?.wasMissed, false)
    }
}
