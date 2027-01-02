import AppKit

/// 有窗口时才在程序坞里显示图标。窗口都关掉以后只留菜单栏的，脚本和定时照常运行。
@MainActor
enum DockIcon {
    /// 窗口还在打开或关上的路上，先别收起图标。
    private static var holds = 0

    /// 开着的和收进程序坞的窗口。等回答的小窗口浮在别的 app 上面，不算。
    static var windows: [NSWindow] {
        NSApp.windows.filter { window in
            (window.isVisible || window.isMiniaturized)
                && window.styleMask.contains(.titled) && !window.styleMask.contains(.nonactivatingPanel)
        }
    }

    /// 系统设置里的“在程序坞中显示建议 App 和最近使用的 App”，默认开着。开着时程序坞会把收起来的图标留在那一段，app 自己拿不掉。
    static var staysInRecents: Bool {
        CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        return CFPreferencesCopyAppValue("show-recents" as CFString, "com.apple.dock" as CFString) as? Bool ?? true
    }

    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension") { NSWorkspace.shared.open(url) }
    }

    static func watch() {
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification
        ]
        for name in names {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in update() }
            }
        }
        // 通知来的时候窗口还没有真的关上。用 Command + W 关的，顶部的“文件”还亮着，马上收起图标的话，下次打开时它会一直亮着。
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in hold(seconds: 0.4) }
        }
        // 刚启动时主窗口可能还没出来。
        hold(seconds: 5)
    }

    /// 打开窗口并拿到最前面。图标要先回来，不然窗口会留在别的 app 后面，屏幕顶部也没有菜单。
    static func open(_ window: () -> Void) {
        hold(seconds: 2)
        show(true)
        window()
        // 系统要过一轮才认这个变化，马上切过来的话顶部的菜单点不动。
        DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
    }

    private static func hold(seconds: Double) {
        holds += 1
        Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            holds -= 1
            update()
        }
    }

    private static func update() {
        // 按 Command + H 隐藏的窗口还在，要留着图标才能点回来。
        guard !NSApp.isHidden else { return }
        if !windows.isEmpty { show(true) } else if holds == 0 { show(false) }
    }

    private static func show(_ isShown: Bool) {
        let policy: NSApplication.ActivationPolicy = isShown ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }
}
