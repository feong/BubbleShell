import Foundation

public struct ScheduledTask: Codable, Identifiable, Equatable, Sendable {
    public var id: Int
    /// 谁建的。到点时按这个人当时的权限执行。
    public var owner: String
    public var chatGUID: String?
    /// 到点要做的事，写法和发消息一样，例如 /run 备份。不带斜杠的就是一条提醒。
    public var action: String
    public var spec: ScheduleSpec
    public var isPaused: Bool
    public var createdAt: Date
    public var nextRun: Date?
    public var lastRun: Date?

    public init(
        id: Int, owner: String, chatGUID: String? = nil, action: String, spec: ScheduleSpec,
        isPaused: Bool = false, createdAt: Date = Date(), nextRun: Date?, lastRun: Date? = nil
    ) {
        self.id = id
        self.owner = owner
        self.chatGUID = chatGUID
        self.action = action
        self.spec = spec
        self.isPaused = isPaused
        self.createdAt = createdAt
        self.nextRun = nextRun
        self.lastRun = lastRun
    }
}

public enum SchedulerError: LocalizedError, Equatable {
    case neverRuns
    case tooMany(Int)

    public var errorDescription: String? {
        switch self {
        case .neverRuns: return "这个时间永远不会到，请检查一下。"
        case .tooMany(let limit): return "定时任务最多 \(limit) 个，请先删掉一些。"
        }
    }
}

public struct DueTask: Equatable, Sendable {
    public var task: ScheduledTask
    /// true 表示 Mac 当时在睡眠或 app 没开，已经错过太久，只通知不执行。
    public var wasMissed: Bool
}

public actor TaskScheduler {
    private struct Stored: Codable {
        var nextID: Int
        var tasks: [ScheduledTask]
    }

    private let file: URL?
    private let calendar: Calendar
    /// 晚了这么久以内仍然执行，再久就算错过。
    private let grace: TimeInterval
    private let maximumTasks: Int
    private var tasks: [ScheduledTask] = []
    private var nextID = 1

    public init(file: URL?, calendar: Calendar = .current, grace: TimeInterval = 300, maximumTasks: Int = 200) {
        self.file = file
        self.calendar = calendar
        self.grace = grace
        self.maximumTasks = maximumTasks
    }

    public func load() throws {
        guard let file, let stored = try JSONFile.load(Stored.self, from: file) else { return }
        tasks = stored.tasks
        nextID = max(stored.nextID, (stored.tasks.map(\.id).max() ?? 0) + 1)
    }

    public func list(owner: String? = nil) -> [ScheduledTask] {
        tasks.filter { owner == nil || $0.owner == owner }.sorted { $0.id < $1.id }
    }

    public func add(
        owner: String, chatGUID: String?, action: String, spec: ScheduleSpec, now: Date = Date()
    ) throws -> ScheduledTask {
        guard tasks.count < maximumTasks else { throw SchedulerError.tooMany(maximumTasks) }
        guard let first = spec.firstRun(after: now, calendar: calendar) else { throw SchedulerError.neverRuns }
        let task = ScheduledTask(
            id: nextID, owner: owner, chatGUID: chatGUID, action: action, spec: spec, createdAt: now, nextRun: first
        )
        nextID += 1
        tasks.append(task)
        try save()
        return task
    }

    /// 改内容或时间，下一次按新的安排重新算。没有这个编号就返回 nil。
    public func update(
        _ id: Int, owner: String, action: String, spec: ScheduleSpec, now: Date = Date()
    ) throws -> ScheduledTask? {
        guard let index = position(of: id, owner: nil) else { return nil }
        guard let first = spec.firstRun(after: now, calendar: calendar) else { throw SchedulerError.neverRuns }
        // 换了接收的人，原来的会话就不适用了。
        if tasks[index].owner != owner { tasks[index].chatGUID = nil }
        tasks[index].owner = owner
        tasks[index].action = action
        tasks[index].spec = spec
        tasks[index].nextRun = first
        try save()
        return tasks[index]
    }

    @discardableResult
    public func remove(_ id: Int, owner: String? = nil) throws -> ScheduledTask? {
        guard let index = position(of: id, owner: owner) else { return nil }
        let removed = tasks.remove(at: index)
        try save()
        return removed
    }

    @discardableResult
    public func setPaused(_ paused: Bool, id: Int, owner: String? = nil, now: Date = Date()) throws -> ScheduledTask? {
        guard let index = position(of: id, owner: owner) else { return nil }
        tasks[index].isPaused = paused
        // 恢复时重新排下一次，暂停期间错过的不补。
        if !paused {
            if case .once = tasks[index].spec {} else {
                tasks[index].nextRun = tasks[index].spec.firstRun(after: now, calendar: calendar)
            }
        }
        try save()
        return tasks[index]
    }

    /// 取出到点的任务，同时排好它们的下一次。单次任务取出后就从列表里删掉。
    public func collectDue(now: Date = Date()) throws -> [DueTask] {
        var due: [DueTask] = []
        var remaining: [ScheduledTask] = []
        for var task in tasks {
            guard !task.isPaused, let scheduled = task.nextRun, scheduled <= now else {
                remaining.append(task)
                continue
            }
            due.append(DueTask(task: task, wasMissed: now.timeIntervalSince(scheduled) > grace))
            if let next = task.spec.nextRun(afterScheduled: scheduled, now: now, calendar: calendar) {
                task.nextRun = next
                task.lastRun = now
                remaining.append(task)
            }
        }
        guard !due.isEmpty else { return [] }
        tasks = remaining
        try save()
        return due
    }

    private func position(of id: Int, owner: String?) -> Int? {
        tasks.firstIndex { $0.id == id && (owner == nil || $0.owner == owner) }
    }

    private func save() throws {
        guard let file else { return }
        try JSONFile.save(Stored(nextID: nextID, tasks: tasks), to: file)
    }
}
