import Foundation

public struct DraftError: LocalizedError, Equatable {
    public let message: String
    public var errorDescription: String? { message }
}

/// "定时任务"窗口里正在填的内容：做什么。和手机上发的指令互相转换。
public struct ActionDraft: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Identifiable, Sendable {
        case reminder, script, shell, status, ask

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .reminder: return "发提醒"
            case .script: return "运行脚本"
            case .shell: return "执行命令"
            case .status: return "查询"
            case .ask: return "问大模型"
            }
        }

        public var permission: Permission? {
            switch self {
            case .reminder: return nil
            case .script: return .script
            case .shell: return .shell
            case .status: return .query
            case .ask: return .ai
            }
        }
    }

    public static let queries: [(command: String, title: String)] = [
        ("/status", "状态总览"), ("/top", "占 CPU 的进程"), ("/apps", "打开的 app"), ("/ip", "网络地址")
    ]

    public var kind: Kind = .reminder
    /// 提醒内容、命令或问题。
    public var text = ""
    public var scriptName = ""
    public var scriptArguments = ""
    public var query = "/status"

    public init() {}

    /// 从已有的定时任务还原，用于修改。
    public init(action: String) {
        // 已经保存的内容不再动标点。
        switch CommandParser(fixSmartPunctuation: false).parse(action) {
        case .shell(let line):
            kind = .shell
            text = line
        case .runScript(let name, let arguments):
            kind = .script
            scriptName = name
            scriptArguments = arguments.map(ShellText.quote(_:)).joined(separator: " ")
        case .ask(let question):
            kind = .ask
            text = question
        case .status: (kind, query) = (.status, "/status")
        case .top: (kind, query) = (.status, "/top")
        case .apps: (kind, query) = (.status, "/apps")
        case .addresses: (kind, query) = (.status, "/ip")
        default:
            kind = .reminder
            text = action
        }
    }

    public func action() throws -> String {
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .reminder:
            guard !content.isEmpty else { throw DraftError(message: "还没写提醒内容。") }
            guard content.first != "/", content.first != "／" else { throw DraftError(message: "提醒内容不能以斜杠开头。") }
            return content
        case .script:
            guard !scriptName.isEmpty else { throw DraftError(message: "还没选脚本。") }
            guard ShellText.splitArguments(scriptArguments) != nil else { throw DraftError(message: "参数里的引号没有配对。") }
            let arguments = scriptArguments.trimmingCharacters(in: .whitespacesAndNewlines)
            return "/run \(ShellText.quote(scriptName))" + (arguments.isEmpty ? "" : " " + arguments)
        case .shell:
            guard !content.isEmpty else { throw DraftError(message: "还没写命令。") }
            return "/sh \(content)"
        case .status:
            return query
        case .ask:
            guard !content.isEmpty else { throw DraftError(message: "还没写问题。") }
            return "/ai \(content)"
        }
    }
}

/// "定时任务"窗口里正在填的内容：什么时候。
public struct ScheduleDraft: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Identifiable, Sendable {
        case once, every, daily, weekly, cron

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .once: return "只一次"
            case .every: return "每隔一段时间"
            case .daily: return "每天"
            case .weekly: return "每周"
            case .cron: return "cron"
            }
        }
    }

    public enum Unit: Int, CaseIterable, Identifiable, Sendable {
        case minutes = 60
        case hours = 3600
        case days = 86400

        public var id: Int { rawValue }

        public var title: String {
            switch self {
            case .minutes: return "分钟"
            case .hours: return "小时"
            case .days: return "天"
            }
        }
    }

    public var kind: Kind = .once
    /// "只一次"用它的日期和时间，"每天""每周"只用它的时间。
    public var date: Date
    public var amount = 1
    public var unit = Unit.hours
    /// 0 是周日，1 是周一。
    public var weekdays: Set<Int> = [1, 2, 3, 4, 5]
    public var cron = "0 9 * * 1-5"

    /// 默认是一小时后的整点。
    public init(now: Date = Date(), calendar: Calendar = .current) {
        let later = calendar.date(byAdding: .hour, value: 1, to: now) ?? now
        date = calendar.dateInterval(of: .hour, for: later)?.start ?? later
    }

    public init(spec: ScheduleSpec, now: Date = Date(), calendar: Calendar = .current) {
        self.init(now: now, calendar: calendar)
        switch spec {
        case .once(let moment):
            kind = .once
            date = moment
        case .every(let seconds):
            kind = .every
            unit = Unit.allCases.reversed().first { seconds % $0.rawValue == 0 } ?? .minutes
            amount = max(1, seconds / unit.rawValue)
        case .cron(let expression):
            kind = .cron
            cron = expression.source
            restoreSimpleForm(calendar: calendar, now: now)
        }
    }

    /// 像"30 8 * * 1,3"这样的 cron，还原成好懂的"每周一、三 8:30"。
    private mutating func restoreSimpleForm(calendar: Calendar, now: Date) {
        let fields = cron.split(separator: " ").map(String.init)
        guard fields.count == 5, let minute = Int(fields[0]), let hour = Int(fields[1]), fields[2] == "*", fields[3] == "*",
              let moment = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now)
        else { return }
        if fields[4] == "*" {
            kind = .daily
            date = moment
            return
        }
        let days = fields[4].split(separator: ",").map { Int($0) }
        guard !days.isEmpty, !days.contains(nil) else { return }
        kind = .weekly
        date = moment
        weekdays = Set(days.compactMap { $0 }.map { $0 % 7 })
    }

    public func spec(now: Date = Date(), calendar: Calendar = .current) throws -> ScheduleSpec {
        let clock = calendar.dateComponents([.hour, .minute], from: date)
        let (hour, minute) = (clock.hour ?? 0, clock.minute ?? 0)
        switch kind {
        case .once:
            // 界面上只能选到分钟，多出来的秒去掉。
            let moment = calendar.dateInterval(of: .minute, for: date)?.start ?? date
            guard moment > now else { throw DraftError(message: "这个时间已经过了。") }
            return .once(moment)
        case .every:
            guard amount >= 1, amount <= 10_000 else { throw DraftError(message: "间隔要在 1 到 10000 之间。") }
            return .every(seconds: amount * unit.rawValue)
        case .daily:
            return .cron(try CronExpression("\(minute) \(hour) * * *"))
        case .weekly:
            guard !weekdays.isEmpty else { throw DraftError(message: "至少选一天。") }
            let days = weekdays.sorted().map(String.init).joined(separator: ",")
            return .cron(try CronExpression("\(minute) \(hour) * * \(days)"))
        case .cron:
            return .cron(try CronExpression(cron))
        }
    }
}
