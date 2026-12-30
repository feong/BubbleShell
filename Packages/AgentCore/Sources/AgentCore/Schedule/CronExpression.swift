import Foundation

public struct CronError: LocalizedError, Equatable {
    public let message: String
    public var errorDescription: String? { message }
}

/// 标准的五段 cron：分 时 日 月 星期。支持 * , - / ，星期里 0 和 7 都是周日。
public struct CronExpression: Equatable, Hashable, Sendable, Codable {
    public let source: String
    private let minutes: Set<Int>
    private let hours: Set<Int>
    private let days: Set<Int>
    private let months: Set<Int>
    private let weekdays: Set<Int>
    private let dayIsRestricted: Bool
    private let weekdayIsRestricted: Bool

    public init(_ source: String) throws {
        let fields = source.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count == 5 else {
            throw CronError(message: "cron 需要五段：分 时 日 月 星期，例如 0 9 * * 1-5")
        }
        self.source = fields.joined(separator: " ")
        minutes = try Self.parse(fields[0], range: 0...59, name: "分")
        hours = try Self.parse(fields[1], range: 0...23, name: "时")
        days = try Self.parse(fields[2], range: 1...31, name: "日")
        months = try Self.parse(fields[3], range: 1...12, name: "月")
        weekdays = try Set(Self.parse(fields[4], range: 0...7, name: "星期").map { $0 % 7 })
        dayIsRestricted = !fields[2].hasPrefix("*")
        weekdayIsRestricted = !fields[4].hasPrefix("*")
    }

    /// 每天或每周固定时间的，说成"每天 9:00""每周一、三 9:00"。其他的照原样写。
    public var summary: String {
        guard let minute = minutes.first, minutes.count == 1, let hour = hours.first, hours.count == 1,
              days.count == 31, !dayIsRestricted, months.count == 12
        else { return "cron \(source)" }
        let clock = String(format: "%d:%02d", hour, minute)
        if weekdays.count == 7 { return "每天 \(clock)" }
        if weekdays == [1, 2, 3, 4, 5] { return "周一到周五 \(clock)" }
        let names = [(1, "一"), (2, "二"), (3, "三"), (4, "四"), (5, "五"), (6, "六"), (0, "日")]
            .filter { weekdays.contains($0.0) }.map { $0.1 }
        return "每周\(names.joined(separator: "、")) \(clock)"
    }

    public init(from decoder: Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(source)
    }

    private static func parse(_ field: String, range: ClosedRange<Int>, name: String) throws -> Set<Int> {
        var values = Set<Int>()
        for part in field.split(separator: ",", omittingEmptySubsequences: false) {
            let pieces = part.split(separator: "/", omittingEmptySubsequences: false)
            guard pieces.count <= 2, let base = pieces.first, !base.isEmpty else {
                throw CronError(message: "cron 的“\(name)”写法不对：\(field)")
            }
            var step = 1
            if pieces.count == 2 {
                guard let value = Int(pieces[1]), (1...60).contains(value) else {
                    throw CronError(message: "cron 的“\(name)”步长不对：\(field)")
                }
                step = value
            }
            let bounds: ClosedRange<Int>
            if base == "*" {
                bounds = range
            } else {
                let ends = base.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
                guard let first = ends.first, let lower = first, range.contains(lower) else {
                    throw CronError(message: "cron 的“\(name)”要在 \(range.lowerBound) 到 \(range.upperBound) 之间：\(field)")
                }
                if ends.count == 1 {
                    // "5/15" 的意思是从 5 开始每 15 一次。
                    bounds = pieces.count == 2 ? lower...range.upperBound : lower...lower
                } else {
                    guard ends.count == 2, let upper = ends[1], upper >= lower, range.contains(upper) else {
                        throw CronError(message: "cron 的“\(name)”范围不对：\(field)")
                    }
                    bounds = lower...upper
                }
            }
            values.formUnion(stride(from: bounds.lowerBound, through: bounds.upperBound, by: step))
        }
        return values
    }

    /// date 之后的下一次。像 2 月 30 日这种永远不会到的时间返回 nil。
    public func next(after date: Date, calendar: Calendar = .current) -> Date? {
        guard let start = calendar.date(byAdding: .minute, value: 1, to: date),
              var candidate = calendar.dateInterval(of: .minute, for: start)?.start
        else { return nil }
        // 闰年 2 月 29 日最长隔 8 年。
        guard let limit = calendar.date(byAdding: .year, value: 9, to: date) else { return nil }

        while candidate < limit {
            let parts = calendar.dateComponents([.month, .day, .hour, .minute, .weekday], from: candidate)
            guard let month = parts.month, let day = parts.day, let hour = parts.hour,
                  let minute = parts.minute, let weekday = parts.weekday
            else { return nil }

            let jump: Calendar.Component
            if !months.contains(month) {
                jump = .month
            } else if !matchesDay(day: day, weekday: weekday - 1) {
                jump = .day
            } else if !hours.contains(hour) {
                jump = .hour
            } else if !minutes.contains(minute) {
                jump = .minute
            } else {
                return candidate
            }
            // 直接跳到下一个月、日、时或分的开头。
            guard let interval = calendar.dateInterval(of: jump, for: candidate), interval.end > candidate else { return nil }
            candidate = interval.end
        }
        return nil
    }

    /// 日和星期都写了限制时，满足一个就算，这是 cron 的老规矩。
    private func matchesDay(day: Int, weekday: Int) -> Bool {
        let dayMatches = days.contains(day)
        let weekdayMatches = weekdays.contains(weekday)
        if dayIsRestricted && weekdayIsRestricted { return dayMatches || weekdayMatches }
        return dayMatches && weekdayMatches
    }
}
