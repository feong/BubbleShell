import Foundation

/// 算出每条定时的下一次。定时本身在设置里，这里只管时间，另存一个文件，app 关着时错过的才认得出来。
public actor Scheduler {
    public struct Due: Equatable, Sendable {
        public var script: String
        public var schedule: ScriptSchedule
        public var planned: Date
        /// Mac 当时在睡眠或 app 没开，已经错过太久，不再运行。
        public var wasMissed: Bool
    }

    private struct State: Codable, Equatable {
        var spec: ScheduleSpec
        /// nil 表示不会再运行了，例如只一次的已经过去。
        var next: Date?
    }

    private struct Item {
        var script: String
        var schedule: ScriptSchedule
    }

    private let file: URL?
    private let calendar: Calendar
    /// 晚了这么久以内仍然运行，再久就算错过。
    private let grace: TimeInterval
    private var items: [Item] = []
    private var states: [String: State] = [:]
    private var observer: (@Sendable ([UUID: Date]) -> Void)?

    public init(file: URL?, calendar: Calendar = .current, grace: TimeInterval = 300) {
        self.file = file
        self.calendar = calendar
        self.grace = grace
        if let file, let saved = try? JSONFile.load([String: State].self, from: file) { states = saved }
    }

    public func setObserver(_ observer: (@Sendable ([UUID: Date]) -> Void)?) {
        self.observer = observer
        observer?(nextRuns)
    }

    public var nextRuns: [UUID: Date] {
        var result: [UUID: Date] = [:]
        for item in items { result[item.schedule.id] = states[item.schedule.id.uuidString]?.next }
        return result
    }

    /// 设置变了就对一遍：没变的保持原来的下一次，新的、改过的、刚恢复的从现在算起。
    public func update(_ settings: AppSettings, now: Date = Date()) {
        items = !settings.general.runsSchedules ? [] : settings.scripts.sorted { $0.key < $1.key }.flatMap { name, script in
            script.isEnabled ? script.schedules.filter { !$0.isPaused }.map { Item(script: name, schedule: $0) } : []
        }
        var kept: [String: State] = [:]
        for item in items {
            let key = item.schedule.id.uuidString
            if let state = states[key], state.spec == item.schedule.spec {
                kept[key] = state
            } else {
                kept[key] = State(spec: item.schedule.spec, next: first(item.schedule.spec, after: now))
            }
        }
        store(kept)
    }

    private func first(_ spec: ScheduleSpec, after now: Date) -> Date? {
        if case .once(let date) = spec, date <= now { return nil }
        return spec.firstRun(after: now, calendar: calendar)
    }

    /// 取出到点的，同时排好它们的下一次。
    public func collectDue(now: Date = Date()) -> [Due] {
        var due: [Due] = []
        var changed = states
        for item in items {
            let key = item.schedule.id.uuidString
            guard let planned = states[key]?.next, planned <= now else { continue }
            due.append(Due(script: item.script, schedule: item.schedule, planned: planned, wasMissed: now.timeIntervalSince(planned) > grace))
            changed[key]?.next = item.schedule.spec.nextRun(afterScheduled: planned, now: now, calendar: calendar)
        }
        store(changed)
        return due
    }

    private func store(_ new: [String: State]) {
        guard new != states else { return }
        states = new
        if let file { try? JSONFile.save(states, to: file) }
        observer?(nextRuns)
    }
}
