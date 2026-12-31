import Foundation

/// 面板上的一个脚本。输出过卡片的自己就上来，隐藏的也留在原来的次序里。
public struct PanelItem: Codable, Identifiable, Equatable, Sendable {
    public var id: String { script }
    /// 脚本的文件名。
    public var script: String
    /// 用户把它藏起来了，不显示也不刷新。
    public var isHidden: Bool
    /// 0.5.0 里自己选过刷新间隔。现在只看脚本返回的 refresh，在面板上说一次就清掉。
    public var hadInterval: Bool

    public init(script: String, isHidden: Bool = false, hadInterval: Bool = false) {
        self.script = script
        self.isHidden = isHidden
        self.hadInterval = hadInterval
    }

    enum CodingKeys: String, CodingKey { case script, isHidden, hadInterval, interval }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        script = try c.decode(String.self, forKey: .script)
        isHidden = try c.value(.isHidden, or: false)
        hadInterval = try c.value(.hadInterval, or: try c.decodeIfPresent(Int.self, forKey: .interval) != nil)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(script, forKey: .script)
        if isHidden { try c.encode(true, forKey: .isHidden) }
        if hadInterval { try c.encode(true, forKey: .hadInterval) }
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
        /// 画过真正的卡片。之后偶尔输出了别的，也不拿它换掉卡片。
        var isCard = false

