import Foundation

/// 放在面板上的一个脚本。
public struct PanelItem: Codable, Identifiable, Equatable, Sendable {
    public var id: String { script }
    /// 脚本的文件名。
    public var script: String
    /// 用户选定的刷新间隔（秒）。nil 表示跟随脚本返回的 refresh，0 表示只手动刷新。
    public var interval: Int?

    public init(script: String, interval: Int? = nil) {
        self.script = script
        self.interval = interval
    }
}

/// 一张卡片现在的样子。
public struct PanelCard: Identifiable, Equatable, Sendable {
    public var id: String { item.script }
    public var item: PanelItem
    /// 最近一次成功的内容，后来出错了也留着。
    public var card: Card?
    public var updatedAt: Date?
    /// 最近一次出错的原因，nil 表示最近一次是好的。
    public var problem: String?
    public var isRunning = false
    public var nextRefresh: Date?

    public init(item: PanelItem) { self.item = item }
}

public enum PanelOutput: Equatable, Sendable {
    case output(String)
    case failed(String)
    /// 同一个脚本正在正式运行，过一会儿再来。
    case busy
}

/// 面板的刷新安排。只负责什么时候运行、结果怎么放，运行脚本由外面给的 run 来做。
public actor PanelCenter {
    /// 出错变成正常，或者正常变成出错。连着出同样的错不重复报。
    public enum Change: Equatable, Sendable {
        case failed(String)
        case recovered
    }

    private struct Entry {
        var card: PanelCard
        var finishedAt: Date?
        /// 脚本最近一次返回的间隔，返回什么下一次就用什么。
        var scriptInterval: TimeInterval?
        var recordedProblem: String?
        var runID = 0
    }

    /// 从来没成功过，又不知道脚本想多久刷新一次时，出错后隔这么久再试。
    private static let retryInterval: TimeInterval = 300
    private static let maximumRunning = 4
    private static let busyDelay: TimeInterval = 5

    private let run: @Sendable (String) async -> PanelOutput
    private let changed: @Sendable (String, Change) async -> Void
    private var entries: [Entry] = []
    private var lastRunID = 0
    private var isActive = false
    private var observer: (@Sendable ([PanelCard]) -> Void)?
    private var loop: Task<Void, Never>?

    public init(
        run: @escaping @Sendable (String) async -> PanelOutput,
        changed: @escaping @Sendable (String, Change) async -> Void = { _, _ in }
    ) {
        self.run = run
        self.changed = changed
    }

    public var cards: [PanelCard] { entries.map(\.card) }

    public func setObserver(_ observer: (@Sendable ([PanelCard]) -> Void)?) {
        self.observer = observer
        observer?(cards)
    }

    /// 面板看得见时才刷新。重新看见时，到点了的马上刷新。
    public func setActive(_ active: Bool) {
        isActive = active
        loop?.cancel()
        loop = nil
        guard active else { return }
        loop = Task {
            while !Task.isCancelled {
                self.tick()
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    /// 测试用：当作看得见，但不启动循环，由测试来调用 tick。
    func activateForTesting() { isActive = true }

    /// 换成新的一组卡片。留下的保持原来的内容，改了间隔的马上按新间隔算。
    public func setItems(_ items: [PanelItem]) {
        entries = items.map { item in
            guard var entry = entries.first(where: { $0.card.item.script == item.script }) else {
                return Entry(card: PanelCard(item: item))
            }
            entry.card.item = item
            entry.card.nextRefresh = Self.nextRefresh(entry)
            return entry
        }
        notify()
    }

    /// 到点的开始运行。返回启动的任务，测试时用来等它们结束。
    @discardableResult
    public func tick(now: Date = Date()) -> [Task<Void, Never>] {
        guard isActive else { return [] }
        let due = entries.filter { entry in
            guard !entry.card.isRunning else { return false }
            guard entry.finishedAt != nil else { return true }
            return entry.card.nextRefresh.map { $0 <= now } ?? false
        }
        let room = max(0, Self.maximumRunning - entries.filter(\.card.isRunning).count)
        return due.prefix(room).map { start($0.card.item.script) }
    }

    /// 用户点了刷新。正在运行的不重复运行。
    @discardableResult
    public func refresh(_ script: String) -> Task<Void, Never>? {
        guard let entry = entries.first(where: { $0.card.item.script == script }), !entry.card.isRunning else { return nil }
        return start(script)
    }

    public func refreshAll() { for card in cards { refresh(card.item.script) } }

    private func start(_ script: String) -> Task<Void, Never> {
        lastRunID += 1
        let runID = lastRunID
        update(script) { entry in
            entry.runID = runID
            entry.card.isRunning = true
        }
        let run = self.run
        return Task { await self.finish(script, runID: runID, with: await run(script)) }
    }

    func finish(_ script: String, runID: Int, with output: PanelOutput, now: Date = Date()) async {
        var card: Card?
        var problem: String?
        switch output {
        case .busy:
            update(script) { entry in
                guard entry.runID == runID else { return }
                entry.card.isRunning = false
                entry.finishedAt = entry.finishedAt ?? now
                entry.card.nextRefresh = now.addingTimeInterval(Self.busyDelay)
            }
            return
        case .failed(let reason): problem = reason
        case .output(let text):
            do { card = try CardParser.parse(text) } catch { problem = error.localizedDescription }
        }

        var change: Change?
        update(script) { entry in
            // 跑到一半被移出面板又加回来的，旧结果不要了。
            guard entry.runID == runID else { return }
            entry.card.isRunning = false
            entry.finishedAt = now
            if let card {
                entry.card.card = card
                entry.card.updatedAt = now
                entry.scriptInterval = card.refresh
                if entry.recordedProblem != nil { change = .recovered }
                entry.recordedProblem = nil
            } else if let problem {
                if entry.recordedProblem != problem { change = .failed(problem) }
                entry.recordedProblem = problem
            }
            entry.card.problem = problem
            entry.card.nextRefresh = Self.nextRefresh(entry)
        }
        if let change { await changed(script, change) }
    }

    private static func nextRefresh(_ entry: Entry) -> Date? {
        guard let finished = entry.finishedAt else { return nil }
        let interval: TimeInterval?
        if let chosen = entry.card.item.interval {
            interval = chosen > 0 ? max(TimeInterval(chosen), CardParser.minimumRefresh) : nil
        } else if entry.card.card == nil, entry.card.problem != nil {
            interval = retryInterval
        } else {
            interval = entry.scriptInterval
        }
        return interval.map { finished.addingTimeInterval($0) }
    }

    private func update(_ script: String, _ change: (inout Entry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.card.item.script == script }) else { return }
        change(&entries[index])
        notify()
    }

    private func notify() { observer?(cards) }
}
