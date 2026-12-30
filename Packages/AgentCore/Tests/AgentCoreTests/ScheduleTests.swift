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

    func testDueTasksAndMissedTasks() async throws {
        let scheduler = TaskScheduler(file: nil, calendar: calendar)
        let now = date("2027-01-01 10:00")
        _ = try await scheduler.add(owner: "a", chatGUID: nil, action: "一次", spec: .once(now.addingTimeInterval(60)), now: now)
        _ = try await scheduler.add(owner: "a", chatGUID: nil, action: "循环", spec: .every(seconds: 60), now: now)

        let early = try await scheduler.collectDue(now: now)
        XCTAssertTrue(early.isEmpty)
        let due = try await scheduler.collectDue(now: now.addingTimeInterval(61))
        XCTAssertEqual(due.map(\.task.action), ["一次", "循环"])
        XCTAssertEqual(due.map(\.wasMissed), [false, false])

        let left = await scheduler.list()
        XCTAssertEqual(left.map(\.action), ["循环"])
        XCTAssertEqual(left.first?.nextRun, now.addingTimeInterval(120))

        let late = try await scheduler.collectDue(now: now.addingTimeInterval(7200))
        XCTAssertEqual(late.map(\.wasMissed), [true])
    }

    func testOwnersOnlySeeTheirOwnTasks() async throws {
        let scheduler = TaskScheduler(file: nil)
        let task = try await scheduler.add(owner: "a", chatGUID: nil, action: "x", spec: .every(seconds: 60))
        let others = await scheduler.list(owner: "b")
        XCTAssertTrue(others.isEmpty)
        let removedByOther = try await scheduler.remove(task.id, owner: "b")
        XCTAssertNil(removedByOther)
        let removed = try await scheduler.remove(task.id, owner: "a")
        XCTAssertEqual(removed?.id, task.id)
    }

    func testTasksSurviveRestart() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let first = TaskScheduler(file: file)
        _ = try await first.add(owner: "a", chatGUID: "c", action: "/status", spec: .cron(try CronExpression("0 9 * * *")))
        _ = try await first.add(owner: "a", chatGUID: nil, action: "喝水", spec: .every(seconds: 3600))
        let second = TaskScheduler(file: file)
        try await second.load()
        let restored = await second.list()
        XCTAssertEqual(restored.map(\.action), ["/status", "喝水"])
        let added = try await second.add(owner: "a", chatGUID: nil, action: "z", spec: .every(seconds: 60))
        XCTAssertEqual(added.id, 3)
    }

    func testPausedTasksDoNotRun() async throws {
        let scheduler = TaskScheduler(file: nil)
        let now = Date()
        let task = try await scheduler.add(owner: "a", chatGUID: nil, action: "x", spec: .every(seconds: 60), now: now)
        _ = try await scheduler.setPaused(true, id: task.id)
        let due = try await scheduler.collectDue(now: now.addingTimeInterval(61))
        XCTAssertTrue(due.isEmpty)
        let resumed = try await scheduler.setPaused(false, id: task.id, now: now.addingTimeInterval(100))
        XCTAssertEqual(resumed?.nextRun, now.addingTimeInterval(160))
    }

    func testCronIsDescribedInPlainWords() throws {
        XCTAssertEqual(try CronExpression("5 9 * * *").summary, "每天 9:05")
        XCTAssertEqual(try CronExpression("30 18 * * 1-5").summary, "周一到周五 18:30")
        XCTAssertEqual(try CronExpression("0 8 * * 0,3").summary, "每周三、日 8:00")
        XCTAssertEqual(try CronExpression("*/10 8 * * *").summary, "cron */10 8 * * *")
        XCTAssertEqual(try CronExpression("0 8 1 * *").summary, "cron 0 8 1 * *")
    }
}
