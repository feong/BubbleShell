import Darwin
import Foundation

/// app 放得对不对。授权、快捷指令和 AI 工具都按位置来认它，放在会变的地方，以后都会失效。
public enum AppLocation: Equatable, Sendable {
    /// 在"应用程序"里，或者是自己编译出来的，怎么放都行。
    case settled
    /// 在打开的安装包里，或者系统给的临时位置：从网上下载、没有拖动过的 app，系统每次换一个地方运行它。
    case temporary
    /// 下载来的，放在了"应用程序"以外的地方。
    case misplaced

    /// isDownloaded 是系统给下载来的文件做的记号，自己编译的没有。
    public init(path: String, home: String, isReadOnly: Bool, isDownloaded: Bool) {
        if path.contains("/AppTranslocation/") || (path.hasPrefix("/Volumes/") && isReadOnly) {
            self = .temporary
        } else if isDownloaded, !path.hasPrefix("/Applications/"), !path.hasPrefix("\(home)/Applications/") {
            self = .misplaced
        } else {
            self = .settled
        }
    }

    /// 按 app 现在的位置和系统做的记号来看。
    public init(of app: URL, home: String = NSHomeDirectory()) {
        self.init(
            path: app.path, home: home,
            isReadOnly: (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly ?? false,
            isDownloaded: getxattr(app.path, "com.apple.quarantine", nil, 0, 0, 0) >= 0
        )
    }
}
