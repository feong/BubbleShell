import AppKit

/// 没放进“应用程序”就打开时，提醒先放进去。
@MainActor
enum LocationReminder {
    /// 选了不再提醒的位置。换了地方会再提醒一次。
    private static let key = "acceptedLocation"

    /// 可以接着用时返回 true。
    static func allowsStarting() -> Bool {
        let path = Bundle.main.bundlePath
        let location = AppIdentity.location
        guard location != .settled, UserDefaults.standard.string(forKey: key) != path else { return true }

        let alert = NSAlert()
        alert.messageText = "先把 BubbleShell 放进“应用程序”"
        alert.informativeText = """
        \(location == .temporary ? "现在是从安装窗口或下载的文件夹里直接打开的，系统下次会换一个位置运行它。" : "它现在不在“应用程序”里。")\
        换了位置，给过的权限、快捷指令和定时都可能失效。

        请退出，把它拖进“应用程序”文件夹，再从那里打开。
        """
        alert.addButton(withTitle: "退出")
        alert.addButton(withTitle: "先这样用")
        if location == .misplaced {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "就放在这里，不再提醒"
        }
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            // 安装窗口还开着的话拿到前面来，接着拖就行。
            let volume = URL(fileURLWithPath: "/Volumes/BubbleShell", isDirectory: true)
            if FileManager.default.fileExists(atPath: volume.path) { NSWorkspace.shared.open(volume) }
            return false
        }
        if alert.suppressionButton?.state == .on { UserDefaults.standard.set(path, forKey: key) }
        return true
    }
}
