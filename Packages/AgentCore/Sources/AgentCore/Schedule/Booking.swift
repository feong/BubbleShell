import Foundation

/// 脚本自己约好的“过一会儿再运行一次”，参数是它当时写的。每个脚本最多一条。
public struct Booking: Codable, Equatable, Sendable {
    public var date: Date
    public var arguments: [String]
    /// 最初是谁发消息引起的。只记在历史里，不是要回复他。
    public var person: String?

    public init(_ date: Date, arguments: [String] = [], person: String? = nil) {
        self.date = date
        self.arguments = arguments
        self.person = person
    }
}

/// 接下来会按时间运行的。
public struct Upcoming: Equatable, Sendable {
    /// 每条定时的下一次。
    public var schedules: [UUID: NextRun] = [:]
    /// 脚本约好的，按文件名。
    public var bookings: [String: Booking] = [:]

    public init() {}
}

/// 现在有哪些在运行，决定到点的要不要等一等。
struct RunLoad: Sendable {
    /// 正在运行的脚本，试运行和面板刷新的不算。
    var running: Set<String> = []
    /// 其中哪些是约好的那次。
    var booked: Set<String> = []
    /// 还能同时运行几个。
    var room = Int.max
}
