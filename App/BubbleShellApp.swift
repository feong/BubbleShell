import AgentCore
import SwiftUI

struct BubbleShellApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        // 放在第一个，打开 app 就会显示。
        Window("BubbleShell", id: MainWindow.id) {
            MainWindow().environmentObject(model)
        }
        .defaultSize(width: 1040, height: 700)
        .commands { AppCommands(model: model) }

        Settings { SettingsWindow().environmentObject(model) }

        MenuBarExtra {
            MenuBarContent().environmentObject(model)
        } label: {
            Image(systemName: model.isHealthy ? "terminal" : "exclamationmark.triangle")
                .accessibilityLabel("BubbleShell")
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard LocationReminder.allowsStarting() else { return NSApp.terminate(nil) }
        AppModel.shared.start()
    }

    /// 关掉窗口后继续按时运行脚本，从程序坞或菜单栏可以再打开。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// 点程序坞图标时，把关掉的主窗口再显示出来。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows, MainWindow.current != nil else { return true }
        MainWindow.show()
        return false
    }

    /// 编辑器里还有没保存的，先问一声再退出。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard EditorWindows.shared.hasUnsaved else { return .terminateNow }
        Task { sender.reply(toApplicationShouldTerminate: await EditorWindows.shared.closeAll()) }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { AppModel.shared.save() }
}

/// 屏幕顶部的菜单。
private struct AppCommands: Commands {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新建脚本…") {
                show(.scripts)
                model.askForNewScript(.plain)
            }
            .keyboardShortcut("n")
        }
        CommandGroup(before: .saveItem) {
            Button("保存") { EditorWindows.shared.saveFront() }
                .keyboardShortcut("s")
                .disabled(model.frontEditor == nil)
        }
        CommandGroup(after: .textEditing) {
            // 系统自带的查找栏，编辑脚本时能用。
            Button("查找…") { EditorWindows.shared.find(.showFindInterface) }
                .keyboardShortcut("f")
                .disabled(model.frontEditor == nil)
            Button("查找并替换…") { EditorWindows.shared.find(.showReplaceInterface) }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(model.frontEditor == nil)
            Button("查找下一个") { EditorWindows.shared.find(.nextMatch) }
                .keyboardShortcut("g")
                .disabled(model.frontEditor == nil)
        }
        CommandGroup(replacing: .help) {
            Button("授权引导…") {
                openWindow(id: MainWindow.id)
                model.openGuide()
            }
        }
        CommandMenu("脚本") {
            Button("试运行") { EditorWindows.shared.tryFront() }
                .keyboardShortcut("r")
                .disabled(model.frontEditor == nil)
            Divider()
            ForEach(Array(Page.allCases.enumerated()), id: \.element) { index, page in
                Button("显示\(page.title)") { show(page) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
            }
            Button("打开脚本文件夹") { model.openScriptsFolder() }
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
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Text(model.messagingHealth.text)
        if !model.questions.isEmpty {
            Button("回答 \(model.questions.count) 个问题…") { QuestionWindow.shared.show() }
        }
        if model.quiet.isOff {
            Menu("免打扰") { QuietChoices(script: nil) }.disabled(model.settings.owner == nil)
        } else {
            Button(model.quiet.all.map { "结束免打扰（\($0.ending)）" } ?? "结束 \(model.quiet.scripts.count) 个脚本的免打扰") { model.unmute(nil) }
        }
        ForEach(model.active) { run in
            Button("停止“\(run.script)”") { model.stop(run.script) }
        }
        Divider()
        // 只列出不用填参数的，点了就能跑。
        Menu("运行脚本") {
            ForEach(model.scripts.filter { script in script.parameters.allSatisfy { $0.fallback != nil } }) { script in
                Button(script.name) {
                    model.run(script.fileName, arguments: [])
                    // 设置没填全，要在主窗口上填。
                    if model.scriptSheet != nil {
                        model.showScript(script.fileName)
                        openWindow(id: MainWindow.id)
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
            }
        }
        .disabled(model.scripts.isEmpty)
        Toggle("按时运行脚本", isOn: $model.settings.general.runsSchedules)
        Toggle("收 iMessage", isOn: $model.settings.messaging.isReceiving)
        Divider()
        ForEach(Page.allCases) { page in
            Button(page.title) {
                model.page = page
                openWindow(id: MainWindow.id)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        Button("设置…") {
            openSettings()
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        Button("退出") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
