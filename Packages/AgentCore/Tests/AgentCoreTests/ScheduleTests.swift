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
        XCTAssertEqual(due.map(\.slot?.schedule), [once.id, loop.id])
        XCTAssertEqual(due.map(\.arguments), [[], ["x"]])
        XCTAssertEqual(due.map(\.wasMissed), [false, false])
        let next = await scheduler.upcoming.schedules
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
        var next = await scheduler.upcoming.schedules
        XCTAssertEqual(next, [first.id: .init(now.addingTimeInterval(900)), second.id: .init(now.addingTimeInterval(3600))])
        // 暂停再恢复，从恢复时算起，暂停期间错过的不补。
        first.isPaused = true
        await scheduler.update(settings([first, second]), now: now.addingTimeInterval(400))
        let paused = await scheduler.collectDue(now: now.addingTimeInterval(1000))
        XCTAssertTrue(paused.isEmpty)
        first.isPaused = false
        await scheduler.update(settings([first, second]), now: now.addingTimeInterval(2000))
        next = await scheduler.upcoming.schedules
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
        var next = await scheduler.upcoming.schedules[schedule.id]
        XCTAssertEqual(next, .init(self.date("2027-01-04 20:35"), original: self.date("2027-01-04 20:31")))
        // 这中间不运行，到点以后回到原来的节奏。
        for minute in 31...34 {
            let due = await scheduler.collectDue(now: self.date("2027-01-04 20:\(minute)").addingTimeInterval(2))
            XCTAssertTrue(due.isEmpty)
        }
        let due = await scheduler.collectDue(now: self.date("2027-01-04 20:35").addingTimeInterval(1))
        XCTAssertEqual(due.map(\.planned), [self.date("2027-01-04 20:35")])
        next = await scheduler.upcoming.schedules[schedule.id]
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
        let next = await scheduler.upcoming.schedules[schedule.id]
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
        var next = await scheduler.upcoming.schedules[schedule.id]
        XCTAssertEqual(next, .init(date("2027-01-04 10:01")))
        // 原来的时间已经过了，就是再往后的第一次。
        await scheduler.postpone(slot, by: 3600, now: now)
        await scheduler.cancelPostponement(of: schedule.id, now: date("2027-01-04 10:07").addingTimeInterval(5))
        next = await scheduler.upcoming.schedules[schedule.id]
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
        let (seen, told) = AsyncStream.makeStream(of: Upcoming.self)
        await second.setObserver { told.yield($0) }
        await second.update(settings([schedule]), now: start.addingTimeInterval(120))
        told.finish()
        var next = await second.upcoming.schedules[schedule.id]
        XCTAssertEqual(next, .init(start.addingTimeInterval(600), original: start.addingTimeInterval(60)))
        // 和存着的一样，界面也要知道。
        var shown = Upcoming()
        for await upcoming in seen { shown = upcoming }
        XCTAssertEqual(shown.schedules[schedule.id], next)
        schedule.spec = .every(seconds: 120)
        await second.update(settings([schedule]), now: start.addingTimeInterval(180))
        next = await second.upcoming.schedules[schedule.id]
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

    // MARK: 脚本约自己过一会儿再运行

    private let window = "* 15-20 * * 1-5"

    /// 一条定时，在 now 的时候排好。
    private func prepared(_ cron: String, arguments: [String] = [], now: String) async throws -> (Scheduler, UUID) {
        let scheduler = Scheduler(file: nil, calendar: calendar)
        let schedule = ScriptSchedule(spec: .cron(try CronExpression(cron)), arguments: arguments)
        await scheduler.update(settings([schedule]), now: date(now))
        return (scheduler, schedule.id)
    }

    func testBookingRunsOnceOnTime() async throws {
        let scheduler = Scheduler(file: nil)
        let now = date("2027-01-04 22:00")
        await scheduler.update(AppSettings(), now: now)
        await scheduler.arrange("a.sh", after: 60, arguments: ["monitor", "a b", ""], person: "小明", now: now)
        let booking = Booking(now.addingTimeInterval(60), arguments: ["monitor", "a b", ""], person: "小明")
        let booked = await scheduler.upcoming.bookings
        XCTAssertEqual(booked, ["a.sh": booking])
        let early = await scheduler.collectDue(now: now.addingTimeInterval(59))
        XCTAssertEqual(early, [])
        let due = await scheduler.collectDue(now: now.addingTimeInterval(60))
        XCTAssertEqual(due, [.init(script: "a.sh", arguments: ["monitor", "a b", ""], planned: booking.date, booking: booking)])
        let again = await scheduler.collectDue(now: now.addingTimeInterval(61))
        XCTAssertEqual(again, [])
    }

    func testOnlyOneBookingPerScript() async throws {
        let scheduler = Scheduler(file: nil)
        let now = date("2027-01-04 22:00")
        for minute in 1...5 { await scheduler.arrange("a.sh", after: minute * 60, arguments: ["\(minute)"], now: now) }
        await scheduler.arrange("b.sh", after: 60, now: now)
        var bookings = await scheduler.upcoming.bookings
        XCTAssertEqual(bookings, ["a.sh": Booking(now.addingTimeInterval(300), arguments: ["5"]), "b.sh": Booking(now.addingTimeInterval(60))])
        await scheduler.rename("a.sh", to: "c.sh")
        await scheduler.cancelBooking(of: "b.sh")
        bookings = await scheduler.upcoming.bookings
        XCTAssertEqual(bookings, ["c.sh": Booking(now.addingTimeInterval(300), arguments: ["5"])])
    }

    func testTurningTheScriptOffCancelsItsBooking() async throws {
        let scheduler = Scheduler(file: nil)
        let now = date("2027-01-04 22:00")
        var settings = AppSettings()
        func book() async { for name in ["a.sh", "b.sh"] { await scheduler.arrange(name, after: 60, now: now) } }
        await book()
        settings[script: "a.sh"].isEnabled = false
        await scheduler.update(settings, now: now)
        var bookings = await scheduler.upcoming.bookings
        XCTAssertEqual(Array(bookings.keys), ["b.sh"])
        // 再打开，取消了的也不会回来。
        settings[script: "a.sh"].isEnabled = true
        await scheduler.update(settings, now: now)
        bookings = await scheduler.upcoming.bookings
        XCTAssertEqual(Array(bookings.keys), ["b.sh"])
        settings.general.runsSchedules = false
        await scheduler.update(settings, now: now)
        bookings = await scheduler.upcoming.bookings
        XCTAssertEqual(bookings, [:])
    }

    /// 定时错过了还有下一次，约好的只有这一次，所以要补上。
    func testBookingsSurviveRestartAndAreNeverMissed() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let now = date("2027-01-04 22:00")
        await Scheduler(file: nil, bookingsFile: file).arrange("a.sh", after: 900, arguments: ["关"], person: "小明", now: now)
        let second = Scheduler(file: nil, bookingsFile: file)
        await second.update(AppSettings(), now: now.addingTimeInterval(60))
        let booked = await second.upcoming.bookings["a.sh"]
        XCTAssertEqual(booked, Booking(now.addingTimeInterval(900), arguments: ["关"], person: "小明"))
        let due = await second.collectDue(now: now.addingTimeInterval(86400))
        XCTAssertEqual(due.map(\.arguments), [["关"]])
        XCTAssertEqual(due.map(\.wasMissed), [false])
        let third = await Scheduler(file: nil, bookingsFile: file).upcoming.bookings
        XCTAssertEqual(third, [:])
    }

    func testBookingsWaitForTheirTurn() async throws {
        let scheduler = Scheduler(file: nil)
        let now = date("2027-01-04 22:00")
        await scheduler.arrange("a.sh", after: 60, now: now)
        await scheduler.arrange("b.sh", after: 70, now: now)
        func collect(_ seconds: Int, _ load: RunLoad) async -> [String] {
            await scheduler.collectDue(now: now.addingTimeInterval(TimeInterval(seconds)), load: load).map(\.script)
        }
        // 还在运行的等它跑完，运行满了等空出来，一次只占空着的。
        let running = await collect(60, RunLoad(running: ["a.sh"], room: 3))
        XCTAssertEqual(running, [])
        let full = await collect(600, RunLoad(running: ["c.sh"], room: 0))
        XCTAssertEqual(full, [])
        let one = await collect(601, RunLoad(running: ["c.sh"], room: 1))
        XCTAssertEqual(one, ["a.sh"])
        let other = await collect(602, RunLoad())
        XCTAssertEqual(other, ["b.sh"])
    }

    /// 同一个脚本不会同时跑两个：要做的一样就只跑一次，不一样就一个接一个。
    func testMeetingTheSchedule() async throws {
        let now = date("2027-01-04 14:59")
        let due = date("2027-01-04 15:00").addingTimeInterval(1)
        let (same, _) = try await prepared(window, now: "2027-01-04 14:00")
        // 14:29 还不在时间段里，所以是另外约的，正好约在 15:00。
        await same.arrange("a.sh", after: 1860, now: date("2027-01-04 14:29"))
        let booked = await same.upcoming.bookings["a.sh"]
        XCTAssertEqual(booked, Booking(date("2027-01-04 15:00")))
        var runs = await same.collectDue(now: due)
        XCTAssertEqual(runs.map(\.arguments), [[]])
        XCTAssertNotNil(runs.first?.slot)
        var left = await same.upcoming.bookings
        XCTAssertEqual(left, [:])

        let (other, _) = try await prepared(window, now: "2027-01-04 14:00")
        await other.arrange("a.sh", after: 60, arguments: ["monitor"], now: now)
        runs = await other.collectDue(now: due)
        XCTAssertEqual(runs.map(\.arguments), [[]])
        runs = await other.collectDue(now: due.addingTimeInterval(1), load: RunLoad(running: ["a.sh"]))
        XCTAssertEqual(runs, [])
        runs = await other.collectDue(now: due.addingTimeInterval(2))
        XCTAssertEqual(runs.map(\.arguments), [["monitor"]])
        left = await other.upcoming.bookings
        XCTAssertEqual(left, [:])

        // 反过来，约好的还在跑，定时等它跑完，不会因此跳过；等太久了也不说成是 Mac 在睡眠。
        let busy = RunLoad(running: ["a.sh"], booked: ["a.sh"])
        runs = await other.collectDue(now: due.addingTimeInterval(62), load: busy)
        XCTAssertEqual(runs, [])
        runs = await other.collectDue(now: due.addingTimeInterval(70))
        XCTAssertEqual(runs.map(\.wasMissed), [false])
        runs = await other.collectDue(now: due.addingTimeInterval(1000), load: busy)
        XCTAssertEqual(runs.map(\.wasMissed), [false])
        runs = await other.collectDue(now: due.addingTimeInterval(9000))
        XCTAssertEqual(runs.map(\.wasMissed), [true])
    }

    func testBookingFromAScheduledRun() async throws {
        // 每分钟一次的，和以前一样是推迟，时间段最后一次说的也不会跑到外面去。
        let (often, id) = try await prepared(window, now: "2027-01-08 20:58")
        let last = date("2027-01-08 20:59")
        let slot = Scheduler.Slot(schedule: id, start: last)
        _ = await often.collectDue(now: last)
        await often.arrange("a.sh", after: 300, from: slot, now: last.addingTimeInterval(3))
        var upcoming = await often.upcoming
        XCTAssertEqual(upcoming.schedules[id], .init(date("2027-01-11 15:00")))
        XCTAssertEqual(upcoming.bookings, [:])
        // 带了参数的另外约，定时照常。
        await often.arrange("a.sh", after: 300, arguments: ["monitor"], from: slot, now: last.addingTimeInterval(3))
        upcoming = await often.upcoming
        XCTAssertEqual(upcoming.schedules[id], .init(date("2027-01-11 15:00")))
        XCTAssertEqual(upcoming.bookings["a.sh"], Booking(last.addingTimeInterval(303), arguments: ["monitor"]))

        // 每天一次的，5 分钟后再来是多跑一次，不是推迟。
        let (daily, backup) = try await prepared("0 3 * * *", arguments: ["全部"], now: "2027-01-08 02:00")
        let night = date("2027-01-08 03:00")
        _ = await daily.collectDue(now: night)
        let at = Scheduler.Slot(schedule: backup, start: night)
        await daily.arrange("a.sh", after: 300, arguments: ["全部"], from: at, now: night.addingTimeInterval(20))
        upcoming = await daily.upcoming
        XCTAssertEqual(upcoming.schedules[backup], .init(date("2027-01-09 03:00")))
        XCTAssertEqual(upcoming.bookings["a.sh"], Booking(night.addingTimeInterval(320), arguments: ["全部"]))
        // 说得比一天还长，就是推迟。
        await daily.cancelBooking(of: "a.sh")
        await daily.arrange("a.sh", after: 2 * 86400, from: at, now: night.addingTimeInterval(20))
        upcoming = await daily.upcoming
        XCTAssertEqual(upcoming.schedules[backup], .init(date("2027-01-10 03:00"), original: date("2027-01-09 03:00")))
        XCTAssertEqual(upcoming.bookings, [:])

        // 运行的时候这条定时删掉了，就不用再来。
        await daily.update(settings([]), now: night.addingTimeInterval(30))
        await daily.arrange("a.sh", after: 300, from: at, now: night.addingTimeInterval(40))
        upcoming = await daily.upcoming
        XCTAssertEqual(upcoming, Upcoming())
    }

    /// 自己点的、发消息运行的：在定时的时间段里推迟它，到时候在外面就另外约。
    func testBookingFromOtherRuns() async throws {
        func arrange(_ seconds: Int, _ arguments: [String] = [], at now: String) async throws -> (next: NextRun?, booking: Booking?) {
            // 2027-01-04 是星期一。
            let (scheduler, id) = try await prepared(window, now: now)
            await scheduler.arrange("a.sh", after: seconds, arguments: arguments, now: date(now).addingTimeInterval(20))
            let upcoming = await scheduler.upcoming
            return (upcoming.schedules[id], upcoming.bookings["a.sh"])
        }
        let inside = try await arrange(300, at: "2027-01-04 16:00")
        XCTAssertEqual(inside.next, .init(date("2027-01-04 16:05"), original: date("2027-01-04 16:01")))
        XCTAssertNil(inside.booking)
        let evening = try await arrange(300, at: "2027-01-04 22:00")
        XCTAssertEqual(evening.next, .init(date("2027-01-05 15:00")))
        XCTAssertEqual(evening.booking, Booking(date("2027-01-04 22:05").addingTimeInterval(20)))
        // 快到点了，接到定时上；跨过去的，到时候在外面。
        let start = try await arrange(60, at: "2027-01-04 14:59")
        XCTAssertEqual(start.next, .init(date("2027-01-04 15:00")))
        XCTAssertNil(start.booking)
        let end = try await arrange(300, at: "2027-01-04 20:58")
        XCTAssertEqual(end.next, .init(date("2027-01-04 20:59")))
        XCTAssertEqual(end.booking, Booking(date("2027-01-04 21:03").addingTimeInterval(20)))
        let before = try await arrange(3600, at: "2027-01-04 14:30")
        XCTAssertEqual(before.next, .init(date("2027-01-04 15:00")))
        XCTAssertEqual(before.booking, Booking(date("2027-01-04 15:30").addingTimeInterval(20)))
        // 参数不一样的，是另一件事。
        let other = try await arrange(300, ["monitor"], at: "2027-01-04 16:00")
        XCTAssertEqual(other.next, .init(date("2027-01-04 16:01")))
        XCTAssertEqual(other.booking, Booking(date("2027-01-04 16:05").addingTimeInterval(20), arguments: ["monitor"]))
    }

    func testClearTakesBackEverythingSaid() async throws {
        let (scheduler, id) = try await prepared(window, now: "2027-01-04 16:00")
        let now = date("2027-01-04 16:00").addingTimeInterval(20)
        await scheduler.arrange("a.sh", after: 3600, now: now)
        await scheduler.arrange("a.sh", after: 60, arguments: ["monitor"], now: now)
        await scheduler.arrange("b.sh", after: 60, now: now)
        // 推迟定时不动已经约好的。
        await scheduler.arrange("a.sh", after: 1800, now: now)
        var upcoming = await scheduler.upcoming
        XCTAssertEqual(upcoming.schedules[id], .init(date("2027-01-04 16:30"), original: date("2027-01-04 16:01")))
        XCTAssertEqual(upcoming.bookings["a.sh"]?.arguments, ["monitor"])
        await scheduler.forgetArranged("a.sh", now: now)
        upcoming = await scheduler.upcoming
        XCTAssertEqual(upcoming.schedules[id], .init(date("2027-01-04 16:01")))
        XCTAssertEqual(Array(upcoming.bookings.keys), ["b.sh"])
    }

    func testShortestGap() throws {
        let start = date("2027-01-08 20:59")
        for (cron, gap) in [(window, 60), ("0 3 * * *", 86400), ("0,30 9 * * *", 1800), ("0 * * * *", 3600), ("0 9 * * 1", 604_800)] as [(String, TimeInterval)] {
            XCTAssertEqual(ScheduleSpec.cron(try CronExpression(cron)).shortestGap(from: start, calendar: calendar), gap, cron)
        }
        XCTAssertEqual(ScheduleSpec.every(seconds: 90).shortestGap(from: start), 90)
        XCTAssertNil(ScheduleSpec.once(start).shortestGap(from: start))
    }
}
