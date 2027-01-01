import Foundation

/// app 用到的所有本地路径。
public struct AppPaths: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    public var settingsFile: URL { root.appendingPathComponent("settings.json") }
    public var scheduleFile: URL { root.appendingPathComponent("schedule.json") }
    /// 脚本自己约好的“过一会儿再运行”。
    public var bookingsFile: URL { root.appendingPathComponent("bookings.json") }
    /// 面板上每张卡片最近一次的内容。
    public var panelFile: URL { root.appendingPathComponent("panel.json") }
    public var remindersFile: URL { root.appendingPathComponent("reminders.json") }
    public var quietFile: URL { root.appendingPathComponent("quiet.json") }
    public var cursorFile: URL { root.appendingPathComponent("cursor.json") }
    public var accessFile: URL { root.appendingPathComponent("access.json") }
    public var questionsFile: URL { root.appendingPathComponent("questions.json") }
    public var historyFile: URL { root.appendingPathComponent("history.sqlite") }
    /// 脚本里的 bubble 命令和系统"快捷指令"通过它找到正在运行的 app。
    public var socketFile: URL { root.appendingPathComponent("bubble.sock") }
    public var scriptsDirectory: URL { root.appendingPathComponent("Scripts", isDirectory: true) }
    public var outgoingDirectory: URL { root.appendingPathComponent("Outgoing", isDirectory: true) }
    /// 放 bubble 命令，运行脚本时排在 PATH 最前面。
    public var toolsDirectory: URL { root.appendingPathComponent("bin", isDirectory: true) }

    /// 默认放在"应用程序支持"目录。设置环境变量 BUBBLESHELL_HOME 可以换到别处，自动测试用的就是它。
    public static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) -> AppPaths {
        if let custom = environment["BUBBLESHELL_HOME"], !custom.isEmpty {
            return AppPaths(root: URL(fileURLWithPath: custom, isDirectory: true))
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return AppPaths(root: support.appendingPathComponent("io.github.feong.BubbleShell", isDirectory: true))
    }

    /// 系统"信息"的本机数据库。
    public static var messagesDatabase: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db")
    }

    /// 建好目录，只允许当前用户读写。
    public func prepare() throws {
        for directory in [root, scriptsDirectory, outgoingDirectory, toolsDirectory] {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
    }

    /// bubble 就是 app 自己的可执行文件换个名字。app 挪了位置，下次启动时会重新指过去。
    public func installTool(executable: URL) throws {
        let link = toolsDirectory.appendingPathComponent(CommandLineTool.name)
        try? FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: executable)
    }
}
