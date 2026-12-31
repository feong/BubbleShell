import AgentCore
import SwiftUI

/// 共用变量：填一次，几个脚本都能用。
struct VariablesTab: View {
    @EnvironmentObject private var model: AppModel
    @State private var editing: SharedVariable?
    @State private var toDelete: SharedVariable?

    var body: some View {
        Form {
            Section {
                if model.settings.variables.isEmpty {
                    Text("几个脚本都要用的，像密钥、备份放哪里、在哪个城市，在这里填一次就行。").foregroundStyle(.secondary)
                }
                ForEach(model.settings.variables) { variable in
                    VariableRow(variable: variable, edit: { editing = variable }, delete: { toDelete = variable })
                }
                Button("添加共用变量…") { editing = SharedVariable() }.accessibilityIdentifier("variable.add")
            } footer: {
                Text("只交给声明了同名设置项的脚本，别的脚本拿不到。脚本里单独填了的，用单独填的。").note()
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { VariableSheet(variable: $0) }
        .confirmationDialog(
            "删除共用变量“\(toDelete?.name ?? "")”？",
            isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }), presenting: toDelete
        ) { variable in
            Button("删除", role: .destructive) { Task { await model.remove(variable) } }
        } message: { variable in
            let users = model.settings.users(of: variable, in: model.scripts).map(\.fileName)
            Text(users.isEmpty ? "没有脚本在用它。" : "\(users.joined(separator: "、")) 在用，删掉以后要在那里单独填，或者改用默认值。")
        }
    }
}

private struct VariableRow: View {
    let variable: SharedVariable
    let edit: () -> Void
    let delete: () -> Void

    @EnvironmentObject private var model: AppModel

    private var users: [ScriptInfo] { model.settings.users(of: variable, in: model.scripts) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if variable.kind == .secret {
                    SecretField(setting: variable.setting, hasValue: true, canRemove: false) {
                        await model.setSecret($0, variable.name, of: nil)
                    } label: { label }
                } else {
                    SettingField(setting: variable.setting, value: value) { label }
                }
                Menu {
                    Button("改名字和说明…", action: edit)
                    Divider()
                    Button("删除…", role: .destructive, action: delete)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            HStack(spacing: 4) {
                Image(systemName: "link")
                Text(users.isEmpty ? "还没有脚本在用" : "\(users.map(\.fileName).joined(separator: "、")) 在用")
            }
            .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var label: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(variable.name).font(.body.monospaced()).textSelection(.enabled)
            if !variable.note.isEmpty { Text(variable.note).foregroundStyle(.secondary) }
        }
    }

    private var value: Binding<String> {
        Binding(get: { variable.value }, set: { new in
            guard let index = model.settings.variables.firstIndex(where: { $0.id == variable.id }) else { return }
            model.settings.variables[index].value = new
        })
    }
}

/// 新加一个共用变量，或者改名字和说明。
private struct VariableSheet: View {
    @State var variable: SharedVariable

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var secret = ""
    @State private var problem: String?
    @State private var isSaving = false

    private var isNew: Bool { !model.settings.variables.contains { $0.id == variable.id } }
    private var isComplete: Bool {
        !variable.name.isEmpty && (!isNew || !(variable.kind == .secret ? secret : variable.value).isEmpty)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("名字", text: $variable.name, prompt: Text("例如 BACKUP_DIR"))
                        .font(.body.monospaced())
                        .accessibilityIdentifier("variable.name")
                    TextField("说明", text: $variable.note, prompt: Text("可以不填")).accessibilityIdentifier("variable.note")
                    if isNew {
                        Picker("类型", selection: Binding(get: { variable.kind }, set: { change(to: $0) })) {
                            ForEach(SharedVariable.Kind.allCases) { Text($0.title).tag($0) }
                        }
                        .accessibilityIdentifier("variable.kind")
                        if variable.kind == .secret {
                            SecureField("内容", text: $secret, prompt: Text("还没填")).accessibilityIdentifier("variable.secret")
                        } else {
                            SettingField(setting: variable.setting, value: $variable.value) { Text("内容") }.id(variable.kind)
                        }
                    }
                } footer: {
                    Text("脚本里写一行 # @setting \(variable.name.isEmpty ? "名字" : variable.name) 就能用。").note()
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "添加" : "保存", action: save).keyboardShortcut(.defaultAction)
                    .disabled(!isComplete || isSaving)
                    .accessibilityIdentifier("variable.save")
            }
            .padding()
        }
        .frame(width: 460, height: isNew ? 330 : 240)
    }

    private func change(to kind: SharedVariable.Kind) {
        variable.kind = kind
        variable.value = ""
        secret = ""
    }

    private func save() {
        isSaving = true
        variable.name = variable.name.trimmingCharacters(in: .whitespaces)
        Task {
            problem = await model.save(variable, secret: isNew && variable.kind == .secret ? secret : nil)
            isSaving = false
            if problem == nil { dismiss() }
        }
    }
}
