import AgentCore
import AppKit
import SwiftUI

/// 填一个设置项的控件，按类型给出合适的样子。只有合适的才写进 value，不合适的在下面说明原因。密钥另有自己的一行，见 SecretField。
struct SettingField<Label: View>: View {
    let setting: ScriptSetting
    /// 空的表示没填。
    @Binding var value: String
    @ViewBuilder let label: () -> Label

    @State private var text = ""
    @State private var unit = "m"
    @State private var problem: String?

    private static var units: [(suffix: String, title: String)] { [("s", "秒"), ("m", "分钟"), ("h", "小时"), ("d", "天")] }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            control.accessibilityIdentifier("setting.\(setting.name)")
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
        }
        .onAppear(perform: load)
        .onChange(of: value) { _, _ in load() }
    }

    @ViewBuilder private var control: some View {
        switch setting.kind {
        case .text, .secret:
            TextField(text: $value, prompt: prompt, label: label)
        case .number:
            LabeledContent {
                HStack(spacing: 6) {
                    TextField("", text: $text, prompt: prompt).labelsHidden().multilineTextAlignment(.trailing).frame(width: 90)
                        .onChange(of: text) { _, new in store(new) }
                    Stepper("", onIncrement: { step(1) }, onDecrement: { step(-1) }).labelsHidden()
                }
            } label: { label() }
        case .choice(let options):
            Picker(selection: $value) {
                if !options.contains(value) { Text(setting.isOptional ? "不选" : "还没选").tag(value) }
                ForEach(options, id: \.self) { Text($0).tag($0) }
                if setting.isOptional, setting.defaultValue == nil, options.contains(value) { Text("不选").tag("") }
            } label: { label() }
        case .yesNo:
            Toggle(isOn: Binding(get: { value == ScriptSetting.yes }, set: { value = $0 ? ScriptSetting.yes : ScriptSetting.no }), label: label)
        case .duration:
            LabeledContent {
                HStack(spacing: 6) {
                    TextField("", text: $text, prompt: prompt).labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.center)
                        .frame(width: text.isEmpty ? 64 : 52)
                        .onChange(of: text) { _, new in store(new + unit) }
                    Picker("", selection: $unit) {
                        // 平时用不到秒，存着的就是秒时才列出来。
                        ForEach(Self.units.filter { $0.suffix != "s" || unit == "s" }, id: \.suffix) { Text($0.title).tag($0.suffix) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .onChange(of: unit) { _, new in store(text + new) }
                }
            } label: { label() }
        case .folder:
            LabeledContent {
                HStack(spacing: 8) {
                    if value.isEmpty {
                        Text(setting.isOptional ? "没有选" : "还没选").foregroundStyle(setting.isOptional ? Color.secondary : Color.orange)
                    } else {
                        Image(systemName: "folder").foregroundStyle(.blue)
                        Text((value as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).help(value)
                    }
                    Button(value.isEmpty ? "选择…" : "更换…", action: choose)
                    if setting.isOptional, setting.defaultValue == nil, !value.isEmpty { Button("清除") { value = "" } }
                }
            } label: { label() }
        }
    }

    private var prompt: Text { Text(setting.fallback == nil ? "还没填" : "可以不填").foregroundStyle(setting.fallback == nil ? Color.orange : Color.secondary) }

    /// 存着的变了，换掉正在显示的。正在输入的就是它时不动，免得光标乱跳。
    private func load() {
        problem = nil
        switch setting.kind {
        case .number:
            if (try? setting.value(from: text)) != value { text = value }
        case .duration:
            guard value != text + unit else { return }
            text = String(value.dropLast())
            if let last = value.last { unit = String(last) }
        default: break
        }
    }

    private func store(_ new: String) {
        let isEmpty = text.trimmingCharacters(in: .whitespaces).isEmpty
        guard !isEmpty else {
            // 有默认值的，清空以后还没输入新的，先不动。
            if setting.defaultValue == nil { if !value.isEmpty { value = "" } } else { problem = "要填一个\(setting.kind == .number ? "数字" : "时长")，或者恢复默认值。" }
            return
        }
        do {
            let checked = try setting.value(from: new)
            problem = nil
            if checked != value { value = checked }
        } catch { problem = error.localizedDescription }
    }

    private func step(_ change: Double) {
        let next = (Double(text) ?? 0) + change
        text = next == next.rounded() ? String(format: "%.0f", next) : String(next)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "选择"
        panel.message = setting.question
        if !value.isEmpty { panel.directoryURL = URL(fileURLWithPath: (value as NSString).expandingTildeInPath) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        value = (url.path as NSString).abbreviatingWithTildeInPath
    }
}

/// 密钥的一行：只说填没填，点了在弹出的框里填新的。
struct SecretField<Label: View>: View {
    let setting: ScriptSetting
    let hasValue: Bool
    /// 能不能只删掉不换新的。
    var canRemove = true
    let save: (String?) async -> Bool
    @ViewBuilder let label: () -> Label

    @State private var isEditing = false

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                if hasValue {
                    Image(systemName: "lock").foregroundStyle(.secondary)
                    Text("••••••••").foregroundStyle(.secondary)
                } else {
                    Text(setting.isOptional ? "没有填" : "还没填").foregroundStyle(setting.isOptional ? Color.secondary : Color.orange)
                }
                Button(hasValue ? "更换…" : "填写…") { isEditing = true }
                    .accessibilityIdentifier("setting.\(setting.name)")
            }
        } label: { label() }
        .sheet(isPresented: $isEditing) { SecretSheet(title: setting.question, canRemove: hasValue && canRemove, save: save) }
    }
}

struct SecretSheet: View {
    let title: String
    let canRemove: Bool
    let save: (String?) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isSaving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            SecureField(title, text: $text).textFieldStyle(.roundedBorder).labelsHidden().onSubmit { finish(text) }
                .accessibilityIdentifier("secret.text")
            Text("存在这台 Mac 的钥匙串里，运行时才交给脚本。存好以后这里看不到原来的内容。").note()
            HStack {
                if canRemove { Button("删除", role: .destructive) { finish(nil) } }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { finish(text) }.keyboardShortcut(.defaultAction)
                    .disabled(text.isEmpty)
                    .accessibilityIdentifier("secret.save")
            }
            .disabled(isSaving)
        }
        .padding(20)
        .frame(width: 400)
    }

    private func finish(_ value: String?) {
        guard value != "", !isSaving else { return }
        isSaving = true
        Task {
            if await save(value) { dismiss() }
            isSaving = false
        }
    }
}

/// 只有开关本身，名字写在别处。放在一行里面的开关，系统不会自己给它“按一下”这个动作，旁白和自动化就按不动，这里补上。
struct Switch: View {
    let title: String
    @Binding var isOn: Bool

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Toggle(title, isOn: $isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .accessibilityAction { if isEnabled { isOn.toggle() } }
    }
}

/// 文字旁边的小标签。
struct SmallTag: View {
    let text: String
    var image: String?
    var color = Color.secondary

    var body: some View {
        HStack(spacing: 3) {
            if let image { Image(systemName: image) }
            Text(text)
        }
        .font(.caption)
        .foregroundStyle(color)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(color.opacity(0.13), in: Capsule())
        .fixedSize()
    }
}
