import Foundation

public struct ScriptInfo: Identifiable, Equatable, Sendable {
    public var id: String { fileName }
    public var fileName: String
    /// 脚本开头第一行注释，没有就是空。
    public var summary: String
    public var url: URL
    /// 开头用 @param 声明的参数。
    public var parameters: [ScriptParameter]
    /// 开头用 @setting 声明的设置项。
    public var settings: [ScriptSetting]
    /// 开头用 @command 声明的命令：iMessage 以其中一个开头时，就运行它。
    public var commands: [ScriptCommand]
    /// 开头写了 @anything：没对上命令的消息也交给它。
    public var takesAnything: Bool
    /// 写得不对的声明，给写脚本的人看。
    public var problems: [String]

    /// 命令后面怎么写参数，可以不写的放在方括号里。
    public var usage: String { parameters.map { $0.fallback == nil ? $0.name : "[\($0.name)]" }.joined(separator: " ") }

    /// 不带扩展名的名字，显示用。
    public var name: String { url.deletingPathExtension().lastPathComponent }

    public init(
        fileName: String, summary: String, url: URL, parameters: [ScriptParameter] = [], settings: [ScriptSetting] = [],
        commands: [ScriptCommand] = [], takesAnything: Bool = false, problems: [String] = []
    ) {
        self.fileName = fileName
        self.summary = summary
        self.url = url
        self.parameters = parameters
        self.settings = settings
        self.commands = commands
        self.takesAnything = takesAnything
        self.problems = problems
    }
}

public enum ScriptError: LocalizedError, Equatable {
    case notFound(String)
    case ambiguous(String)
    case notRunnable(String)
    case badName(String)
    case alreadyExists(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let name): return "没有叫“\(name)”的脚本。"
        case .ambiguous(let name): return "有几个脚本都叫“\(name)”，请写上扩展名。"
        case .notRunnable(let name): return "“\(name)”没有执行权限，也不是认识的脚本类型。"
        case .badName(let name): return "“\(name)”不能用作文件名。"
        case .alreadyExists(let name): return "已经有叫“\(name)”的脚本了。"
        }
    }
}

