import AgentCore
import SwiftUI

/// 每个脚本一个编辑窗口。再点一次“编辑”，是把已经开着的那个拿到前面来。
@MainActor
final class EditorWindows {
    static let shared = EditorWindows()

    private var controllers: [String: EditorWindow] = [:]

    func open(_ script: ScriptInfo, replacingWith text: String? = nil) {
        if let existing = controllers[script.fileName] {
            existing.showWindow(nil)
            if let text { existing.editor.replace(with: text) }
            return
        }
        do {
            let controller = EditorWindow(try EditorModel(script: script))
            controllers[script.fileName] = controller
            if let text { controller.editor.replace(with: text) }
            controller.showWindow(nil)
        } catch {
            AppModel.shared.alertMessage = error.localizedDescription
        }
    }

    fileprivate func closed(_ name: String) { controllers[name] = nil }

    /// 改名、删除、恢复原样之前先关掉。有没保存的会问，选取消就返回 false。
    func close(_ name: String) async -> Bool {
        guard let controller = controllers[name] else { return true }
        guard await controller.confirmClosing() else { return false }
        controller.close()
        return true
    }

    var hasUnsaved: Bool { controllers.values.contains { $0.editor.isEdited } }

    func closeAll() async -> Bool {
        for name in controllers.keys.sorted() {
            guard await close(name) else { return false }
        }
        return true
    }

    // MARK: 菜单里的命令，作用于最前面的编辑窗口

    private var front: EditorWindow? { controllers.values.first { $0.window?.isKeyWindow ?? false } }

    func saveFront() {
        guard let editor = front?.editor else { return }
        Task { await editor.save() }
    }

    func tryFront() { front?.editor.tryOut() }

    func find(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        front?.editor.textView?.performTextFinderAction(item)
    }
}

@MainActor
private final class EditorWindow: NSWindowController, NSWindowDelegate {
    let editor: EditorModel

    init(_ editor: EditorModel) {
        self.editor = editor
        let window = NSWindow(contentViewController: NSHostingController(rootView: EditorView(editor: editor).environmentObject(AppModel.shared)))
        window.title = editor.name
        window.identifier = NSUserInterfaceItemIdentifier("editor-\(editor.name)")
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 920, height: 600))
        window.tabbingIdentifier = "editor"
        super.init(window: window)
        window.delegate = self
        shouldCascadeWindows = true
        window.center()
        editor.editedChanged = { [weak window] isEdited in
            window?.isDocumentEdited = isEdited
            if isEdited {
                AppModel.shared.unsavedScripts.insert(editor.name)
            } else {
                AppModel.shared.unsavedScripts.remove(editor.name)
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("不从文件里载入") }

    /// 有没保存的修改时问一声。可以关了返回 true。
    func confirmClosing() async -> Bool {
        guard editor.isEdited else { return true }
        switch await editor.ask("要保存对“\(editor.name)”的修改吗？", "不保存的话，这些修改会丢掉。", ["保存", "取消", "不保存"]) {
        case 0: return await editor.save()
        case 2: return true
        default: return false
        }
    }

    /// 要问的时候先不关，等用户选了再关。
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard editor.isEdited else { return true }
        Task { if await confirmClosing() { close() } }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        if editor.isRunning { editor.stop() }
        AppModel.shared.unsavedScripts.remove(editor.name)
        if AppModel.shared.frontEditor == editor.name { AppModel.shared.frontEditor = nil }
        EditorWindows.shared.closed(editor.name)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        AppModel.shared.frontEditor = editor.name
        editor.checkFile()
    }

    func windowDidResignKey(_ notification: Notification) {
        if AppModel.shared.frontEditor == editor.name { AppModel.shared.frontEditor = nil }
    }
}
