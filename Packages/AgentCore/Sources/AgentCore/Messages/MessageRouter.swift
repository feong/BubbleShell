import Foundation

/// 决定一条消息该运行哪个脚本，以及怎么变成参数。只看内容，谁能用由外面核对。命令归谁由 CommandTable 定。
public struct MessageRouter: Sendable {
    public struct Match: Equatable, Sendable {
        public var script: String
        /// 对上的命令，没对上、交给别的脚本处理的没有。
        public var command: String?
        /// 命令后面的文字。不是命令时就是整条消息。
        public var text: String
    }

    /// 消息以斜杠开头，说明发的人是想发命令。
    public static func looksLikeCommand(_ message: String) -> Bool {
        message.first == "/" || message.first == "／"
    }

    /// 和命令行一样：整条消息就是一条命令，或者命令后面空格加参数。
    static func match(_ message: String, in table: CommandTable) -> Match? {
        let first = message.prefix { !$0.isWhitespace }
        if let command = table.script(for: first) {
            let rest = message.dropFirst(first.count).trimmingCharacters(in: .whitespacesAndNewlines)
            return Match(script: command.script, command: command.word, text: rest)
        }
        // 斜杠开头却没对上的，多半是写错了命令，不拿去当普通消息。
        guard !looksLikeCommand(message) else { return nil }
        return table.fallback.map { Match(script: $0, text: message) }
    }

    /// 比较时不分大小写和全角半角，命令前面写不写斜杠都行。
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
