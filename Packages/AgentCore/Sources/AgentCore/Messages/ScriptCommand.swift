import Foundation

/// 脚本开头用 @command 声明的一条命令：一个词，后面可以再跟一个子命令，例如 tv pause。
public struct ScriptCommand: Identifiable, Equatable, Sendable {
    public var id: String { name }
    /// 第一个词，在整个 app 里不能重复。
    public var word: String
    public var subcommand: String?
    /// 后面要写的参数，照声明里的样子，例如 <分钟>。
    public var arguments: String
    /// 做什么用的。没有子命令的那条，用脚本的说明。
    public var summary: String
    /// 别的叫法。没有子命令的，别名也是独立的一个词；有子命令的，跟在第一个词后面用。
    public var aliases: [String]

    /// 完整的写法，例如 tv pause。
    public var name: String { subcommand.map { "\(word) \($0)" } ?? word }

    public init(_ word: String, _ subcommand: String? = nil, arguments: String = "", summary: String = "", aliases: [String] = []) {
        self.word = word
        self.subcommand = subcommand
        self.arguments = arguments
        self.summary = summary
        self.aliases = aliases
    }

    /// 说这些是要看长回复剩下的部分，不能给脚本用。
    private static let reserved: Set<String> = ["更多", "more"]

    static func key(_ word: some StringProtocol) -> String { MessageRouter.normalize(word) }

    /// 读 @command 后面的内容：命令 [子命令] [<参数>…] [作用] [alias=别名,别名]。existing 是这个脚本已经声明的。
    static func parse(_ line: String, existing: [ScriptCommand]) throws -> ScriptCommand {
        var words = line.split(whereSeparator: \.isWhitespace).map(String.init)
        var aliases: [String] = []
        for word in words where word.hasPrefix("alias=") {
            aliases += word.dropFirst("alias=".count).split { "、，,".contains($0) }.map(plain)
        }
        words.removeAll { $0.hasPrefix("alias=") }
        guard let first = words.first, !key(first).isEmpty else { throw ReasonError("没写是什么命令") }
        guard !first.contains(where: { "、，,".contains($0) }) else { throw ReasonError("一行只写一条命令，几条就写几行，别的叫法写成 alias=") }

        var command = ScriptCommand(plain(first), aliases: aliases)
        var rest = words.dropFirst()
        if let second = rest.first, !isArgument(second) {
            command.subcommand = plain(second)
            rest = rest.dropFirst()
        }
        let arguments = rest.prefix(while: isArgument)
        command.arguments = arguments.joined(separator: " ")
        command.summary = rest.dropFirst(arguments.count).joined(separator: " ")
        try command.check(against: existing)
        return command
    }

    private static func isArgument(_ word: String) -> Bool { word.hasPrefix("<") || word.hasPrefix("[") }

    /// 前面的斜杠可写可不写。
    private static func plain(_ word: some StringProtocol) -> String {
        word.first == "/" || word.first == "／" ? String(word.dropFirst()) : String(word)
    }

    /// 同一个脚本里也不能重复，不然不知道说的是哪一条。
    private func check(against existing: [ScriptCommand]) throws {
        for word in topWords where Self.reserved.contains(Self.key(word)) { throw ReasonError("“\(word)”是 BubbleShell 自己要用的，换一个") }
        if let other = existing.first(where: { Self.key($0.word) != Self.key(word) && $0.topWords.contains { Self.key($0) == Self.key(word) } }) {
            throw ReasonError("“\(word)”已经是“\(other.name)”的了")
        }
        let own = [subcommand ?? word] + aliases
        var seen: Set<String> = []
        for text in own {
            let key = Self.key(text)
            guard !key.isEmpty, seen.insert(key).inserted else { throw ReasonError("“\(text)”写了两次") }
            let taken = existing.first { other in
                if subcommand == nil {
                    // 别的命令的第一个词，和它自己的别名，都是独立的词。
                    let isOther = other.subcommand == nil || Self.key(other.word) != Self.key(word)
                    return isOther && other.topWords.contains { Self.key($0) == key }
                }
                return other.subcommand != nil && Self.key(other.word) == Self.key(word)
                    && ([other.subcommand ?? ""] + other.aliases).contains { Self.key($0) == key }
            }
            guard let taken else { continue }
            if taken.name == name { throw ReasonError("命令“\(name)”写了两次") }
            throw ReasonError(taken.name == text ? "“\(text)”已经是另一条命令了" : "“\(text)”已经是“\(taken.name)”的了")
        }
    }

    /// 能单独发的词。
    var topWords: [String] { subcommand == nil ? [word] + aliases : [word] }

    /// 后面跟的这个词，说的是不是这条子命令。
    func isCalled(_ text: some StringProtocol) -> Bool {
        guard let subcommand else { return false }
        return ([subcommand] + aliases).contains { Self.key($0) == Self.key(text) }
    }
}

extension ScriptInfo {
    /// 发哪些词能运行它。同一个词后面跟不同的子命令，只算一个。
    public var words: [String] {
        var seen: Set<String> = []
        return commands.flatMap(\.topWords).filter { seen.insert(ScriptCommand.key($0)).inserted }
    }

    /// 发来的是别名时，脚本声明的正式写法。
    func official(_ word: String) -> String {
        commands.first { $0.topWords.contains { ScriptCommand.key($0) == ScriptCommand.key(word) } }?.word ?? word
    }

    /// 命令后面的文字，开头是子命令或它的别名时，换成声明里的写法。没声明过的原样留着，由脚本自己看。
    func official(_ text: String, after word: String) -> String {
        let first = text.prefix { !$0.isWhitespace }
        guard let command = commands.first(where: { ScriptCommand.key($0.word) == ScriptCommand.key(word) && $0.isCalled(first) }),
              let subcommand = command.subcommand
        else { return text }
        return subcommand + text.dropFirst(first.count)
    }

    /// 一个词下面的几条，没有子命令的那条排在最前。
    func commands(under word: String) -> [ScriptCommand] {
        let word = official(word)
        let all = commands.filter { ScriptCommand.key($0.word) == ScriptCommand.key(word) }
        return all.filter { $0.subcommand == nil } + all.filter { $0.subcommand != nil }
    }

    /// 后面要写的参数。声明里没写的，按 @param 来。
    public func arguments(of command: ScriptCommand) -> String {
        command.arguments.isEmpty && command.subcommand == nil ? usage : command.arguments
    }
}
