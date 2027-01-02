import Foundation

/// 收到消息时，哪条命令归哪个脚本。命令写在脚本里，在整个 app 里不能重复：几个脚本写了同一条时，先用上的响应，后来的排在后面等。
public struct CommandTable: Equatable, Sendable {
    public struct Command: Equatable, Sendable {
        /// 脚本里写的样子，也可能是别名。
        public var word: String
        public var script: String
    }

    /// 现在会响应的。
    public private(set) var commands: [Command] = []
    /// 每条命令排着哪些脚本，先用上的在前。存在设置里，重开 app 次序也不变。
    public private(set) var order: [String: [String]] = [:]

    /// 没对上命令的消息也只能归一个脚本，和命令一样排队。命令不会是空的，所以用空的当它的键。
    private static let anything = ""

    public init(scripts: [ScriptInfo], settings: AppSettings) {
        var waiting: [String: [String]] = [:]
        for script in scripts {
            let options = settings[script: script.fileName]
            // 没有允许任何人用的，响应不了，也不占着命令。
            guard options.isEnabled, options.message?.allowed.isEmpty == false else { continue }
            for word in script.words { waiting[Self.key(word), default: []].append(script.fileName) }
            if script.takesAnything { waiting[Self.anything, default: []].append(script.fileName) }
        }
        for (key, names) in waiting {
            // 停用、删掉、不再声明的让出位置，再回来时排到最后。
            let known = (settings.commandOrder[key] ?? []).filter(names.contains)
            order[key] = known + names.filter { !known.contains($0) }
        }
        for script in scripts {
            commands += script.words.filter { order[Self.key($0)]?.first == script.fileName }.map { Command(word: $0, script: script.fileName) }
        }
    }

    func script(for word: some StringProtocol) -> Command? {
        let key = Self.key(word)
        return commands.first { Self.key($0.word) == key }
    }

    /// 没对上命令的消息归谁。
    var fallback: String? { order[Self.anything]?.first }

    /// 这条命令现在归哪个别的脚本。没有别人在用时是 nil。
    public func occupant(of word: String, besides script: String) -> String? { first(Self.key(word), besides: script) }

    /// 没对上命令的消息，现在归哪个别的脚本。
    public func fallbackOccupant(besides script: String) -> String? { first(Self.anything, besides: script) }

    private func first(_ key: String, besides script: String) -> String? { order[key]?.first.flatMap { $0 == script ? nil : $0 } }

    private static func key(_ word: some StringProtocol) -> String { ScriptCommand.key(word) }

    // MARK: 声明

    /// 在脚本开头加上声明，跟在说明后面，一行一个。
    static func declare(_ declarations: [String], in text: String, fileExtension: String) -> String {
        var lines = text.components(separatedBy: "\n")
        var index = lines.first?.hasPrefix("#!") == true ? 1 : 0
        var marker = ["js": "//", "mjs": "//", "swift": "//", "applescript": "--", "lua": "--"][fileExtension.lowercased()] ?? "#"
        let first = lines[index...].firstIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if let first, let used = ScriptLibrary.commentMarker(of: lines[first].trimmingCharacters(in: .whitespaces)) {
            marker = used
            index = first + 1
        }
        lines.insert(contentsOf: declarations.map { "\(marker) \($0)" }, at: index)
        return lines.joined(separator: "\n")
    }
}

extension ScriptLibrary {
    /// 先当文件名找，没有再当脚本声明的命令找。收 iMessage 的脚本里归谁，这里也归谁。
    func find(_ name: String, orCommandIn settings: AppSettings) throws -> ScriptInfo {
        do { return try find(name) } catch ScriptError.notFound(_) {
            let scripts = list()
            if let owner = CommandTable(scripts: scripts, settings: settings).script(for: name)?.script { return try find(owner) }
            let key = ScriptCommand.key(name)
            let declaring = scripts.filter { $0.words.contains { ScriptCommand.key($0) == key } }
            guard let script = declaring.first else { throw ScriptError.notFound(name) }
            guard declaring.count == 1 else { throw ReasonError("有几个脚本都声明了命令“\(name)”，请写文件名。") }
            return script
        }
    }
}

/// 从 0.4.0 更新时，把填在设置里的命令写进脚本的结果。
public struct CommandMove: Equatable, Sendable {
    public struct Edit: Equatable, Sendable {
        public var script: String
        /// 改之前的内容。
        public var previous: String
    }

    public var edits: [Edit] = []
    /// 没能写进去的。命令还留在设置里，下次打开 app 时再试。
    public var failures: [String] = []
}

extension AppSettings {
    /// 脚本或设置变了以后，重新排一遍命令。
    public mutating func arrangeCommands(of scripts: [ScriptInfo]) { commandOrder = CommandTable(scripts: scripts, settings: self).order }

    /// 0.4.0 以前，命令填在设置里。写进脚本，原来的命令就照样能用。脚本里已经声明了的，以脚本为准。
    public mutating func moveCommands(into library: ScriptLibrary) -> CommandMove {
        var result = CommandMove()
        let library = Dictionary(library.list().map { ($0.fileName, $0) }, uniquingKeysWith: { first, _ in first })
        for (name, options) in scripts.sorted(by: { $0.key < $1.key }) {
            guard let old = options.message, old.takesAnything || !old.oldCommands.isEmpty else { continue }
            var commands: [ScriptCommand] = []
            // 那时命令只能是一个词。
            for word in old.oldCommands where !word.contains(where: \.isWhitespace) {
                if let command = try? ScriptCommand.parse(word, existing: commands) { commands.append(command) }
            }
            let declarations = commands.map { "@command \($0.word)" } + (old.takesAnything ? ["@anything"] : [])
            if let script = library[name], script.commands.isEmpty, !script.takesAnything, !declarations.isEmpty {
                do {
                    var document = try ScriptDocument(opening: script.url)
                    let previous = document.savedText
                    try document.save(CommandTable.declare(declarations, in: previous, fileExtension: script.url.pathExtension))
                    result.edits.append(.init(script: name, previous: previous))
                } catch {
                    result.failures.append(name)
                    continue
                }
            }
            scripts[name]?.message?.oldCommands = []
            scripts[name]?.message?.takesAnything = false
        }
        return result
    }
}
