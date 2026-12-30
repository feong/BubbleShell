import XCTest
@testable import AgentCore

final class DraftTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    /// 2027-01-01 12:00，北京时间，星期五。
    private let now = Date(timeIntervalSince1970: 1_798_776_000)

    func testActionsRoundTrip() throws {
        for action in ["喝水", "/sh df -h | tail -1", "/run 备份.sh", "/run \"我的 脚本.sh\" a \"b c\"", "/status", "/ip", "/ai 今天星期几"] {
            XCTAssertEqual(try ActionDraft(action: action).action(), action)
        }
    }

    func testActionProblems() {
        var draft = ActionDraft()
        XCTAssertThrowsError(try draft.action())
        draft.text = "/sh rm"
        XCTAssertThrowsError(try draft.action())
        draft.kind = .script
        XCTAssertThrowsError(try draft.action())
        draft.scriptName = "a.sh"
        draft.scriptArguments = "\"没配对"
        XCTAssertThrowsError(try draft.action())
    }

    func testQuotingSurvivesSplitting() {
        let arguments = ["a", "", "b c", "it's", "say \"hi\"", "back\\slash", "中文 空格"]
        XCTAssertEqual(ShellText.splitArguments(arguments.map(ShellText.quote(_:)).joined(separator: " ")), arguments)
    }

    func testSchedules() throws {
        var draft = ScheduleDraft(now: now, calendar: calendar)
        XCTAssertEqual(draft.date, now.addingTimeInterval(3600))
        XCTAssertEqual(try draft.spec(now: now, calendar: calendar), .once(now.addingTimeInterval(3600)))

        draft.kind = .daily
        XCTAssertEqual(try draft.spec(now: now, calendar: calendar), .cron(try CronExpression("0 13 * * *")))
        draft.kind = .weekly
        draft.weekdays = [0, 3]
        XCTAssertEqual(try draft.spec(now: now, calendar: calendar), .cron(try CronExpression("0 13 * * 0,3")))
        draft.weekdays = []
        XCTAssertThrowsError(try draft.spec(now: now, calendar: calendar))
        draft.kind = .every
        draft.amount = 90
        draft.unit = .minutes
        XCTAssertEqual(try draft.spec(now: now, calendar: calendar), .every(seconds: 5400))
        draft.amount = 0
        XCTAssertThrowsError(try draft.spec(now: now, calendar: calendar))
        draft.kind = .once
        draft.date = now.addingTimeInterval(-60)
        XCTAssertThrowsError(try draft.spec(now: now, calendar: calendar))
    }

    func testExistingSchedulesOpenInTheirSimpleForm() throws {
        func kind(_ spec: ScheduleSpec) -> ScheduleDraft { ScheduleDraft(spec: spec, now: now, calendar: calendar) }
        XCTAssertEqual(kind(.every(seconds: 7200)).amount, 2)
        XCTAssertEqual(kind(.every(seconds: 7200)).unit, .hours)
        XCTAssertEqual(kind(.cron(try CronExpression("5 9 * * *"))).kind, .daily)
        let weekly = kind(.cron(try CronExpression("30 8 * * 1,7")))
        XCTAssertEqual(weekly.kind, .weekly)
        XCTAssertEqual(weekly.weekdays, [0, 1])
        XCTAssertEqual(kind(.cron(try CronExpression("0 9 * * 1-5"))).kind, .cron)
        XCTAssertEqual(kind(.cron(try CronExpression("*/5 * * * *"))).kind, .cron)
    }

    func testCreatingAndImportingScripts() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = ScriptLibrary(directory: directory)

        let created = try library.create(named: "备份")
        XCTAssertEqual(created.lastPathComponent, "备份.sh")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: created.path))
        XCTAssertEqual(library.list().map(\.summary), ["这一行会显示为脚本说明"])
        XCTAssertThrowsError(try library.create(named: "备份"))
        for bad in ["", "  ", "../x", "a/b", ".hidden"] { XCTAssertThrowsError(try library.create(named: bad), bad) }

        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).py")
        try Data("print(1)".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        try library.add(copying: outside)
        XCTAssertEqual(library.list().count, 2)
        XCTAssertThrowsError(try library.add(copying: outside))
    }
}
