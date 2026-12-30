import AgentCore
import SwiftUI

@main
struct BubbleShellApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent()
                .environmentObject(model)
        } label: {
            Image(systemName: model.isHealthy ? "terminal" : "exclamationmark.triangle")
                .accessibilityLabel("BubbleShell")
        }

        Window("BubbleShell", id: MainWindow.id) {
            MainWindow()
                .environmentObject(model)
        }
        .defaultSize(width: 860, height: 600)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in AppModel.shared.start() }
    }

    /// 关掉窗口后继续在菜单栏里运行。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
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
        Button("打开主窗口…") {
            openWindow(id: MainWindow.id)
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("打开脚本目录") { model.openScriptsFolder() }
        Divider()
        Button("退出") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
