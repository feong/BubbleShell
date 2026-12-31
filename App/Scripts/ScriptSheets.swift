import AgentCore
import SwiftUI

struct ScriptSheetView: View {
    let sheet: ScriptSheet

    var body: some View {
        switch sheet {
        case .new(let kind): NameSheet(kind: kind)
        case .rename(let script): NameSheet(script: script)
        case .schedule(let script, let schedule): ScheduleEditor(script: script, schedule: schedule)
        case .fill(let missing): MissingSettingsSheet(missing: missing)
        }
    }
}

/// 给新脚本起名，或者改名。
private struct NameSheet: View {
    var kind = NewScriptKind.plain
    var script: ScriptInfo?

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var type = "sh"
    @State private var problem: String?

    private static let types: [(suffix: String, title: String)] = [
        ("sh", "Shell"), ("py", "Python"), ("js", "JavaScript（要装 Node）"), ("rb", "Ruby"), ("applescript", "AppleScript")
    ]

    private var title: String {
        if script != nil { return "改名" }
        return kind == .card ? "新建画卡片的脚本" : "新建脚本"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            TextField("名字", text: $name, prompt: Text("例如 备份文稿"))
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
                .accessibilityIdentifier("script.name")
            if script == nil, kind == .plain {
                Picker("用什么写", selection: $type) {
                    ForEach(Self.types, id: \.suffix) { Text($0.title).tag($0.suffix) }
                }
            }
            if let problem { Text(problem).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(script == nil ? "新建" : "改名", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { name = script?.fileName ?? "" }
    }

    private func save() {
        if let script {
            Task {
                problem = await model.renameScript(script, to: name)
                if problem == nil { dismiss() }
            }
        } else {
            // 自己写了扩展名的，以写的为准。
            let hasSuffix = !(name as NSString).pathExtension.isEmpty
            problem = model.createScript(named: hasSuffix || kind == .card ? name : "\(name).\(type)", kind: kind)
            if problem == nil { dismiss() }
        }
    }
}
