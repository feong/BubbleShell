import XCTest
@testable import AgentCore

final class CommandTests: XCTestCase {
    private let parser = CommandParser()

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

    func testBasicCommands() {
        XCTAssertEqual(parser.parse("/status"), .status)
        XCTAssertEqual(parser.parse("／状态"), .status)
        XCTAssertEqual(parser.parse(" /Help "), .help)
        XCTAssertEqual(parser.parse("今天天气怎么样"), .plainText("今天天气怎么样"))
        XCTAssertEqual(parser.parse("/kill 3"), .killJob(3))
        XCTAssertEqual(parser.parse("/del #12"), .deleteTask(12))
        guard case .invalid = parser.parse("/nothing") else { return XCTFail("应该认不出来") }
        guard case .invalid = parser.parse("/kill abc") else { return XCTFail("编号应该是数字") }
        guard case .invalid = parser.parse("/sh") else { return XCTFail("缺命令") }
    }

    func testShellUndoesSmartPunctuation() {
        XCTAssertEqual(parser.parse("/sh echo “hi” —help ‘a’"), .shell("echo \"hi\" --help 'a'"))
        XCTAssertEqual(CommandParser(fixSmartPunctuation: false).parse("/sh echo “hi”"), .shell("echo “hi”"))
        XCTAssertEqual(parser.parse("/sh echo 1\necho 2"), .shell("echo 1\necho 2"))
    }

    func testRunArguments() {
        XCTAssertEqual(parser.parse("/run 备份 “a b” c"), .runScript(name: "备份", arguments: ["a b", "c"]))
        guard case .invalid = parser.parse("/run x \"a") else { return XCTFail("引号没配对") }
        XCTAssertEqual(ShellText.splitArguments(#"a\ b '' "c'd""#), ["a b", "", "c'd"])
    }

    func testStripsTerminalCodes() {
        XCTAssertEqual(ShellText.stripControlSequences("\u{1B}[31m红\u{1B}[0m\r\n完\u{07}"), "红\n完")
    }

    func testAtPicksTodayOrTomorrow() {
        let now = date("2027-01-01 12:00")
        XCTAssertEqual(parser.parse("/at 18:30 /run 备份", now: now, calendar: calendar),
                       .schedule(.once(date("2027-01-01 18:30")), action: "/run 备份"))
        XCTAssertEqual(parser.parse("/at 9：00 开会", now: now, calendar: calendar),
                       .schedule(.once(date("2027-01-02 09:00")), action: "开会"))
        XCTAssertEqual(parser.parse("/at 明天 9:00 /sh ls -la", now: now, calendar: calendar),
                       .schedule(.once(date("2027-01-02 09:00")), action: "/sh ls -la"))
        XCTAssertEqual(parser.parse("/at 2027-03-05 08:15 交报告", now: now, calendar: calendar),
                       .schedule(.once(date("2027-03-05 08:15")), action: "交报告"))
        guard case .invalid = parser.parse("/at 今天 9:00 晚了", now: now, calendar: calendar) else { return XCTFail("时间已过") }
        guard case .invalid = parser.parse("/at 2027-02-30 9:00 x", now: now, calendar: calendar) else { return XCTFail("没有这一天") }
    }

    func testIntervals() {
        let now = date("2027-01-01 12:00")
        XCTAssertEqual(parser.parse("/in 10m 关火", now: now), .schedule(.once(now.addingTimeInterval(600)), action: "关火"))
        XCTAssertEqual(parser.parse("/every 1h30m /status"), .schedule(.every(seconds: 5400), action: "/status"))
        XCTAssertEqual(parser.parse("/every 2小时 /status"), .schedule(.every(seconds: 7200), action: "/status"))
        guard case .invalid = parser.parse("/every 5s /status") else { return XCTFail("太频繁") }
        guard case .invalid = parser.parse("/every 1h") else { return XCTFail("缺内容") }
        guard case .invalid = parser.parse("/every 1h /every 1h /status") else { return XCTFail("不能嵌套") }
    }

    func testCronCommands() throws {
        XCTAssertEqual(parser.parse("/daily 9:05 /status"), .schedule(.cron(try CronExpression("5 9 * * *")), action: "/status"))
        let expected = Command.schedule(.cron(try CronExpression("0 9 * * 1-5")), action: "/run 日报 a")
        XCTAssertEqual(parser.parse("/cron 0 9 * * 1-5 /run 日报 a"), expected)
        XCTAssertEqual(parser.parse("/cron “0 9 * * 1-5” /run 日报 a"), expected)
        guard case .invalid = parser.parse("/cron 0 25 * * * /status") else { return XCTFail("没有 25 点") }
    }

    func testPermissions() {
        XCTAssertEqual(Command.shell("ls").requiredPermission, .shell)
        XCTAssertEqual(Command.ask("x").requiredPermission, .ai)
        XCTAssertNil(Command.help.requiredPermission)
    }

    func testHelpOnlyShowsWhatIsAllowed() {
        let text = HelpText.make(for: [.query], plainTextGoesToAI: false)
        XCTAssertTrue(text.contains("/status"))
        XCTAssertFalse(text.contains("/sh"))
        XCTAssertFalse(text.contains("/ai"))
    }
}
