import Foundation

/// 为什么发这条消息。免打扰只拦没人问就发的。
public enum SendReason: Equatable, Sendable {
    /// 对方在等，或者是他自己要的：回复、提问、他设的提醒、你在 Mac 上点的测试。
    case expected
    /// 没人问就发的：定时的结果，脚本和局域网接口发的消息。script 为 nil 表示接口。
    case unprompted(script: String?, isFailure: Bool = false)
}

/// 一段免打扰：到什么时候，期间有哪些没发。
public struct QuietPeriod: Codable, Equatable, Sendable {
    /// 同一个来源没发的条数。内容在历史里，这里只数数。
    public struct Held: Codable, Equatable, Sendable {
        /// nil 表示局域网接口。
        public var script: String?
        public var count: Int
        public var failures: Int
    }

    /// nil 表示一直到手动恢复。
    public var until: Date?
    public var held: [Held] = []

    public var count: Int { held.reduce(0) { $0 + $1.count } }

    /// "到 1月2日 08:00"。
    public var ending: String { until.map { "到 \(ScheduleParser.format($0))" } ?? "到你恢复为止" }

    func isOn(at now: Date) -> Bool { until.map { $0 > now } ?? true }

    mutating func add(_ new: Held) {
        if let index = held.firstIndex(where: { $0.script == new.script }) {
            held[index].count += new.count
            held[index].failures += new.failures
        } else {
            held.append(new)
        }
    }
}

public struct QuietState: Codable, Equatable, Sendable {
    /// 全部免打扰。
    public var all: QuietPeriod?
    /// 单独免打扰的脚本，按文件名存。
    public var scripts: [String: QuietPeriod] = [:]

    public init() {}

    public var isOff: Bool { all == nil && scripts.isEmpty }

    /// 一行一处，bubble mute --list 输出的就是它。
    public var description: String {
        guard !isOff else { return "现在没有免打扰。" }
        func line(_ name: String, _ period: QuietPeriod) -> String {
            "\(name)免打扰，\(period.ending)" + (period.count > 0 ? "，已经有 \(period.count) 条没发。" : "。")
        }
        let rest = scripts.sorted { $0.key < $1.key }.map { line("“\($0.key)”", $0.value) }
        return ([all.map { line("全部", $0) }].compactMap { $0 } + rest).joined(separator: "\n")
    }
}

/// 免打扰结束时要说的话。
public struct QuietSummary: Equatable, Sendable {
    /// 只结束了一个脚本的，nil 表示全部。
    public var script: String?
    public var held: [QuietPeriod.Held] = []
    /// 单独的那个结束了，但全部还在免打扰，没发的留到那时一起说。
    public var isStillQuiet = false

    public var count: Int { held.reduce(0) { $0 + $1.count } }

    public var text: String {
        if isStillQuiet { return "“\(script ?? "")”不再单独免打扰，不过现在全部都在免打扰。" }
        let heading = (script.map { "“\($0)”的" } ?? "") + "免打扰结束了"
        guard count > 0 else { return heading + "，期间没有要发的消息。" }
        func failed(_ number: Int, _ words: String) -> String { number > 0 ? "，\(words) \(number) 条失败" : "" }
        let shown = 10
        let sorted = held.sorted { ($1.count, $0.script ?? "") < ($0.count, $1.script ?? "") }
        var lines = sorted.prefix(shown).map { "\($0.script ?? "局域网接口")：\($0.count) 条\(failed($0.failures, "其中"))" }
        if sorted.count > shown { lines.append("还有 \(sorted.count - shown) 个脚本") }
        let failures = held.reduce(0) { $0 + $1.failures }
        return "\(heading)。期间有 \(count) 条没发\(failed(failures, "其中"))：\n\(lines.joined(separator: "\n"))\n全文在 Mac 上 BubbleShell 的“对话”里。"
    }
}

