import Foundation

/// 脚本开头用 @setting 声明的一个设置项。在界面上改，改了就存下来，每次运行都变成同名的环境变量。
public struct ScriptSetting: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        case text
        case number
        case choice([String])
        case yesNo
        /// 一段时间，存成 90m、3d 这样。
        case duration
        case folder
        /// 内容只在钥匙串里。
        case secret
    }

    public var id: String { name }
    /// 也是环境变量的名字。
    public var name: String
    public var kind: Kind
    public var question: String
    public var defaultValue: String?
    /// 可以不填，没填时传空文字。
    public var isOptional: Bool

    public init(name: String, kind: Kind = .text, question: String? = nil, defaultValue: String? = nil, isOptional: Bool = false) {
        self.name = name
        self.kind = kind
        self.question = question ?? name
        self.defaultValue = defaultValue
        self.isOptional = isOptional
    }

    /// 没填时用什么。nil 表示必须填。
    public var fallback: String? { defaultValue ?? (isOptional ? "" : nil) }

    public static let yes = ScriptParameter.yes
    public static let no = ScriptParameter.no

    /// 把填的内容整理成要存的样子。不合适时抛出原因。
    public func value(from text: String) throws -> String {
        switch kind {
        case .text: return try plain(.text, text)
        case .number: return try plain(.number, text)
        case .choice(let options): return try plain(.choice(options), text)
        case .yesNo: return try plain(.yesNo, text)
        case .duration:
            guard let seconds = ScheduleParser.duration(text) else { throw ReasonError("要一段时间，例如 90m、2h、3d。") }
            // 已经是这样写的就不动，60m 不改成 1h。
            let isPlain = text.range(of: "^[1-9][0-9]*[smhd]$", options: .regularExpression) != nil
            return isPlain ? text : Self.durationText(seconds)
        case .folder:
            let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard path.hasPrefix("/") || path == "~" || path.hasPrefix("~/") else { throw ReasonError("要完整的路径，以 / 或 ~/ 开头。") }
            return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        case .secret: return text.trimmingCharacters(in: .newlines)
        }
    }

    private func plain(_ kind: ScriptParameter.Kind, _ text: String) throws -> String {
        try ScriptParameter(name: name, kind: kind).value(from: text)
    }

    /// 用能整除的最大单位写，90m、36h、3d。
    public static func durationText(_ seconds: Int) -> String {
        for (unit, length) in [("d", 86400), ("h", 3600), ("m", 60)] where seconds >= length && seconds % length == 0 {
            return "\(seconds / length)\(unit)"
        }
        return "\(seconds)s"
    }

    /// 交给脚本的环境变量。时长另给一个按秒算的，文件夹给完整的路径。
    func variables(for value: String) -> [String: String] {
        switch kind {
        case .duration: return [name: value, "\(name)_SECONDS": ScheduleParser.duration(value).map(String.init) ?? ""]
        case .folder: return [name: (value as NSString).expandingTildeInPath]
        default: return [name: value]
        }
    }

    // MARK: 声明

    /// 读 @setting 后面的内容，例如：KEEP number 保留几份？ default=7
    static func parse(_ line: String) throws -> ScriptSetting {
        let declaration = try Declaration(line)
        if let problem = problem(withName: declaration.name) { throw ReasonError(problem) }
        var setting = ScriptSetting(name: declaration.name, question: declaration.question, isOptional: declaration.isOptional)
        switch declaration.type {
        case nil, "text": setting.kind = .text
        case "number": setting.kind = .number
        case "choice": setting.kind = .choice(try declaration.options())
        case "yesno": setting.kind = .yesNo
        case "duration": setting.kind = .duration
        case "folder": setting.kind = .folder
        case "secret": setting.kind = .secret
        case let type?: throw ReasonError("不认识的类型“\(type)”，可以用 text、number、choice、yesno、duration、folder、secret")
        }
        if let answer = declaration.defaultAnswer {
            guard setting.kind != .secret else { throw ReasonError("密钥不能写在脚本里，去掉 default，在界面上填") }
            do { setting.defaultValue = try setting.value(from: answer) } catch {
                throw ReasonError("默认值不对，\(error.localizedDescription)")
            }
        } else if setting.kind == .yesNo {
            // 开关只有开和关，没有"没填"。
            setting.defaultValue = no
        }
        return setting
    }

    /// 系统、shell 和 BubbleShell 自己要用的，盖掉会让脚本跑不起来。
    private static let reserved: Set<String> = [
        "PATH", "HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "PWD", "OLDPWD", "LANG", "TERM", "IFS", "ENV", "SHLVL",
        "UID", "EUID", "PPID", "SECONDS", "RANDOM", "LINENO", "OPTARG", "OPTIND", "STATUS"
    ]
    private static let reservedPrefixes = ["BUBBLE", "BASH", "DYLD_", "LC_"]

    /// 能不能用作环境变量的名字，不能的话说明原因。
    public static func problem(withName name: String) -> String? {
        guard name.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil else {
            return "名字“\(name)”要当环境变量用，只能是英文字母、数字和下划线，不能以数字开头"
        }
        let upper = name.uppercased()
        guard !reserved.contains(upper), !reservedPrefixes.contains(where: upper.hasPrefix) else {
            return "名字“\(name)”是系统或 BubbleShell 要用的，换一个"
        }
        return nil
    }
}
