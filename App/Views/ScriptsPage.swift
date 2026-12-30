import AgentCore
import SwiftUI
import UniformTypeIdentifiers

struct ScriptsPage: View {
    @EnvironmentObject private var model: AppModel
    @State private var isImporting = false
    @State private var isNaming = false
    @State private var newName = ""
    @State private var toDelete: ScriptInfo?

    var body: some View {
        Form {
            if model.scripts.isEmpty {
                Section { Text("还没有脚本。新建一个，或者把现成的添加进来。").foregroundStyle(.secondary) }
            }
            ForEach(model.scripts) { script in
                Section { ScriptRow(script: script) { toDelete = script } }
            }
            Section {
            } footer: {
                Text("手机上发 /run 加脚本名就能运行。支持 .sh .zsh .py .rb .js .applescript .scpt，以及任何有执行权限的文件。脚本开头第一行注释会显示为说明。")
            }
        }
        .formStyle(.grouped)
        .toolbar {
            Button("新建", systemImage: "plus") {
                newName = ""
                isNaming = true
            }
            Button("添加文件", systemImage: "square.and.arrow.down") { isImporting = true }
            Button("在访达中显示", systemImage: "folder") { model.openScriptsFolder() }
            Button("刷新", systemImage: "arrow.clockwise") { model.refreshScripts() }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.item], allowsMultipleSelection: true) {
            model.importScripts($0)
        }
        .alert("新建脚本", isPresented: $isNaming) {
            TextField("名字，例如 备份 或 日报.py", text: $newName)
            Button("新建并编辑") { model.createScript(named: newName) }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog(
            "把“\(toDelete?.fileName ?? "")”移到废纸篓？",
            isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }),
            presenting: toDelete
        ) { script in
            Button("移到废纸篓", role: .destructive) { model.trashScript(script) }
        }
        .onAppear { model.refreshScripts() }
    }
}

private struct ScriptRow: View {
    let script: ScriptInfo
    let onDelete: () -> Void

    @EnvironmentObject private var model: AppModel
    @State private var arguments = ""

    private var run: AppModel.ScriptRun? { model.scriptRuns[script.id] }

    /// 从这一页启动的脚本，在运行列表里用文件名找。
    private var job: JobInfo? {
        model.jobs.first { $0.title == script.fileName || $0.title.hasPrefix(script.fileName + " ") }
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(script.fileName)
                if !script.summary.isEmpty { Text(script.summary).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer()
            Button("编辑") { model.editScript(script) }
            Button("删除", role: .destructive, action: onDelete)
        }
        HStack {
            TextField("参数", text: $arguments, prompt: Text("可以不填，多个用空格隔开"))
                .onSubmit(start)
            if run?.isRunning == true {
                ProgressView().controlSize(.small)
                if let job { Button("停止") { model.stopJob(job.id) } }
            } else {
                Button("运行", action: start)
            }
        }
        if let run, !run.output.isEmpty {
            ScrollView {
                Text(run.output)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220)
        }
    }

    private func start() {
        guard run?.isRunning != true else { return }
        model.runScript(script, arguments: arguments)
    }
}