/// 免打扰：没人问就发给你自己的消息先不发，记下条数，结束时汇总成一条。收消息和回复不受影响。
public actor QuietMode {
    private let file: URL?
    private var state = QuietState()
    private var observer: (@Sendable (QuietState) -> Void)?

    /// 存在文件里，app 重开以后还有效。
    public init(file: URL?) {
        self.file = file
        if let file, let saved = try? JSONFile.load(QuietState.self, from: file) { state = saved }
    }

    public var current: QuietState { state }

    public func setObserver(_ observer: (@Sendable (QuietState) -> Void)?) {
        self.observer = observer
        observer?(state)
    }

    // MARK: 开关

    /// 打开。已经打开的，只改到什么时候，没发的条数接着数。script 为 nil 时是全部。
    public func mute(_ script: String?, until: Date?) {
        if let script {
            state.scripts[script, default: QuietPeriod()].until = until
        } else {
            var all = state.all ?? QuietPeriod()
            all.until = until
            state.all = all
        }
        save()
    }

    /// 结束。script 为 nil 时全部结束，包括单独设的。本来就没有时返回 nil。
    public func unmute(_ script: String?) -> QuietSummary? {
        guard let script else {
            guard !state.isOff else { return nil }
            let periods = [state.all].compactMap { $0 } + state.scripts.values
            state = QuietState()
            save()
            return QuietSummary(held: Self.merged(periods))
        }
        guard let period = state.scripts.removeValue(forKey: script) else { return nil }
        defer { save() }
        return finish([period], of: script)
    }

    /// 收起到点的。没有到点的，或者期间什么都没拦下，就返回 nil。
    public func collectEnded(now: Date = Date()) -> QuietSummary? {
        let ended = state.scripts.filter { !$0.value.isOn(at: now) }
        let all = state.all.flatMap { $0.isOn(at: now) ? nil : $0 }
        guard all != nil || !ended.isEmpty else { return nil }
        if all != nil { state.all = nil }
        for name in ended.keys { state.scripts[name] = nil }
        defer { save() }
        let summary = finish([all].compactMap { $0 } + ended.values, of: all == nil && ended.count == 1 ? ended.keys.first : nil)
        return summary.count > 0 ? summary : nil
    }

    private func finish(_ periods: [QuietPeriod], of script: String?) -> QuietSummary {
        let held = Self.merged(periods)
        guard state.all != nil else { return QuietSummary(script: script, held: held) }
        for item in held { state.all?.add(item) }
        return QuietSummary(script: script, isStillQuiet: true)
    }

    private static func merged(_ periods: [QuietPeriod]) -> [QuietPeriod.Held] {
        var total = QuietPeriod()
        for item in periods.flatMap(\.held) { total.add(item) }
        return total.held
    }

    // MARK: 拦

    /// 这个脚本现在能不能主动找你。script 为 nil 表示局域网接口。
    public func isQuiet(_ script: String?, now: Date = Date()) -> Bool {
        script.flatMap { state.scripts[$0] }?.isOn(at: now) == true || state.all?.isOn(at: now) == true
    }

    /// 该拦的数上一条，返回 true。单独设了的先算在它自己头上。
    func hold(_ script: String?, isFailure: Bool, now: Date = Date()) -> Bool {
        let item = QuietPeriod.Held(script: script, count: 1, failures: isFailure ? 1 : 0)
        if let script, state.scripts[script]?.isOn(at: now) == true {
            state.scripts[script]?.add(item)
        } else if state.all?.isOn(at: now) == true {
            state.all?.add(item)
        } else {
            return false
        }
        save()
        return true
    }

    // MARK: 脚本改名和删除

    public func rename(_ script: String, to name: String) {
        guard !state.isOff else { return }
        state.scripts[name] = state.scripts.removeValue(forKey: script)
        func renamed(_ period: QuietPeriod) -> QuietPeriod {
            var period = period
            for index in period.held.indices where period.held[index].script == script { period.held[index].script = name }
            return period
        }
        state.all = state.all.map(renamed)
        state.scripts = state.scripts.mapValues(renamed)
        save()
    }

    /// 脚本删掉了，以后有同名的也不会莫名其妙被静音。
    public func forget(_ script: String) {
        if state.scripts.removeValue(forKey: script) != nil { save() }
    }

    private func save() {
        observer?(state)
        if let file { try? JSONFile.save(state, to: file) }
    }

    // MARK: 看懂一句话

    /// 拆开"2小时""18:30""磁盘提醒""磁盘提醒 2小时""到明天 8:00"。时间写在前面后面都行，剩下的是脚本名。
    static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> (name: String?, until: Date?) {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return (nil, nil) }
        func join(_ part: ArraySlice<String>) -> String { part.joined(separator: " ") }
        func result(_ name: ArraySlice<String>, _ until: Date) -> (name: String?, until: Date?) { (name.isEmpty ? nil : join(name), until) }
        for index in words.indices {
            if let until = end(join(words[index...]), now, calendar) { return result(words[..<index], until) }
        }
        for index in words.indices.reversed() {
            if let until = end(join(words[..<index]), now, calendar) { return result(words[index...], until) }
        }
        return (join(words[...]), nil)
    }

    private static func end(_ text: String, _ now: Date, _ calendar: Calendar) -> Date? {
        var text = text
        for prefix in ["直到", "到"] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        if let seconds = ScheduleParser.duration(text) { return now.addingTimeInterval(TimeInterval(seconds)) }
        guard let moment = ScheduleParser.moment(text, now: now, calendar: calendar), moment.rest.isEmpty else { return nil }
        return moment.date
    }
}
