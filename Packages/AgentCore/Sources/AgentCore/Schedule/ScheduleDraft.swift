import Foundation

/// 编辑定时的窗口里正在填的内容。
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
            guard moment > now else { throw ReasonError("这个时间已经过了。") }
            return .once(moment)
        case .every:
            guard amount >= 1, amount <= 10_000 else { throw ReasonError("间隔要在 1 到 10000 之间。") }
            return .every(seconds: amount * unit.rawValue)
        case .daily:
            return .cron(try CronExpression("\(minute) \(hour) * * *"))
        case .weekly:
            guard !weekdays.isEmpty else { throw ReasonError("至少选一天。") }
            let days = weekdays.sorted().map(String.init).joined(separator: ",")
            return .cron(try CronExpression("\(minute) \(hour) * * \(days)"))
        case .cron:
            return .cron(try CronExpression(cron))
        }
    }
}