        mutating func show(_ card: Card, at date: Date, isCard: Bool) {
            self.card.card = card
            self.card.updatedAt = date
            self.card.problem = nil
            finishedAt = date
            scriptInterval = card.refresh
            self.isCard = isCard
        }
    }

    /// 最近一次的卡片，存下来，重开 app 时先画上。
    private struct Saved: Codable {
        var output: String
        var date: Date
    }

    /// 从来没成功过，又不知道脚本想多久刷新一次时，出错后隔这么久再试。
    private static let retryInterval: TimeInterval = 300
    private static let maximumRunning = 4
    private static let busyDelay: TimeInterval = 5
    private static let maximumSaved = 200_000

    private let run: @Sendable (String) async -> PanelOutput
    private let changed: @Sendable (String, Change) async -> Void
    private var entries: [Entry] = []
    private var lastRunID = 0
    private var isActive = false
    private let file: URL?
    private var saved: [String: Saved] = [:]
    /// 设置里有的，包括隐藏的和关掉的。
    private var known: Set<String> = []
    /// 刚输出了卡片，外面还没放上来的。
    private var arriving: Set<String> = []
    private var observer: (@Sendable ([PanelCard]) -> Void)?
    private var newcomer: (@Sendable (String) -> Void)?
    private var loop: Task<Void, Never>?

    public init(
        file: URL? = nil,
        run: @escaping @Sendable (String) async -> PanelOutput,
        changed: @escaping @Sendable (String, Change) async -> Void = { _, _ in }
    ) {
        self.file = file
        self.run = run
        self.changed = changed
        if let file, let saved = try? JSONFile.load([String: Saved].self, from: file) { self.saved = saved }
    }

    public var cards: [PanelCard] { entries.map(\.card) }

    public func setObserver(_ observer: (@Sendable ([PanelCard]) -> Void)?) {
        self.observer = observer
        observer?(cards)
    }

    /// 有脚本第一次输出卡片时告诉外面，由外面记进设置里。
    public func setNewcomer(_ newcomer: (@Sendable (String) -> Void)?) { self.newcomer = newcomer }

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

    /// 换成新的一组卡片，留下的保持原来的内容。all 是设置里全部的，有几个可能因为脚本关掉了没在 items 里。
    public func setItems(_ items: [PanelItem], all: [String]? = nil) {
        entries = items.map { item in
            var entry = entries.first { $0.card.item.script == item.script } ?? restored(item)
            entry.card.item = item
            return entry
        }
        known = Set(all ?? items.map(\.script))
        arriving.subtract(known)
        let gone = saved.keys.filter { !known.contains($0) && !arriving.contains($0) }
        if !gone.isEmpty {
            for script in gone { saved[script] = nil }
            store()
        }
        notify()
    }

    /// 上次画的还在就先画上，到点了再刷新。
    private func restored(_ item: PanelItem) -> Entry {
        var entry = Entry(card: PanelCard(item: item))
        guard let last = saved[item.script], let card = try? CardParser.parse(last.output) else { return entry }
        entry.show(card, at: last.date, isCard: CardParser.recognizes(last.output))
        entry.card.nextRefresh = Self.nextRefresh(entry)
        return entry
    }

    /// 脚本自己运行完，输出了卡片。面板上有的换成新的，没有的就放上来，隐藏的还隐藏着。
    func show(_ output: String, of script: String, now: Date = Date()) {
        guard let card = try? CardParser.parse(output) else { return }
        remember(output, of: script, at: now)
        update(script) { entry in
            entry.show(card, at: now, isCard: true)
            entry.recordedProblem = nil
            entry.card.nextRefresh = Self.nextRefresh(entry)
        }
        if !known.contains(script), arriving.insert(script).inserted { newcomer?(script) }
    }

    private func remember(_ output: String, of script: String, at date: Date) {
        guard output.utf8.count <= Self.maximumSaved else { return }
        // 几秒刷新一次的，内容没变就不用每次都写盘。
        if let last = saved[script], last.output == output, date.timeIntervalSince(last.date) < 60 { return }
        saved[script] = Saved(output: output, date: date)
        store()
    }

    private func store() { if let file { try? JSONFile.save(saved, to: file) } }

    /// 到点的开始运行。返回启动的任务，测试时用来等它们结束。
    @discardableResult
    public func tick(now: Date = Date()) -> [Task<Void, Never>] {
        guard isActive else { return [] }
        let due = entries.filter { entry in
            guard !entry.card.isRunning, !entry.card.item.isHidden else { return false }
            guard entry.finishedAt != nil else { return true }
            return entry.card.nextRefresh.map { $0 <= now } ?? false
        }
        let room = max(0, Self.maximumRunning - entries.filter(\.card.isRunning).count)
        return due.prefix(room).map { start($0.card.item.script) }
    }

    /// 用户点了刷新。正在运行的不重复运行。
    @discardableResult
    public func refresh(_ script: String) -> Task<Void, Never>? {
        guard let entry = entries.first(where: { $0.card.item.script == script }), !entry.card.isRunning, !entry.card.item.isHidden
        else { return nil }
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
        var isCard = false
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
            isCard = CardParser.recognizes(text)
            if !isCard, entries.first(where: { $0.card.item.script == script })?.isCard == true {
                // 偶尔一次输出了别的，卡片还在，等下一次。
                do {
                    _ = try CardParser.parse(text)
                    problem = "这次输出的不是卡片，先留着上一次的。"
                } catch { problem = error.localizedDescription }
            } else {
                do { card = try CardParser.parse(text) } catch { problem = error.localizedDescription }
            }
            if card != nil, entries.contains(where: { $0.card.item.script == script && $0.runID == runID }) { remember(text, of: script, at: now) }
        }

        var change: Change?
        update(script) { entry in
            // 跑到一半被移出面板又加回来的，旧结果不要了。
            guard entry.runID == runID else { return }
            entry.card.isRunning = false
            entry.finishedAt = now
            if let card {
                entry.show(card, at: now, isCard: isCard)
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
        let interval = entry.card.card == nil && entry.card.problem != nil ? retryInterval : entry.scriptInterval
        return interval.map { finished.addingTimeInterval($0) }
    }

    private func update(_ script: String, _ change: (inout Entry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.card.item.script == script }) else { return }
        change(&entries[index])
        notify()
    }

    private func notify() { observer?(cards) }
}