/// 脚本目录。只能运行目录里直接放着的文件，名字必须和文件对得上，不接受路径。
public struct ScriptLibrary: Sendable {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    public func list() -> [ScriptInfo] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        return files
            .filter { url in
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
            }
            .map(Self.info(of:))
            .sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
    }

    public func find(_ name: String) throws -> ScriptInfo {
        let scripts = list()
        let wanted = name.precomposedStringWithCanonicalMapping.lowercased()
        func matches(_ candidate: String) -> Bool {
            candidate.precomposedStringWithCanonicalMapping.lowercased() == wanted
        }
        if let exact = scripts.first(where: { matches($0.fileName) }) { return exact }
        let byStem = scripts.filter { matches($0.url.deletingPathExtension().lastPathComponent) }
        guard let match = byStem.first else { throw ScriptError.notFound(name) }
        guard byStem.count == 1 else { throw ScriptError.ambiguous(name) }
        return match
    }

    /// 新建一个脚本，没写扩展名就当作 .sh。没给内容时按类型写好开头。
    @discardableResult
    public func create(named rawName: String, content: String? = nil) throws -> URL {
        let name = try Self.fileName(from: rawName)
        let url = directory.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw ScriptError.alreadyExists(name) }
        guard FileManager.default.createFile(
            atPath: url.path, contents: Data((content ?? Self.template(for: url.pathExtension.lowercased())).utf8),
            attributes: [.posixPermissions: 0o700]
        ) else { throw ScriptError.badName(name) }
        return url
    }

    /// 改名，没写扩展名就沿用原来的。返回新的文件名。
    public func rename(_ script: ScriptInfo, to rawName: String) throws -> String {
        let name = try Self.fileName(from: rawName, defaultExtension: script.url.pathExtension)
        guard name != script.fileName else { return name }
        let url = directory.appendingPathComponent(name)
        // 只改大小写时，系统会说新名字已经存在，那其实是同一个文件。
        guard name.lowercased() == script.fileName.lowercased() || !FileManager.default.fileExists(atPath: url.path) else {
            throw ScriptError.alreadyExists(name)
        }
        try FileManager.default.moveItem(at: script.url, to: url)
        return name
    }

    /// 只能是一个文件名，不能指到别的文件夹去。
    static func fileName(from text: String, defaultExtension: String = "sh") throws -> String {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isPlain = !name.contains("/") && !name.contains(":") && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
        guard !name.isEmpty, !name.hasPrefix("."), isPlain else { throw ScriptError.badName(text) }
        guard (name as NSString).pathExtension.isEmpty, !defaultExtension.isEmpty else { return name }
        return "\(name).\(defaultExtension)"
    }

    /// 试运行用的临时副本，放在同一个目录里，脚本按相对位置找别的文件也找得到。以点开头，不会出现在列表里。
    func makeDraft(of name: String, content: Data) throws -> ScriptInfo {
        let original = directory.appendingPathComponent(name).resolvingSymlinksInPath()
        let permissions = try? FileManager.default.attributesOfItem(atPath: original.path)[.posixPermissions]
        let url = directory.appendingPathComponent("\(Self.draftPrefix)\(UUID().uuidString.prefix(8))-\(name)")
        guard FileManager.default.createFile(
            atPath: url.path, contents: content, attributes: [.posixPermissions: permissions ?? 0o700]
        ) else { throw ReasonError("没能写临时文件，脚本没有运行。") }
        return Self.info(of: url)
    }

    func removeDraft(_ draft: ScriptInfo) { try? FileManager.default.removeItem(at: draft.url) }

    /// 上次退出时还在试运行的话，临时副本会留下来，启动时清掉。
    public func removeOldDrafts() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix(Self.draftPrefix) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    private static let draftPrefix = ".试运行-"

    /// 把别处的脚本复制进来，原文件不动。
    public func add(copying source: URL) throws {
        let destination = directory.appendingPathComponent(source.lastPathComponent)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw ScriptError.alreadyExists(source.lastPathComponent)
        }
        try FileManager.default.copyItem(at: source, to: destination)
    }

    private static func template(for fileExtension: String) -> String {
        switch fileExtension {
        case "py": return "#!/usr/bin/env python3\n# 这一行会显示为脚本说明\nimport sys\n\nprint(\"你好\", *sys.argv[1:])\n"
        case "rb": return "#!/usr/bin/env ruby\n# 这一行会显示为脚本说明\n\nputs \"你好 #{ARGV.join(\" \")}\"\n"
        case "js", "mjs": return "#!/usr/bin/env node\n// 这一行会显示为脚本说明\n\nconsole.log(\"你好\", ...process.argv.slice(2));\n"
        case "applescript": return "#!/usr/bin/osascript\n-- 这一行会显示为脚本说明\n\non run argv\n    return \"你好\"\nend run\n"
        case "zsh": return "#!/bin/zsh\n# 这一行会显示为脚本说明\n\necho \"你好 $*\"\n"
        default: return "#!/bin/bash\n# 这一行会显示为脚本说明\nset -euo pipefail\n\necho \"你好 $*\"\n"
        }
    }

    /// 有执行权限的直接运行；没有的按扩展名选解释器。参数原样传给脚本，不经过 shell。
    public func command(for script: ScriptInfo, arguments: [String]) throws -> (executable: URL, arguments: [String]) {
        if FileManager.default.isExecutableFile(atPath: script.url.path) {
            return (script.url, arguments)
        }
        func with(_ path: String, _ prefix: [String] = []) -> (URL, [String]) {
            (URL(fileURLWithPath: path), prefix + [script.url.path] + arguments)
        }
        switch script.url.pathExtension.lowercased() {
        case "sh", "bash", "command": return with("/bin/bash")
        case "zsh": return with("/bin/zsh")
        case "py": return with("/usr/bin/env", ["python3"])
        case "rb": return with("/usr/bin/env", ["ruby"])
        case "js", "mjs": return with("/usr/bin/env", ["node"])
        case "applescript", "scpt": return with("/usr/bin/osascript")
        default: throw ScriptError.notRunnable(script.fileName)
        }
    }

    private static let maximumHeader = 8192

    private static func info(of url: URL) -> ScriptInfo {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return ScriptInfo(fileName: url.lastPathComponent, summary: "", url: url) }
        defer { try? handle.close() }
        return info(of: url, content: (try? handle.read(upToCount: maximumHeader)) ?? Data())
    }

    /// 一行注释以什么开头，不是注释就是 nil。
    static func commentMarker(of line: String) -> String? { ["#", "//", "--"].first { line.hasPrefix($0) } }

    /// 读开头的注释：第一行是说明，@param 是参数，@setting 是设置项，@command 和 @anything 是收到什么消息时运行。编辑器里没保存的也这样读。
    public static func info(of url: URL, content: Data) -> ScriptInfo {
        var info = ScriptInfo(fileName: url.lastPathComponent, summary: "", url: url)
        // 截断处可能正好在一个汉字中间，所以不能要求整段都是有效的 UTF-8；二进制文件不会有注释。
        let data = content.prefix(maximumHeader)
        guard !data.contains(0) else { return info }
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.isEmpty || (index == 0 && text.hasPrefix("#!")) { continue }
            guard let marker = commentMarker(of: text) else { break }
            let comment = text.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
            let words = comment.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            let rest = words.count > 1 ? String(words[1]) : ""
            do {
                switch words.first {
                case "@param":
                    let parameter = try ScriptParameter.parse(rest)
                    if info.parameters.contains(where: { $0.name == parameter.name }) { throw ReasonError("参数“\(parameter.name)”写了两次") }
                    info.parameters.append(parameter)
                case "@setting":
                    let setting = try ScriptSetting.parse(rest)
                    if info.settings.contains(where: { $0.name == setting.name }) { throw ReasonError("设置项“\(setting.name)”写了两次") }
                    info.settings.append(setting)
                case "@command":
                    info.commands.append(try ScriptCommand.parse(rest, existing: info.commands))
                case "@anything":
                    guard rest.isEmpty else { throw ReasonError("后面不用写别的，它接的就是没对上命令的所有消息") }
                    info.takesAnything = true
                default:
                    if info.summary.isEmpty { info.summary = comment }
                }
            } catch {
                info.problems.append("第 \(index + 1) 行的 \(words.first ?? "") 不对：\(error.localizedDescription)。")
            }
        }
        return info
    }
}
