import Foundation

/// app 用到的所有本地路径。
public struct AppPaths: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    public var configurationFile: URL { root.appendingPathComponent("config.json") }
    public var scheduleFile: URL { root.appendingPathComponent("schedule.json") }
    public var cursorFile: URL { root.appendingPathComponent("cursor.json") }
    public var historyFile: URL { root.appendingPathComponent("history.sqlite") }
    public var scriptsDirectory: URL { root.appendingPathComponent("Scripts", isDirectory: true) }
    public var outgoingDirectory: URL { root.appendingPathComponent("Outgoing", isDirectory: true) }

    /// 默认放在"应用程序支持"目录。设置环境变量 BUBBLESHELL_HOME 可以换到别处，自动测试用的就是它。
    public static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) -> AppPaths {
        if let custom = environment["BUBBLESHELL_HOME"], !custom.isEmpty {
            return AppPaths(root: URL(fileURLWithPath: custom, isDirectory: true))
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return AppPaths(root: support.appendingPathComponent("BubbleShell", isDirectory: true))
    }

    /// 系统"信息"的本机数据库。
    public static var messagesDatabase: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db")
    }

    /// 建好目录，只允许当前用户读写。
    public func prepare() throws {
        for directory in [root, scriptsDirectory, outgoingDirectory] {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
    }
}
