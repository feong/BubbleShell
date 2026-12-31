import Foundation

/// 决定一条消息该运行哪个脚本，以及怎么变成参数。只看内容，谁能用由外面核对。
public struct MessageRouter: Sendable {
    public struct Match: Equatable, Sendable {
        public var script: String
        /// 对上的指令名，关键词和"其他所有消息"没有。
        public var command: String?
        /// 指令名后面的文字。不是指令时就是整条消息。
        public var text: String
    }

    /// 消息以斜杠开头，说明发的人是想发指令。
    public static func looksLikeCommand(_ message: String) -> Bool {
        message.first == "/" || message.first == "／"
    }

    public static func match(_ message: String, in scripts: [String: ScriptSettings]) -> Match? {
        let candidates = scripts
            .filter { $0.value.isEnabled }
            .compactMap { name, settings in settings.message.map { (name: name, trigger: $0) } }
            .sorted { $0.name < $1.name }

        let isCommand = looksLikeCommand(message)
        let body = isCommand ? message.dropFirst() : Substring(message)
        let first = body.prefix { !$0.isWhitespace }
        let rest = body.dropFirst(first.count).trimmingCharacters(in: .whitespacesAndNewlines)
        for (name, trigger) in candidates where trigger.kind == .command {
            if let word = trigger.words.first(where: { normalize($0) == normalize(first) }) {
                return Match(script: name, command: word, text: rest)
            }
        }
        // 指令名后面直接跟着时间，中间没空格，例如"免打扰2小时"。
        for (name, trigger) in candidates where trigger.kind == .command {
            for word in trigger.words {
                let plain = normalize(word)
                guard !plain.isEmpty, normalize(first).hasPrefix(plain) else { continue }
                let tail = String(normalize(first).dropFirst(plain.count))
                guard ScheduleParser.duration(tail) != nil || ScheduleParser.time(tail) != nil else { continue }
                return Match(script: name, command: word, text: rest.isEmpty ? tail : "\(tail) \(rest)")
            }
        }
        // 斜杠开头却没对上的，多半是写错了指令，不拿去当普通消息。
        guard !isCommand else { return nil }

        // 几个关键词都出现时，以最长的为准，它说得最具体。
        let text = normalize(Substring(message))
        let hits = candidates.filter { $0.trigger.kind == .keyword }.flatMap { candidate in
            candidate.trigger.words.map { (name: candidate.name, word: normalize($0)) }.filter { !$0.word.isEmpty && text.contains($0.word) }
        }
        if let best = hits.max(by: { $0.word.count < $1.word.count }) { return Match(script: best.name, text: message) }
        return candidates.first { $0.trigger.kind == .anything }.map { Match(script: $0.name, text: message) }
    }

    /// 比较时不分大小写和全角半角，指令名写不写斜杠都行。
    static func normalize(_ word: some StringProtocol) -> String {
        let text = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let half = (text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text).precomposedStringWithCanonicalMapping
        return half.hasPrefix("/") ? String(half.dropFirst()) : half
    }

    /// 把文字拆成参数。最后一个声明的参数是文字时，剩下的整段都给它，这样聊天时不用加引号。
    public static func arguments(from text: String, for parameters: [ScriptParameter]) -> [String] {
        guard !text.isEmpty else { return [] }
        guard let last = parameters.last, last.kind == .text else { return ShellText.splitArguments(text) ?? [text] }
        var rest = Substring(text)
        var values: [String] = []
        while values.count < parameters.count - 1, !rest.isEmpty {
            let word = rest.prefix { !$0.isWhitespace }
            values.append(String(word))
            rest = rest.dropFirst(word.count).drop(while: \.isWhitespace)
        }
        // 特意用引号括起来的整段，去掉引号。
        if let first = rest.first, first == "\"" || first == "'", let words = ShellText.splitArguments(String(rest)), words.count == 1 {
            return values + words
        }
        return rest.isEmpty ? values : values + [String(rest)]
    }
}
