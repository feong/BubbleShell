import Foundation

/// 什么时候跑。
public enum ScheduleSpec: Codable, Equatable, Sendable {
    case once(Date)
    case every(seconds: Int)
    case cron(CronExpression)

    public func firstRun(after now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .once(let date): return date
        case .every(let seconds): return now.addingTimeInterval(TimeInterval(seconds))
        case .cron(let expression): return expression.next(after: now, calendar: calendar)
        }
    }

    /// 跑完一次之后的下一次。按原来的节奏往后排，不因为执行耗时而漂移。
    public func nextRun(afterScheduled scheduled: Date, now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .once:
            return nil
        case .every(let seconds):
            let interval = TimeInterval(max(1, seconds))
            let missed = max(0, floor(now.timeIntervalSince(scheduled) / interval))
            return scheduled.addingTimeInterval((missed + 1) * interval)
        case .cron(let expression):
            return expression.next(after: max(now, scheduled), calendar: calendar)
        }
    }

    /// 还按原来的节奏，date 或以后的第一次。scheduled 是已经排好的一次，间隔从它往后数。
    func run(notBefore date: Date, afterScheduled scheduled: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .once:
            return nil
        case .every(let seconds):
            let interval = TimeInterval(max(1, seconds))
            // 减一点点，免得小数算出来的 5.0000001 变成 6。
            let steps = max(0, (date.timeIntervalSince(scheduled) / interval - 0.001).rounded(.up))
            return scheduled.addingTimeInterval(steps * interval)
        case .cron(let expression):
            return expression.next(after: max(date, scheduled).addingTimeInterval(-1), calendar: calendar)
        }
    }

    /// 最密的时候隔多久一次。只运行一次的没有。一天里疏密不一样的，看接下来的几次。
    func shortestGap(from date: Date, calendar: Calendar = .current) -> TimeInterval? {
        switch self {
        case .once: return nil
        case .every(let seconds): return TimeInterval(max(1, seconds))
        case .cron(let expression):
            var runs: [Date] = []
            while runs.count < 6, let next = expression.next(after: runs.last ?? date, calendar: calendar) { runs.append(next) }
            return zip(runs.dropFirst(), runs).map { $0.timeIntervalSince($1) }.min()
        }
    }

    public var summary: String {
        switch self {
        case .once(let date): return ScheduleParser.format(date)
        case .every(let seconds): return "每 \(ScheduleParser.describe(seconds: seconds))"
        case .cron(let expression): return expression.summary
        }
    }

    /// 列表里用的，更短。
    public var brief: String {
        if case .cron(let expression) = self { return expression.brief }
        return summary
    }
}

public struct ScheduleParseError: LocalizedError, Equatable {
    public let message: String
    public var errorDescription: String? { message }
}

public enum ScheduleParser {
    public static let minimumInterval = 60

    /// 解析 30s、10m、2h、1d、1h30m，以及"10分钟""两小时""半小时"这样的写法，返回秒数。
    public static func duration(_ text: String) -> Int? {
        let units: [(names: [String], seconds: Int)] = [
            (["seconds", "second", "sec", "s", "秒钟", "秒"], 1),
            (["minutes", "minute", "mins", "min", "m", "分钟", "分"], 60),
            (["hours", "hour", "hrs", "hr", "h", "个小时", "小时", "时"], 3600),
            (["days", "day", "d", "天", "日"], 86400)
        ]
        var rest = Substring(arabic(text.lowercased().filter { !$0.isWhitespace }))
        guard !rest.isEmpty else { return nil }
        var total = 0
        while !rest.isEmpty {
            let digits = rest.prefix { ("0"..."9").contains($0) }
            guard let value = Int(digits), value <= 100_000 else { return nil }
            rest = rest.dropFirst(digits.count)
            // 先比长的单位名，"min" 才不会被当成 "m"。
            let candidates = units
                .flatMap { unit in unit.names.map { (name: $0, seconds: unit.seconds) } }
                .sorted { $0.name.count > $1.name.count }
            guard let unit = candidates.first(where: { rest.hasPrefix($0.name) }) else { return nil }
            total += value * unit.seconds
            rest = rest.dropFirst(unit.name.count)
        }
        return total > 0 ? total : nil
    }

