import Foundation

public struct ScriptInfo: Identifiable, Equatable, Sendable {
    public var id: String { fileName }
    public var fileName: String
    /// 脚本开头第一行注释，没有就是空。
    public var summary: String
    public var url: URL

    public init(fileName: String, summary: String, url: URL) {
        self.fileName = fileName
        self.summary = summary
        self.url = url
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
        case .notFound(let name): return "没有叫“\(name)”的脚本。发 /scripts 看全部。"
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
            .map { ScriptInfo(fileName: $0.lastPathComponent, summary: Self.summary(of: $0), url: $0) }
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

    /// 新建一个空脚本，没写扩展名就当作 .sh。返回文件位置，方便接着打开编辑。
    public func create(named rawName: String) throws -> URL {
        var name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":") else { throw ScriptError.badName(rawName) }
        if (name as NSString).pathExtension.isEmpty { name += ".sh" }
        let url = directory.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw ScriptError.alreadyExists(name) }
        guard FileManager.default.createFile(
            atPath: url.path, contents: Data(Self.template(for: url.pathExtension.lowercased()).utf8),
            attributes: [.posixPermissions: 0o700]
        ) else { throw ScriptError.badName(name) }
        return url
    }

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

    private static func summary(of url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 1024),
              let text = String(data: data, encoding: .utf8)
        else { return "" }
        for line in text.split(separator: "\n").prefix(5) where !line.hasPrefix("#!") {
            for marker in ["#", "//", "--"] where line.hasPrefix(marker) {
                return line.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
            }
        }
        return ""
    }
}
