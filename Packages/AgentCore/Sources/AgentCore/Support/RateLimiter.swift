import Foundation

/// 每个来源一分钟内最多多少次。
public struct RateLimiter: Sendable {
    private var history: [String: [Date]] = [:]
    private let window: TimeInterval

    public init(window: TimeInterval = 60) { self.window = window }

    public mutating func allow(_ key: String, limit: Int, now: Date = Date()) -> Bool {
        let cutoff = now.addingTimeInterval(-window)
        history = history.compactMapValues { dates in
            let recent = dates.filter { $0 > cutoff }
            return recent.isEmpty ? nil : recent
        }
        var recent = history[key] ?? []
        guard recent.count < limit else { return false }
        recent.append(now)
        history[key] = recent
        return true
    }
}
