import Foundation

/// 一个文件现在能不能读。
public enum FileAccess: Equatable, Sendable {
    case readable
    case denied
    case missing
    case failed(Int32)

    /// 真的打开一次。系统没有查询权限的接口，只有试了才知道。
    public static func check(_ path: String) -> FileAccess {
        let descriptor = open(path, O_RDONLY | O_CLOEXEC)
        guard descriptor < 0 else {
            close(descriptor)
            return .readable
        }
        switch errno {
        case EPERM, EACCES: return .denied
        case ENOENT: return .missing
        default: return .failed(errno)
        }
    }
}

/// 系统设置里"完全磁盘访问权限"的两种样子。
public enum PermissionStyle: Equatable, Sendable {
    /// macOS 27.3 起：手动添加 app，再选"选取文件夹"或"绕过系统保护"。
    case folderChoice
    /// 更早的系统：列表里一个开关。
    case simpleSwitch

    public init(major: Int, minor: Int) {
        self = (major, minor) >= (27, 3) ? .folderChoice : .simpleSwitch
    }

    public var other: PermissionStyle { self == .folderChoice ? .simpleSwitch : .folderChoice }
}

/// macOS 27.3 起的两种给法。
public enum ReadingScope: String, CaseIterable, Identifiable, Sendable {
    case messagesFolder, wholeMac

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .messagesFolder: return "选取文件夹"
        case .wholeMac: return "绕过系统保护"
        }
    }

    public var explanation: String {
        switch self {
        case .messagesFolder:
            return "权限小，推荐先试。BubbleShell 和它运行的脚本只多出“信息”这一个文件夹。这种给法还没有在足够多的 Mac 上确认过，做完仍然读不到的话，改用“绕过系统保护”。"
        case .wholeMac:
            return "权限大。BubbleShell 和它运行的脚本能读取、更改和删除这台 Mac 上的所有文件。选文件夹不起作用，或者脚本要处理其他受保护的文件夹时才用。"
        }
    }
}

/// 权限为什么没有了。
public enum AccessLoss: Equatable, Sendable {
    case neverGranted
    /// 换了新版，系统不认原来的授权。
    case afterUpdate
    /// 同一个版本以前可以，现在不行，多半是在系统设置里关掉了。
    case revoked
}

/// 记住哪一份 app 得到过授权。更新后授权失效时，靠它说清原因，并接着上次的引导往下走。
public struct AccessRecord: Codable, Equatable, Sendable {
    public var readingBuild: String?
    public var sendingBuild: String?
    /// 引导开着的时候重新打开 app，要接着显示。
    public var isGuideOpen = false
    /// 在这一份 app 里点过"以后再说"，不再自动弹出来。
    public var postponedBuild: String?

    public init() {}

    enum CodingKeys: String, CodingKey { case readingBuild, sendingBuild, isGuideOpen, postponedBuild }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        readingBuild = try c.decodeIfPresent(String.self, forKey: .readingBuild)
        sendingBuild = try c.decodeIfPresent(String.self, forKey: .sendingBuild)
        isGuideOpen = try c.value(.isGuideOpen, or: false)
        postponedBuild = try c.decodeIfPresent(String.self, forKey: .postponedBuild)
    }

    public func readingLoss(build: String) -> AccessLoss {
        guard let readingBuild else { return .neverGranted }
        return readingBuild == build ? .revoked : .afterUpdate
    }

    public func sendingLoss(build: String) -> AccessLoss {
        guard let sendingBuild else { return .neverGranted }
        return sendingBuild == build ? .revoked : .afterUpdate
    }

    public func shouldOpenGuide(build: String, canRead: Bool) -> Bool {
        isGuideOpen || (!canRead && postponedBuild != build)
    }
}

/// 引导里的步骤，用 Markdown 的粗体标出要点的东西。
public enum AccessGuidance {
    public static let messagesFolder = "~/Library/Messages"

    /// isReplacing：列表里还留着旧的 BubbleShell，要先删掉。
    public static func readingSteps(style: PermissionStyle, scope: ReadingScope, isReplacing: Bool) -> [String] {
        var steps: [String] = []
        switch style {
        case .folderChoice:
            steps.append("点下面的 **打开系统设置**，再点 **完全磁盘访问权限**。")
            if isReplacing {
                steps.append("选中列表里旧的 BubbleShell，点 **−** 删掉。列表里没有的话，回上一页到 **文件与文件夹** 里找。")
            }
            steps.append("在 **完全磁盘访问权限** 里点 **+**，从“应用程序”里选 BubbleShell，点添加。")
            switch scope {
            case .messagesFolder:
                steps.append("在弹出的窗口里点 **选取文件夹**。")
                steps.append("按 **Command + Shift + G**，输入 `\(messagesFolder)`，按回车，确认选取，再按提示允许。")
            case .wholeMac:
                steps.append("在弹出的窗口里点 **绕过系统保护**，逐条看完并确认。")
                steps.append("打开完全磁盘访问权限，按提示输入密码。")
            }
        case .simpleSwitch:
            steps.append("点下面的 **打开系统设置**，会直接到 **完全磁盘访问权限**。")
            if isReplacing {
                steps.append("选中列表里旧的 BubbleShell，点 **−** 删掉。只把开关关了再开没有用。")
                steps.append("点 **+**，从“应用程序”里选 BubbleShell，确认它的开关是打开的。")
            } else {
                steps.append("打开 BubbleShell 的开关。列表里没有它的话，点 **+**，从“应用程序”里选。")
            }
        }
        steps.append("回到这里。几秒后没有变成“已完成”，就点 **重新打开 BubbleShell**，引导会接着显示。")
        return steps
    }

    /// 系统设置的地址。macOS 27.3 起不能直接打开"完全磁盘访问权限"，只能到上一层。
    public static func readingSettings(_ style: PermissionStyle) -> URL? {
        let page = "x-apple.systempreferences:com.apple.preference.security"
        return URL(string: style == .folderChoice ? page : page + "?Privacy_AllFiles")
    }

    public static let automationSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")

    /// 放在这些地方的 app，授权容易失效：系统会从临时位置运行它，或者之后还要搬走。
    public static func shouldMoveToApplications(_ path: String) -> Bool {
        path.contains("/AppTranslocation/") || path.contains("/Downloads/") || path.hasPrefix("/Volumes/")
    }
}
