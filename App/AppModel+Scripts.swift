import AgentCore
import AppKit
import SwiftUI

/// 主窗口上弹出的、和脚本有关的几种表单。
enum ScriptSheet: Identifiable {
    case new(NewScriptKind)
    case rename(ScriptInfo)
    case schedule(script: String, ScriptSchedule?)
    case fill(MissingSettings)

    var id: String {
        switch self {
        case .new(let kind): return "new-\(kind.rawValue)"
        case .rename(let script): return "rename-\(script.fileName)"
        case .schedule(let script, let schedule): return "schedule-\(script)-\(schedule?.id.uuidString ?? "")"
        case .fill(let missing): return "fill-\(missing.id)"
        }
    }
}

enum NewScriptKind: String { case plain, card }

/// 新建、改名、删除、编辑脚本，都只能在这台 Mac 上做。
extension AppModel {
    func showScript(_ name: String) {
        refreshScripts()
        selectedScript = name
        page = .scripts
    }

    func askForNewScript(_ kind: NewScriptKind) { scriptSheet = .new(kind) }

    /// 成功返回 nil，否则返回原因。
    func createScript(named name: String, kind: NewScriptKind) -> String? {
        do {
            let url = try core.library.create(named: name, content: kind == .card ? LibraryScript.cardTemplate : nil)
            refreshScripts()
            showScript(url.lastPathComponent)
            editScript(url.lastPathComponent)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func renameScript(_ script: ScriptInfo, to name: String) async -> String? {
        guard await EditorWindows.shared.close(script.fileName) else { return "还在编辑，没有改名。" }
        do {
            let old = script.fileName
            let renamed = try core.library.rename(script, to: name)
            guard renamed != old else { return nil }
            if !settings[script: old].secrets.isEmpty {
                do { try await core.vault.perform { try $0.rename(old, to: renamed) } } catch {
                    alertMessage = "名字改好了，但密钥没能跟过来：\(error.localizedDescription)"
                    settings[script: old].secrets = []
                }
            }
            settings.rename(old, to: renamed)
            // 文件和密钥已经换了名字，设置要马上写盘，不能等：这时候 app 没了，填过的就对不上了。
            save()
            Task {
                await core.scheduler.rename(script.fileName, to: renamed)
                await history.rename(script.fileName, to: renamed)
                await core.quiet.rename(script.fileName, to: renamed)
            }
            showScript(renamed)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func importScripts(_ result: Result<[URL], Error>) {
        do {
            for url in try result.get() {
                try core.library.add(copying: url)
                selectedScript = url.lastPathComponent
            }
        } catch {
            alertMessage = error.localizedDescription
        }
        refreshScripts()
    }

    func trashScript(_ script: ScriptInfo) async {
        guard await EditorWindows.shared.close(script.fileName) else { return }
        do {
            try FileManager.default.trashItem(at: script.url, resultingItemURL: nil)
        } catch {
            alertMessage = "没能移到废纸篓：\(error.localizedDescription)"
            return
        }
        let name = script.fileName
        if !settings[script: name].secrets.isEmpty {
            do { try await core.vault.perform { try $0.forget(name) } } catch {
                alertMessage = "“\(name)”删掉了，但它的密钥还留在钥匙串里：\(error.localizedDescription)"
            }
        }
        settings.forget(name)
        save()
        Task {
            await core.scheduler.cancelBooking(of: name)
            await core.quiet.forget(name)
        }
        dropResult(of: script.fileName)
        refreshScripts()
        if selectedScript == script.fileName { selectedScript = scripts.first?.fileName }
    }

    /// text 不为空时，编辑器里换成它，但不保存。
    func editScript(_ name: String, replacingWith text: String? = nil) {
        guard let script = scripts.first(where: { $0.fileName == name }) else { return }
        EditorWindows.shared.open(script, replacingWith: text)
    }

    func openScriptsFolder() { NSWorkspace.shared.open(paths.scriptsDirectory) }

    // MARK: 自带的脚本

    /// 放一份进来。已经有同名的就不动它。画卡片的顺手运行一次，卡片就上了面板。
    @discardableResult
    func add(_ item: LibraryScript) -> Bool {
        refreshScripts()
        let isNew = !scripts.contains { $0.fileName == item.fileName }
        do {
            if isNew {
                try core.library.create(named: item.fileName, content: item.content())
                settings[script: item.fileName] = item.settings(owner: settings.owner)
                if item == .chat { settings[script: item.fileName].isEnabled = settings.llm.isEnabled }
            }
        } catch {
            alertMessage = error.localizedDescription
            return false
        }
        refreshScripts()
        if isNew, item.group == .panel { run(item.fileName, arguments: []) }
        return true
    }

    /// 从空着的面板上点的：没有就放进来，隐藏了就放回来，不然运行一次，卡片就出来了。
    func showCard(of item: LibraryScript) {
        let isNew = !scripts.contains { $0.fileName == item.fileName }
        guard add(item), !isNew else { return }
        settings[script: item.fileName].isEnabled = true
        settings.setHidden(item.fileName, false)
        if !settings.isShownOnPanel(item.fileName) { run(item.fileName, arguments: []) }
    }

    /// 第一次打开收 iMessage 时，把自带的命令放进来。已经有的不动。
    func addMessageCommands() {
        for item in LibraryScript.all(in: .messages) {
            guard add(item) else { return }
        }
    }

    /// 自带脚本里还没放进来的。
    func missing(in group: LibraryScript.Group) -> [LibraryScript] {
        LibraryScript.all(in: group).filter { item in !scripts.contains { $0.fileName == item.fileName } }
    }

    /// 自带的脚本改乱了，换回原样。设置不变。
    func restore(_ item: LibraryScript) async {
        guard await EditorWindows.shared.close(item.fileName) else { return }
        do {
            let url = paths.scriptsDirectory.appendingPathComponent(item.fileName)
            try Data(try item.content().utf8).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        } catch {
            alertMessage = "没能恢复：\(error.localizedDescription)"
        }
        refreshScripts()
    }

    // MARK: 面板

    /// 面板上显示的，和隐藏起来的。
    var shownCards: [PanelCard] { panelCards.filter { !$0.item.isHidden } }
    var hiddenCards: [PanelCard] { panelCards.filter(\.item.isHidden) }

    /// 0.5.0 里自己选过刷新间隔的。说一次就不再说。
    var cardsWithOldIntervals: [String] { settings.panel.filter { $0.hadInterval && !$0.isHidden }.map(\.script) }

    func forgetOldIntervals() { for index in settings.panel.indices { settings.panel[index].hadInterval = false } }

    /// 把一张卡片拖到另一张的位置上。
    func moveCard(_ script: String, to target: String) -> Bool {
        guard script != target, let from = settings.panel.firstIndex(where: { $0.script == script }),
              let to = settings.panel.firstIndex(where: { $0.script == target })
        else { return false }
        let item = settings.panel.remove(at: from)
        settings.panel.insert(item, at: to)
        return true
    }

    // MARK: 从别处运行

    /// 贴进"快捷指令"的"运行 Shell 脚本"里就能用。
    func shellCommand(for script: String) -> String {
        let program = Bundle.main.executablePath ?? "/Applications/BubbleShell.app/Contents/MacOS/BubbleShell"
        return "\(ShellText.shellQuote(program)) run \(ShellText.shellQuote(script)) \"$@\""
    }
}
