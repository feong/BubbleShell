import AgentCore
import Foundation

/// 要先填好才能运行的几项。
struct MissingSettings: Identifiable {
    let id = UUID()
    var script: String
    var settings: [ScriptSetting]
    /// 填好以后接着做的事。
    var next: @MainActor () -> Void
}

/// 脚本的设置项和共用变量。普通的存在设置里，密钥存在钥匙串里。
extension AppModel {
    func resolve(_ setting: ScriptSetting, of script: String) -> ResolvedSetting { settings.resolve(setting, of: script) }

    /// 存一项。和默认值一样的不用单独存，除非有同名的共用变量，不存就变成用共用的了。
    func setValue(_ value: String, _ setting: ScriptSetting, of script: String) {
        let isStandard = value == setting.fallback && settings.sharedVariable(setting.name) == nil
        let isEmpty = value.isEmpty && setting.fallback == nil
        settings[script: script].values[setting.name] = isStandard || isEmpty ? nil : value
    }

    /// 不单独填了，改用共用的或者默认的。
    func clearValue(_ setting: ScriptSetting, of script: String) async {
        if setting.kind == .secret { await setSecret(nil, setting.name, of: script) } else {
            settings[script: script].values[setting.name] = nil
        }
    }

    /// 存密钥。script 为 nil 时是共用的，value 为 nil 时删掉。
    @discardableResult
    func setSecret(_ value: String?, _ name: String, of script: String?) async -> Bool {
        do {
            try await core.vault.perform { try $0.set(value, name, of: script) }
        } catch {
            alertMessage = "密钥没有存好：\(error.localizedDescription)"
            return false
        }
        // 换成新的密钥时设置没有变化，要另外说一声。
        for item in settings.panel where script == nil || script == item.script { refreshCard(item.script) }
        guard let script else { return true }
        if value == nil { settings[script: script].secrets.remove(name) } else { settings[script: script].secrets.insert(name) }
        save()
        return true
    }

    /// 能恢复成默认值的：单独填过，有默认值，也没有同名的共用变量。
    func changedFromStandard(_ script: ScriptInfo) -> [ScriptSetting] {
        script.settings.filter { setting in
            setting.defaultValue != nil && settings[script: script.fileName].values[setting.name] != nil
                && settings.sharedVariable(setting.name) == nil
        }
    }

    func restoreStandard(_ script: ScriptInfo) {
        for setting in changedFromStandard(script) { settings[script: script.fileName].values[setting.name] = nil }
    }

    /// 清掉脚本里已经没有了的。
    func clearLeftovers(of script: ScriptInfo) async {
        for name in settings.leftoverSettings(of: script) {
            settings[script: script.fileName].values[name] = nil
            if settings[script: script.fileName].secrets.contains(name) { await setSecret(nil, name, of: script.fileName) }
        }
    }

    // MARK: 共用变量

    /// 新加一个，或者改名字和说明。成功返回 nil，否则返回原因。
    func save(_ variable: SharedVariable, secret: String?) async -> String? {
        if let problem = ScriptSetting.problem(withName: variable.name) { return problem + "。" }
        let old = settings.variables.first { $0.id == variable.id }
        guard !settings.variables.contains(where: { $0.name == variable.name && $0.id != variable.id }) else { return "已经有叫“\(variable.name)”的了。" }
        if variable.kind == .secret {
            if let old, old.name != variable.name {
                do { try await core.vault.perform { try $0.renameShared(old.name, to: variable.name) } } catch { return error.localizedDescription }
            }
            if let secret, !(await setSecret(secret, variable.name, of: nil)) { return "密钥没有存好。" }
        }
        if let index = settings.variables.firstIndex(where: { $0.id == variable.id }) {
            settings.variables[index] = variable
        } else {
            settings.variables.append(variable)
        }
        save()
        return nil
    }

    func remove(_ variable: SharedVariable) async {
        if variable.kind == .secret { guard await setSecret(nil, variable.name, of: nil) else { return } }
        settings.variables.removeAll { $0.id == variable.id }
        save()
    }

    /// 用到了密钥的话，趁刚打开 app 时读一次：更新后第一次读，系统会弹窗要密码，好过半夜定时运行时才弹。
    func readSecretsEarly() {
        let isUsed = settings.scripts.values.contains { !$0.secrets.isEmpty } || settings.variables.contains { $0.kind == .secret }
        guard isUsed else { return }
        Task { try? await core.vault.perform { $0.warmUp() } }
    }
}
