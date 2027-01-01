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

/// 什么时候运行哪个脚本：每条定时的下一次，还有脚本自己约好的那一次。
/// 定时本身在设置里，这里只管时间，另存成文件，app 关着时错过的才认得出来。
public actor Scheduler {
    struct Due: Equatable, Sendable {
        var script: String
        var arguments: [String]
        var planned: Date
        /// Mac 当时在睡眠或 app 没开，已经错过太久，不再运行。
        var wasMissed = false
        /// 这次从什么时候算起，脚本说过多久再运行时用。不按安排、自己点的没有。
        var slot: Slot?
        /// 不是定时，是脚本约好的那次。
        var booking: Booking?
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
    private let bookingsFile: URL?
    private let calendar: Calendar
    /// 晚了这么久以内仍然运行，再久就算错过。
    private let grace: TimeInterval
    private var items: [Item] = []
    private var states: [String: State] = [:]
    private var bookings: [String: Booking] = [:]
    private var observer: (@Sendable (Upcoming) -> Void)?

    public init(file: URL?, bookingsFile: URL? = nil, calendar: Calendar = .current, grace: TimeInterval = 300) {
        self.file = file
        self.bookingsFile = bookingsFile
        self.calendar = calendar
        self.grace = grace
        if let file, let saved = try? JSONFile.load([String: State].self, from: file) { states = saved }
        if let bookingsFile, let saved = try? JSONFile.load([String: Booking].self, from: bookingsFile) { bookings = saved }
    }

    public func setObserver(_ observer: (@Sendable (Upcoming) -> Void)?) {
        self.observer = observer
        observer?(upcoming)
    }

    public var upcoming: Upcoming {
        var result = Upcoming()
        for item in items {
            guard let state = states[item.schedule.id.uuidString], let next = state.next else { continue }
            result.schedules[item.schedule.id] = NextRun(next, original: state.original)
        }
        result.bookings = bookings
        return result
    }

    /// 设置变了就对一遍：没变的保持原来的下一次，新的、改过的、刚恢复的从现在算起。脚本关掉了，它约好的也取消。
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
        let booked = settings.general.runsSchedules ? bookings.filter { settings[script: $0.key].isEnabled } : [:]
        // 刚打开时，时间和存着的一样，也要说一声：有哪些定时到这时才知道。
        if !store(kept, booked) { observer?(upcoming) }
    }

    private func first(_ spec: ScheduleSpec, after now: Date) -> Date? {
        if case .once(let date) = spec, date <= now { return nil }
        return spec.firstRun(after: now, calendar: calendar)
    }

    /// 取出到点的，同时排好它们的下一次。
    func collectDue(now: Date = Date(), load: RunLoad = RunLoad()) -> [Due] {
        var due: [Due] = []
        var changed = states
        for item in items {
            let key = item.schedule.id.uuidString
            guard let planned = states[key]?.next, planned <= now else { continue }
            let isLate = now.timeIntervalSince(planned) > grace
            // 约好的那次还没跑完，等它一会儿，不然这次定时就白白跳过了。
            let isBlocked = load.booked.contains(item.script)
            if isBlocked, !isLate { continue }
            // 晚了一会儿的，从真的开始时算起，不然刚跑完又到点了。
            let start = now.timeIntervalSince(planned) < 60 ? planned : now
            due.append(Due(
                script: item.script, arguments: item.schedule.arguments, planned: planned, wasMissed: isLate && !isBlocked,
                slot: Slot(schedule: item.schedule.id, start: start)
            ))
            changed[key]?.next = item.schedule.spec.nextRun(afterScheduled: planned, now: now, calendar: calendar)
            changed[key]?.original = nil
        }
        let booked = collectBooked(besides: due.filter { !$0.wasMissed }, now: now, load: load)
        store(changed, bookings.filter { name, _ in !booked.taken.contains(name) })
        return due + booked.due
    }

    /// 约好的只有这一次，没有下一次可等，所以不会因为晚了、正忙就丢掉：睡醒了马上跑，还在运行的等它跑完，运行满了等空出来。
    private func collectBooked(besides schedules: [Due], now: Date, load: RunLoad) -> (due: [Due], taken: Set<String>) {
        var due: [Due] = []
        var taken: Set<String> = []
        for (script, booking) in bookings.sorted(by: { $0.value.date < $1.value.date }) where booking.date <= now {
            let same = schedules.filter { $0.script == script }
            // 正好赶上定时，要做的又一样，跑一次就够了。
            if same.contains(where: { $0.arguments == booking.arguments }) {
                taken.insert(script)
                continue
            }
            guard same.isEmpty, !load.running.contains(script), load.room - schedules.count - due.count > 0 else { continue }
            taken.insert(script)
            due.append(Due(script: script, arguments: booking.arguments, planned: booking.date, booking: booking))
        }
        return (due, taken)
    }

    // MARK: 脚本说过多久再运行

    /// 脚本说过多久再运行它，参数写什么就带什么。slot 是定时到点的那次才有的。
    ///
    /// 原来的定时本来就会这样运行它时，推迟那条定时的下一次，不然另外约一次，原来的定时照常。后说的盖掉先说的。
    func arrange(
        _ script: String, after seconds: Int, arguments: [String] = [], from slot: Slot? = nil, person: String? = nil, now: Date = Date()
    ) {
        let wait = TimeInterval(seconds)
        let own = slot.flatMap { slot in items.first { $0.schedule.id == slot.schedule } }
        if let slot, arguments.isEmpty || arguments == own?.schedule.arguments {
            // 运行的时候这条定时被停掉或者删掉了，就不用再来了。
            guard let own else { return }
            // 每天一次的，说 5 分钟后再来，不是推迟，是要多跑一次。
            if let pace = pace(of: own, from: now), pace <= wait {
                postpone(slot, by: seconds, now: now)
                return
            }
        } else {
            for item in items where item.script == script && item.schedule.arguments == arguments {
                if delay(item, by: wait, now: now) { return }
            }
        }
        var changed = bookings
        changed[script] = Booking(now.addingTimeInterval(wait), arguments: arguments, person: person)
        store(states, changed)
    }

    /// 说过的都不算了：约好的取消，推迟了的回到原来的时间。
    func forgetArranged(_ script: String, now: Date = Date()) {
        var changed = states
        for item in items where item.script == script {
            let key = item.schedule.id.uuidString
            changed[key] = changed[key].map { restored($0, now: now) }
        }
        store(changed, bookings.filter { $0.key != script })
    }

    /// 最密的时候隔多久一次。只运行一次的没有。
    private func pace(of item: Item, from date: Date) -> TimeInterval? { item.schedule.spec.shortestGap(from: date, calendar: calendar) }

    /// 不是这条定时到点的那次说的：现在和到时候都在它的时间段里，才推迟它，推到离得最近的那一次。
    private func delay(_ item: Item, by wait: TimeInterval, now: Date) -> Bool {
        let key = item.schedule.id.uuidString
        guard var state = states[key], let next = state.next, let pace = pace(of: item, from: now), pace <= wait else { return false }
        let original = state.original ?? next
        let asked = now.addingTimeInterval(wait)
        guard let soon = state.spec.run(notBefore: now, afterScheduled: original, calendar: calendar), soon.timeIntervalSince(now) <= pace,
              let date = state.spec.run(notBefore: asked.addingTimeInterval(-pace / 2), afterScheduled: original, calendar: calendar),
              abs(date.timeIntervalSince(asked)) <= pace / 2
        else { return false }
        state.next = date
        state.original = date > original ? original : nil
        var changed = states
        changed[key] = state
        store(changed, bookings)
        return true
    }

    /// 把定时的下一次往后推，只管这一次。还按原来的节奏排，所以不会落到时间段外面；说得比原来早的，照原来的。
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
        store(changed, bookings)
        return state.original == nil ? nil : date
    }

    /// 不推迟了，回到原来的时间。
    public func cancelPostponement(of id: UUID, now: Date = Date()) {
        var changed = states
        changed[id.uuidString] = changed[id.uuidString].map { restored($0, now: now) }
        store(changed, bookings)
    }

    /// 原来的时间已经过了，就是再往后的第一次。
    private func restored(_ state: State, now: Date) -> State {
        guard let original = state.original else { return state }
        var state = state
        state.next = original > now ? original : state.spec.nextRun(afterScheduled: original, now: now, calendar: calendar)
        state.original = nil
        return state
    }

    /// 不运行约好的那次了。脚本删掉时也用它。
    public func cancelBooking(of script: String) { store(states, bookings.filter { $0.key != script }) }

    /// 脚本改了名字，约好的跟着走。
    public func rename(_ script: String, to name: String) {
        guard let booking = bookings[script] else { return }
        var changed = bookings
        changed[script] = nil
        changed[name] = booking
        store(states, changed)
    }

    /// 返回有没有变。
    @discardableResult
    private func store(_ new: [String: State], _ booked: [String: Booking]) -> Bool {
        guard new != states || booked != bookings else { return false }
        if new != states {
            states = new
            if let file { try? JSONFile.save(states, to: file) }
        }
        if booked != bookings {
            bookings = booked
            if let bookingsFile { try? JSONFile.save(bookings, to: bookingsFile) }
        }
        observer?(upcoming)
        return true
    }
}