    /// 把"两小时""三十分钟""一个半小时"里的汉字换成数字，只认到九十九。
    private static func arabic(_ text: String) -> String {
        var text = text
        for (words, plain) in [("个半小时", "小时30分钟"), ("半个小时", "30分钟"), ("半小时", "30分钟"), ("半天", "12小时")] {
            text = text.replacingOccurrences(of: words, with: plain)
        }
        let values: [Character: Int] = ["一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        var result = ""
        var rest = Substring(text)
        while let first = rest.first {
            guard values[first] != nil || first == "十" else {
                result.append(first)
                rest = rest.dropFirst()
                continue
            }
            var number = values[first] ?? 1
            if first != "十" { rest = rest.dropFirst() }
            if rest.first == "十" {
                rest = rest.dropFirst()
                number *= 10
                if let last = rest.first.flatMap({ values[$0] }) {
                    number += last
                    rest = rest.dropFirst()
                }
            }
            result += String(number)
        }
        return result
    }

    /// 从一句话开头取出时间点，返回时间和剩下的内容。
    /// 支持 18:30、明天 9:00、2027-01-02 09:00。只写时间而今天已经过了，就算明天。
    public static func moment(
        _ text: String, now: Date = Date(), calendar: Calendar = .current
    ) -> (date: Date, rest: String)? {
        var words = text.split(maxSplits: 2, whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first else { return nil }

        var day = calendar.startOfDay(for: now)
        var dayWasGiven = true
        switch first {
        case "今天", "today":
            words.removeFirst()
        case "明天", "tomorrow":
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            day = next
            words.removeFirst()
        case "后天":
            guard let next = calendar.date(byAdding: .day, value: 2, to: day) else { return nil }
            day = next
            words.removeFirst()
        default:
            if let explicit = date(first, calendar: calendar) {
                day = explicit
                words.removeFirst()
            } else {
                dayWasGiven = false
            }
        }

        guard let clock = words.first, let (hour, minute) = time(clock),
              var result = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
        else { return nil }
        words.removeFirst()

        if result <= now {
            guard !dayWasGiven, let next = calendar.date(byAdding: .day, value: 1, to: result) else { return nil }
            result = next
        }
        return (result, words.joined(separator: " "))
    }

    /// 拆开一句提醒，例如"明天 9:00 开会""10分钟后 关火""10m 关火"，返回时间和内容。
    public static func reminder(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> (date: Date, content: String)? {
        if let (date, rest) = moment(text, now: now, calendar: calendar) { return (date, rest) }
        let words = text.split(maxSplits: 1, whereSeparator: \.isWhitespace).map(String.init)
        guard var delay = words.first else { return nil }
        for suffix in ["之后", "以后", "后"] where delay.hasSuffix(suffix) {
            delay.removeLast(suffix.count)
            break
        }
        return duration(delay).map { (now.addingTimeInterval(TimeInterval($0)), words.count > 1 ? words[1] : "") }
    }

    /// 解析 9:05、09：05（全角冒号）。
    public static func time(_ text: String) -> (hour: Int, minute: Int)? {
        let parts = text.replacingOccurrences(of: "：", with: ":").split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].count == 2,
              let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0...23).contains(hour), (0...59).contains(minute)
        else { return nil }
        return (hour, minute)
    }

    private static func date(_ text: String, calendar: Calendar) -> Date? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2], year >= 2000 else { return nil }
        let components = DateComponents(year: year, month: month, day: day)
        guard let result = calendar.date(from: components) else { return nil }
        // 2 月 30 日会被日历顺延成 3 月，这里认作写错。
        let check = calendar.dateComponents([.year, .month, .day], from: result)
        guard check.year == year, check.month == month, check.day == day else { return nil }
        return result
    }

    public static func describe(seconds: Int) -> String {
        if seconds % 86400 == 0 { return "\(seconds / 86400) 天" }
        if seconds % 3600 == 0 { return "\(seconds / 3600) 小时" }
        if seconds % 60 == 0 { return "\(seconds / 60) 分钟" }
        return "\(seconds) 秒"
    }

    public static func format(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: date)
    }
}
