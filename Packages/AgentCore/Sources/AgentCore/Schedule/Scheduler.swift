import Foundation

/// 一条定时的下一次。
public struct NextRun: Equatable, Sendable {
    public var date: Date
    /// 脚本推迟过的，原来是什么时候。
    public var original: Date?

    public init(_ date: Date, original: Date? = nil) {
        self.date = date
        self.original = original
    }
}

/// 算出每条定时的下一次。定时本身在设置里，这里只管时间，另存一个文件，app 关着时错过的才认得出来。
public actor Scheduler {
    public struct Due: Equatable, Sendable {
        public var script: String
        public var schedule: ScriptSchedule
        public var planned: Date
        /// Mac 当时在睡眠或 app 没开，已经错过太久，不再运行。
        public var wasMissed: Bool
        /// 这次从什么时候算起，脚本说过多久再运行时用。不按安排、自己点的没有。
        var slot: Slot?
    }

    /// 某条定时到点的一次。
    struct Slot: Equatable, Sendable {
        var schedule: UUID
        var start: Date
    }

    private struct State: Codable, Equatable {
        var spec: ScheduleSpec
        /// nil 表示不会再运行了，例如只一次的已经过去。
        var next: Date?
        /// 脚本把下一次推迟了，这是原来的时间。
        var original: Date?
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
    private var observer: (@Sendable ([UUID: NextRun]) -> Void)?

    public init(file: URL?, calendar: Calendar = .current, grace: TimeInterval = 300) {
        self.file = file
        self.calendar = calendar
        self.grace = grace
        if let file, let saved = try? JSONFile.load([String: State].self, from: file) { states = saved }
    }

    public func setObserver(_ observer: (@Sendable ([UUID: NextRun]) -> Void)?) {
        self.observer = observer
        observer?(nextRuns)
    }

    public var nextRuns: [UUID: NextRun] {
        var result: [UUID: NextRun] = [:]
        for item in items {
            guard let state = states[item.schedule.id.uuidString], let next = state.next else { continue }
            result[item.schedule.id] = NextRun(next, original: state.original)
        }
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
        // 刚打开时，时间和存着的一样，也要说一声：有哪些定时到这时才知道。
        if kept == states { observer?(nextRuns) } else { store(kept) }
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
            // 晚了一会儿的，从真的开始时算起，不然刚跑完又到点了。
            let start = now.timeIntervalSince(planned) < 60 ? planned : now
            due.append(Due(
                script: item.script, schedule: item.schedule, planned: planned, wasMissed: now.timeIntervalSince(planned) > grace,
                slot: Slot(schedule: item.schedule.id, start: start)
            ))
            changed[key]?.next = item.schedule.spec.nextRun(afterScheduled: planned, now: now, calendar: calendar)
            changed[key]?.original = nil
        }
        store(changed)
        return due
    }

    // MARK: 推迟

    /// 脚本说过多久再运行：把下一次往后推，只管这一次。还按原来的节奏排，所以不会落到时间窗外面；说得比原来早的，照原来的。
    /// 返回推迟到什么时候，没有推迟是 nil。
    @discardableResult
    func postpone(_ slot: Slot, by seconds: Int, now: Date = Date()) -> Date? {
        let key = slot.schedule.uuidString
        guard items.contains(where: { $0.schedule.id == slot.schedule }), var state = states[key], let next = state.next else { return nil }
        // 同一次里说了两遍，以后说的为准，所以从原来的时间重新算。
        let original = state.original ?? next
        let earliest = max(slot.start.addingTimeInterval(TimeInterval(seconds)), now)
        let date = state.spec.run(notBefore: earliest, afterScheduled: original, calendar: calendar) ?? original
        state.next = date
        state.original = date > original ? original : nil
        var changed = states
        changed[key] = state
        store(changed)
        return state.original == nil ? nil : date
    }

    /// 不推迟了，回到原来的时间。原来的时间已经过了，就是再往后的第一次。
    public func cancelPostponement(of id: UUID, now: Date = Date()) {
        guard var state = states[id.uuidString], let original = state.original else { return }
        state.next = original > now ? original : state.spec.nextRun(afterScheduled: original, now: now, calendar: calendar)
        state.original = nil
        var changed = states
        changed[id.uuidString] = state
        store(changed)
    }

    private func store(_ new: [String: State]) {
        guard new != states else { return }
        states = new
        if let file { try? JSONFile.save(states, to: file) }
        observer?(nextRuns)
    }
}
