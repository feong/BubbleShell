import Foundation

/// 运行到一半要问用户的一件事，等回答期间那次运行停着。
public struct Question: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// 要不要运行。
        case confirm
        /// 让不让 AI 试运行。secrets 是要交给它的密钥。
        case confirmTrial(secrets: [String])
        case parameter(ScriptParameter)
    }

    /// 发到 iPhone 上的编号。几个问题同时在等时靠它分清。
    public var id: Int
    /// 哪一次运行在问。
    public var run: Int64?
    public var script: String
    public var kind: Kind
    /// 问的是谁的 iPhone，nil 表示只在 Mac 上问。
    public var handle: String?
    public var askedAt: Date
    public var expiresAt: Date
}

public enum Answer: Equatable, Sendable {
    /// 已经检查过、可以直接传给脚本的值。确认用 yes 表示。
    case value(String, byPhone: Bool = false)
    case declined(byPhone: Bool)
    case timedOut
}

/// 收着所有在等回答的问题。Mac 上的窗口和 iPhone 的回复谁先到算谁的。
public actor QuestionCenter {
    /// iPhone 发来的一条消息是不是在回答问题。
    public enum Reply: Equatable, Sendable {
        case notAnAnswer
        /// 已经收下，回答的是 run 这次运行。说明只在需要时回给用户，例如取消了。
        case accepted(note: String?, run: Int64?)
        /// 对不上或者答得不对，要把说明回给用户，问题还在等。
        case unclear(String)
    }

    private struct Counter: Codable { var next: Int }

    private struct Closed {
        var id: Int
        var handle: String?
        var date: Date
    }

    /// 发到 iPhone 上的一条"是或否"。
    private struct Sent {
        var guid: String
        var question: Question
        /// 最后是怎么答的，nil 表示还在等，或者没有回答。
        var agreed: Bool?
    }

    /// 问题结束后这段时间里，不带编号的回复要多核对一下，可能是在答刚结束的那个。
    private static let overlap: TimeInterval = 600

    private let file: URL?
    private var next: Int
    private var pending: [Question] = []
    private var waiting: [Int: CheckedContinuation<Answer, Never>] = [:]
    /// 没等到 iPhone 回答就结束了的。
    private var closed: [Closed] = []
    /// 最近发出去的，点赞点在哪条上就是在回答哪条。
    private var sent: [Sent] = []
    private var observer: (@Sendable ([Question]) -> Void)?

    /// 编号存在文件里，app 重开后接着往下数，免得旧消息里的编号对上新的问题。
    public init(file: URL?) {
        self.file = file
        next = file.flatMap { try? JSONFile.load(Counter.self, from: $0)?.next } ?? 1
    }

    public var questions: [Question] { pending }

    public func setObserver(_ observer: (@Sendable ([Question]) -> Void)?) {
        self.observer = observer
        observer?(pending)
    }

    // MARK: 问

    /// 问并等到回答、超时或所在的 Task 被取消。asked 在问题登记好以后调用，用来把它发到 iPhone。
    public func ask(
        _ kind: Question.Kind, script: String, run: Int64? = nil, handle: String?, timeout: TimeInterval, now: Date = Date(),
        asked: @escaping @Sendable (Question) async -> Void = { _ in }
    ) async -> Answer {
        let question = Question(
            id: takeNumber(), run: run, script: script, kind: kind, handle: handle,
            askedAt: now, expiresAt: now.addingTimeInterval(timeout)
        )
        let timer = Task {
            try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            self.close(question.id, with: .timedOut)
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: .declined(byPhone: false))
                    return
                }
                pending.append(question)
                waiting[question.id] = continuation
                observer?(pending)
                Task { await asked(question) }
            }
        } onCancel: {
            Task { await self.close(question.id, with: .declined(byPhone: false)) }
        }
    }

    private func takeNumber() -> Int {
        let number = next
        next = number >= 99 ? 1 : number + 1
        if let file { try? JSONFile.save(Counter(next: next), to: file) }
        return number
    }

    // MARK: 答

    /// 在 Mac 的窗口里回答。问题已经不在时返回 false。
    @discardableResult
    public func answer(_ id: Int, _ text: String) throws -> Bool {
        guard let question = pending.first(where: { $0.id == id }) else { return false }
        return close(id, with: try Self.read(text, for: question, byPhone: false))
    }

    @discardableResult
    public func decline(_ id: Int) -> Bool { close(id, with: .declined(byPhone: false)) }

    /// 联系人被移出白名单等情况，问他的都不用等了。
    public func declineAll(for handle: String) {
        for question in pending where question.handle == handle { close(question.id, with: .declined(byPhone: false)) }
    }

    /// 那次运行被停掉了，它问的也不用等了。
    public func declineAll(in run: Int64) {
        for question in pending where question.run == run { close(question.id, with: .declined(byPhone: false)) }
    }

    /// 看看 iPhone 发来的普通消息是不是在回答。只认问题问的那个人。
    public func receive(_ text: String, from handle: String, now: Date = Date()) -> Reply {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 斜杠开头的永远是命令。
        guard let first = message.first, first != "/", first != "／" else { return .notAnAnswer }
        let mine = pending.filter { $0.handle == handle }
        closed.removeAll { now.timeIntervalSince($0.date) > Self.overlap }
        let recentlyClosed = closed.filter { $0.handle == handle }

        if let (id, rest) = Self.numbered(message, requiresSign: true) {
            if let question = mine.first(where: { $0.id == id }) { return accept(rest, for: question) }
            return recentlyClosed.contains { $0.id == id } ? .unclear("#\(id) 已经不在等回答了。") : .notAnAnswer
        }
        guard let only = mine.first else {
            // 刚结束的问题收到"是"或"否"，说明一声，别当成普通聊天。
            if let last = recentlyClosed.last, YesNo.read(message) != nil {
                return .unclear("#\(last.id) 已经不在等回答了。")
            }
            return .notAnAnswer
        }
        // "取消 3"。
        if let word = Self.cancelWords.first(where: { message.hasPrefix($0) }),
           let (id, rest) = Self.numbered(String(message.dropFirst(word.count)).trimmingCharacters(in: .whitespaces), requiresSign: false),
           rest.isEmpty, let question = mine.first(where: { $0.id == id }) {
            return accept(word, for: question)
        }
        if mine.count == 1, recentlyClosed.isEmpty { return accept(message, for: only) }
        if let (id, rest) = Self.numbered(message, requiresSign: false), let question = mine.first(where: { $0.id == id }) {
            return accept(rest, for: question)
        }
        let list = mine.map { "#\($0.id) \($0.script)：\($0.kind.question)" }.joined(separator: "\n")
        return .unclear("请带上编号再回一次，例如“#\(only.id) \(only.kind.example)”。正在等的：\n\(list)")
    }

    /// 记下问题发出去是哪条消息。
    public func noteSent(_ question: Question, as guid: String) {
        guard question.kind.isYesNo else { return }
        sent.append(Sent(guid: guid, question: question))
        if sent.count > 20 { sent.removeFirst() }
    }

    /// 是不是问"是或否"的那几条之一。
    public func canTap(_ guid: String) -> Bool { sentQuestion(guid) != nil }

    /// 有人在一条消息上点了 👍 或 👎。只看点的是哪条，不管现在还有几个问题在等。
    public func receive(thumb: String, on guid: String, from handle: String) -> Reply {
        guard let sent = sentQuestion(guid), sent.question.handle == handle else { return .notAnAnswer }
        if pending.contains(where: { $0.id == sent.question.id }) { return accept(thumb, for: sent.question) }
        // 已经这样回答过了，再点一下不用多说。
        return sent.agreed == YesNo.read(thumb) ? .notAnAnswer : .unclear("#\(sent.question.id) 已经不在等回答了。")
    }

    private func sentQuestion(_ guid: String) -> Sent? { sent.last { $0.guid.caseInsensitiveCompare(guid) == .orderedSame } }

    private func accept(_ text: String, for question: Question) -> Reply {
        do {
            let answer = try Self.read(text, for: question, byPhone: true)
            close(question.id, with: answer, answeredByPhone: true)
            return .accepted(note: answer == .declined(byPhone: true) ? "好，“\(question.script)”不继续了。" : nil, run: question.run)
        } catch {
            return .unclear("#\(question.id) \(error.localizedDescription)回复“取消”可以不答。")
        }
    }

    private static func read(_ text: String, for question: Question, byPhone: Bool) throws -> Answer {
        if cancelWords.contains(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            return .declined(byPhone: byPhone)
        }
        switch question.kind {
        case .confirm, .confirmTrial:
            guard let agreed = YesNo.read(text) else { throw ReasonError("要回答“是”或“否”。") }
            return agreed ? .value(ScriptParameter.yes, byPhone: byPhone) : .declined(byPhone: byPhone)
        case .parameter(let parameter):
            let value = try parameter.value(from: text)
            guard !value.isEmpty || parameter.isOptional else { throw ReasonError("还没写内容。") }
            return .value(value, byPhone: byPhone)
        }
    }

    private static let cancelWords = ["取消", "cancel"]

    /// 拆开"#3 文稿"。requiresSign 为 false 时"3 文稿"也认。
    private static func numbered(_ text: String, requiresSign: Bool) -> (id: Int, rest: String)? {
        var body = Substring(text)
        if let first = body.first, first == "#" || first == "＃" { body = body.dropFirst() } else if requiresSign { return nil }
        body = body.drop(while: \.isWhitespace)
        let digits = body.prefix(while: \.isNumber)
        let rest = body.dropFirst(digits.count)
        guard let id = Int(digits.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? String(digits)),
              rest.isEmpty || rest.first?.isNumber == false
        else { return nil }
        return (id, rest.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":：,，"))))
    }

    @discardableResult
    private func close(_ id: Int, with answer: Answer, answeredByPhone: Bool = false) -> Bool {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return false }
        let question = pending.remove(at: index)
        if !answeredByPhone, answer != .declined(byPhone: true) { closed.append(Closed(id: id, handle: question.handle, date: Date())) }
        if let index = sent.lastIndex(where: { $0.question.id == id }) {
            switch answer {
            case .value(let value, _): sent[index].agreed = value == ScriptParameter.yes
            case .declined: sent[index].agreed = false
            case .timedOut: break
            }
        }
        observer?(pending)
        waiting.removeValue(forKey: id)?.resume(returning: answer)
        return true
    }
}

