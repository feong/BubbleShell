import AgentCore
import SwiftUI

@main
struct BubbleShellApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        // 放在第一个，打开 app 就会显示。
        Window("BubbleShell", id: MainWindow.id) {
            MainWindow()
                .environmentObject(model)
        }
        .defaultSize(width: 980, height: 660)
        .commands { AppCommands(model: model) }

        MenuBarExtra {
            MenuBarContent()
                .environmentObject(model)
        } label: {
            Image(systemName: model.isHealthy ? "terminal" : "exclamationmark.triangle")
                .accessibilityLabel("BubbleShell")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in AppModel.shared.start() }
    }

    /// 关掉窗口后继续在后台收消息，从程序坞或菜单栏可以再打开。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// 点程序坞图标时，把关掉的主窗口再显示出来。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows,
              let window = sender.windows.first(where: { $0.identifier?.rawValue.hasPrefix(MainWindow.id) ?? false })
        else { return true }
        window.makeKeyAndOrderFront(nil)
        return false
    }
}

/// 屏幕顶部的菜单。
private struct AppCommands: Commands {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("设置…") { show(.settings) }
                .keyboardShortcut(",")
        }
        CommandGroup(replacing: .newItem) {
            Button("新建定时任务…") {
                show(.tasks)
                model.taskEditor = TaskEditorState(task: nil)
            }
            .keyboardShortcut("n")
        }
        CommandMenu("前往") {
            ForEach(Array(Page.allCases.enumerated()), id: \.element) { index, page in
                Button(page.title) { show(page) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
            }
        }
    }

    private func show(_ page: Page) {
        model.page = page
        openWindow(id: MainWindow.id)
    }
}

private struct MenuBarContent: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.statusLine)
        Divider()
        Toggle("允许遥控", isOn: $model.configuration.remoteControlEnabled)
        Toggle("局域网接口", isOn: $model.configuration.api.enabled)
        Divider()
        Button("打开主窗口") { show(model.page ?? .overview) }
        Button("控制台") { show(.console) }
        Button("历史") { show(.history) }
        Divider()
        Button("退出") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func show(_ page: Page) {
        model.page = page
        openWindow(id: MainWindow.id)
        NSApp.activate(ignoringOtherApps: true)
    }
}
