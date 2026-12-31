import AgentCore
import SwiftUI

/// 脚本页上的“设置”：脚本用 @setting 声明的每一项。
struct ScriptSettingsSection: View {
    let script: ScriptInfo

    @EnvironmentObject private var model: AppModel

    private var name: String { script.fileName }
    private var leftovers: [String] { model.settings.leftoverSettings(of: script) }

    var body: some View {
        if !script.settings.isEmpty || !leftovers.isEmpty {
            Section {
                ForEach(script.settings) { SettingRow(script: name, setting: $0) }
                if !leftovers.isEmpty {
                    LabeledContent {
                        Button("清除") { Task { await model.clearLeftovers(of: script) } }
                    } label: {
                        Text("脚本里已经没有的：\(leftovers.joined(separator: "、"))")
                        Text("以前填过，现在用不到。写回脚本里就还能用。")
                    }
                }
            } header: {
                HStack {
                    Text("设置")
                    Spacer()
                    if !model.changedFromStandard(script).isEmpty {
                        Button("恢复默认值") { model.restoreStandard(script) }.buttonStyle(.link).font(.callout)
                    }
                }
            } footer: {
                if !script.settings.isEmpty { Text(note).note() }
            }
        }
    }

    private var note: String {
        guard model.settings.missingSettings(of: script).isEmpty else { return "点“运行”会先让你把没填的填上。" }
        let hasSecret = script.settings.contains { $0.kind == .secret }
        return "改了就存下来，从下次运行开始用，手动、定时、收到消息和面板都一样。" + (hasSecret ? "密钥存在钥匙串里。" : "")
    }
}

private struct SettingRow: View {
    let script: String
    let setting: ScriptSetting

    @EnvironmentObject private var model: AppModel
    @State private var isAddingOwn = false

    private var current: ResolvedSetting { model.resolve(setting, of: script) }
    private var shared: SharedVariable? { model.settings.sharedVariable(setting.name) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if current.source == .shared { sharedRow } else { ownRow }
            if current.source == .own, let shared {
                HStack(spacing: 4) {
                    Group {
                        Image(systemName: "square.and.pencil")
                        Text(shared.kind == .secret ? "这里单独填了，没用共用的。" : "这里单独填了，没用共用的“\(shared.value)”。")
                    }
                    .foregroundStyle(.secondary)
                    Button("改用共用的") { Task { await model.clearValue(setting, of: script) } }.buttonStyle(.link)
                }
                .font(.callout)
            }
            if let problem = current.problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            }
        }
    }

    private var title: some View { Text(setting.question).help(setting.name) }

    @ViewBuilder private var ownRow: some View {
        if setting.kind == .secret {
            SecretField(setting: setting, hasValue: current.source == .own) { await model.setSecret($0, setting.name, of: script) } label: { title }
        } else {
            SettingField(setting: setting, value: Binding(
                get: { current.value ?? "" }, set: { model.setValue($0, setting, of: script) }
            )) { title }
        }
    }

    private var sharedRow: some View {
        Picker(selection: Binding(get: { true }, set: { if !$0 { fillOwn() } })) {
            Text("用共用的 \(setting.name)").tag(true)
            Text("单独填").tag(false)
        } label: {
            HStack(spacing: 6) {
                title
                SmallTag(text: "共用", image: "link", color: .blue)
            }
        }
        .accessibilityIdentifier("setting.\(setting.name)")
        .sheet(isPresented: $isAddingOwn) {
            SecretSheet(title: setting.question, canRemove: false) { await model.setSecret($0, setting.name, of: script) }
        }
    }

    /// 从共用的现在的值开始改。
    private func fillOwn() {
        if setting.kind == .secret { isAddingOwn = true } else { model.setValue(current.value ?? "", setting, of: script) }
    }
}

/// 运行前把没填的填上。
struct MissingSettingsSheet: View {
    let missing: MissingSettings

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]
    @State private var isSaving = false

    private var isComplete: Bool { missing.settings.allSatisfy { !(values[$0.name] ?? "").isEmpty } }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    ForEach(missing.settings) { setting in
                        if setting.kind == .secret {
                            SecureField(setting.question, text: value(setting), prompt: Text("还没填"))
                                .accessibilityIdentifier("setting.\(setting.name)")
                        } else {
                            SettingField(setting: setting, value: value(setting)) { Text(setting.question) }
                        }
                    }
                } header: {
                    Text("运行“\(missing.script)”前先填好")
                } footer: {
                    Text("填一次就存下来，以后在脚本的页面里改。").note()
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存并运行", action: save).keyboardShortcut(.defaultAction)
                    .disabled(!isComplete || isSaving)
                    .accessibilityIdentifier("settings.run")
            }
            .padding()
        }
        .frame(width: 480, height: min(460, 150 + CGFloat(missing.settings.count) * 44))
    }

    private func value(_ setting: ScriptSetting) -> Binding<String> {
        Binding(get: { values[setting.name] ?? "" }, set: { values[setting.name] = $0 })
    }

    private func save() {
        isSaving = true
        Task {
            defer { isSaving = false }
            for setting in missing.settings {
                let value = values[setting.name] ?? ""
                if setting.kind == .secret {
                    guard await model.setSecret(value, setting.name, of: missing.script) else { return }
                } else {
                    model.setValue(value, setting, of: missing.script)
                }
            }
            dismiss()
            missing.next()
        }
    }
}
