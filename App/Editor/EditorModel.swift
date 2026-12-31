import AgentCore
import AppKit

/// 一个打开着的脚本：内容、有没有保存、试运行的结果。
@MainActor
final class EditorModel: ObservableObject {
    let name: String
    private(set) var document: ScriptDocument
    private(set) var text: String
    weak var textView: CodeTextView?
    private var isAsking = false

    @Published private(set) var isEdited = false { didSet { if isEdited != oldValue { editedChanged(isEdited) } } }
    /// 改到一半时，文件在别处也被改了。
    @Published private(set) var hasConflict = false
    @Published private(set) var language: ScriptLanguage
    @Published var arguments = ""
    @Published private(set) var isRunning = false
    @Published private(set) var report: RunCenter.Report?
    @Published private(set) var problem: String?
    /// 试运行前要先填好的设置。
    @Published var missing: MissingSettings?

    /// 窗口标题上的小点和列表里的小点。
    var editedChanged: (Bool) -> Void = { _ in }

    private var app: AppModel { AppModel.shared }

    init(script: ScriptInfo) throws {
        name = script.fileName
        document = try ScriptDocument(opening: script.url)
        text = document.savedText
        language = Self.language(name, text)
    }

    private static func language(_ name: String, _ text: String) -> ScriptLanguage {
        ScriptLanguage(fileName: name, firstLine: String(text.prefix { $0 != "\n" }))
    }

    func textChanged(to text: String) {
        self.text = text
        isEdited = text != document.savedText
        let language = Self.language(name, text)
        if language != self.language { self.language = language }
    }

    // MARK: 保存

    /// 存好了返回 true。文件在别处改过时先问，不直接盖掉。
    @discardableResult
    func save() async -> Bool {
        do {
            try document.save(text)
        } catch ScriptDocumentError.changedOnDisk {
            return await resolveConflict()
        } catch ScriptDocumentError.removed {
            guard await ask("“\(name)”已经不在原来的位置了", "可能被移走或删掉了。要按现在的内容重新建一个吗？", ["重新建一个", "取消"]) == 0 else { return false }
            return await overwrite()
        } catch {
            await show(error)
            return false
        }
        saved()
        return true
    }

    private func overwrite() async -> Bool {
        do { try document.save(text, overwriting: true) } catch {
            await show(error)
            return false
        }
        saved()
        return true
    }

    private func saved() {
        isEdited = false
        hasConflict = false
        app.refreshScripts()
        if app.settings.isShownOnPanel(name) { app.refreshCard(name) }
    }

    private func resolveConflict() async -> Bool {
        switch await ask("“\(name)”在别处改过了", "它和你打开时不一样了。用这里的内容盖掉，还是换成别处改的那一份？", ["取消", "用这里的内容盖掉", "换成别处改的"]) {
        case 1: return await overwrite()
        case 2:
            reload()
            return false
        default: return false
        }
    }

    /// 从别的 app 回来时看一眼文件变没变。没改过就直接换成新的，改过就提醒。
    func checkFile() {
        guard document.hasChangedOnDisk else {
            hasConflict = false
            return
        }
        if isEdited || !FileManager.default.fileExists(atPath: document.url.path) { hasConflict = true } else { reload() }
    }

    func reload() {
        do {
            document = try ScriptDocument(opening: document.url)
        } catch {
            Task { await show(error) }
            return
        }
        hasConflict = false
        replace(with: document.savedText)
    }

    /// 换成别的内容，不保存。
    func replace(with new: String) {
        guard let textView, let storage = textView.textStorage else {
            // 窗口还没画出来，画的时候就是新的。
            textChanged(to: new)
            return
        }
        // 走正常的编辑流程，这样换错了还能撤销。
        let whole = NSRange(location: 0, length: storage.length)
        guard textView.shouldChangeText(in: whole, replacementString: new) else { return }
        textView.replaceCharacters(in: whole, with: new)
        textView.didChangeText()
    }

    // MARK: 试运行

    /// 运行编辑器里现在的内容，没保存也行。原来的文件和定时都不受影响。
    func tryOut() {
        guard !isRunning else { return }
        problem = nil
        guard let words = ShellText.splitArguments(ShellText.undoSmartPunctuation(arguments)) else {
            problem = "参数里的引号没有配对。"
            return
        }
        let draft: Data
        do { draft = try document.encode(text) } catch {
            problem = error.localizedDescription
            return
        }
        // 正在写的声明还没保存，按编辑器里的来看缺什么。
        let needed = app.settings.missingSettings(of: ScriptLibrary.info(of: document.url, content: draft))
        guard needed.isEmpty else {
            missing = MissingSettings(script: name, settings: needed) { [weak self] in self?.tryOut() }
            return
        }
        isRunning = true
        report = nil
        Task {
            await app.settle()
            report = await app.core.runs.run(.init(script: name, arguments: words, origin: .trial, draft: draft))
            isRunning = false
        }
    }

    func stop() {
        let runs = app.active.filter { $0.script == name && $0.origin == .trial }.map(\.id)
        Task { for run in runs { await app.core.runs.stop(run) } }
    }

    // MARK: 提示

    private func show(_ error: Error) async { _ = await ask("没能处理“\(name)”", error.localizedDescription, ["好"]) }

    /// 在编辑窗口上弹出来问，返回点了第几个按钮。已经在问别的时返回 -1。
    func ask(_ title: String, _ detail: String, _ buttons: [String]) async -> Int {
        guard !isAsking, let window = textView?.window else { return -1 }
        isAsking = true
        defer { isAsking = false }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        for button in buttons {
            let added = alert.addButton(withTitle: button)
            if button == "取消" { added.keyEquivalent = "\u{1b}" }
        }
        window.makeKeyAndOrderFront(nil)
        return await alert.beginSheetModal(for: window).rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }
}