extension Question.Kind {
    /// 问的话。
    public var question: String {
        switch self {
        case .confirm: return "现在运行吗？"
        case .confirmTrial(let secrets):
            guard !secrets.isEmpty else { return "AI 想试运行它，可以吗？" }
            return "AI 想试运行它，还要用真的密钥：\(secrets.joined(separator: "、"))。可以吗？"
        case .parameter(let parameter): return parameter.question
        }
    }

    /// 只要回答"是"或"否"，所以也能用 👍 和 👎 回答。
    var isYesNo: Bool {
        switch self {
        case .confirm, .confirmTrial: return true
        case .parameter(let parameter): return parameter.kind == .yesNo
        }
    }

    var example: String {
        guard case .parameter(let parameter) = self else { return "是" }
        switch parameter.kind {
        case .text: return "内容"
        case .number: return "7"
        case .choice(let options): return options.first ?? ""
        case .yesNo: return "是"
        }
    }
}

extension Question {
    private static let yesNoHint = "给这条消息点 👍 或 👎，也可以回复“是”或“否”。"

    /// 发到 iPhone 上的样子。
    var messageText: String {
        let minutes = max(1, Int((expiresAt.timeIntervalSince(askedAt) / 60).rounded()))
        var lines: [String]
        switch kind {
        case .confirm, .confirmTrial:
            lines = ["要运行“\(script)”吗？", Self.yesNoHint]
        case .parameter(let parameter):
            lines = ["“\(script)”想问：\(parameter.question)"]
            switch parameter.kind {
            case .text: lines.append("直接回复内容。")
            case .number: lines.append("回复一个数字。")
            case .choice(let options):
                lines += options.enumerated().map { "\($0.offset + 1). \($0.element)" }
                lines.append("回复名称或序号。")
            case .yesNo: lines.append(Self.yesNoHint)
            }
        }
        lines.append("（编号 #\(id)，\(minutes) 分钟内有效）")
        return lines.joined(separator: "\n")
    }
}
