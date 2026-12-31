import AgentCore
import SwiftUI

/// 左边写，右边看结果。
struct EditorView: View {
    @ObservedObject var editor: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            bar
            Divider()
            if editor.hasConflict { conflict }
            HSplitView {
                CodeView(editor: editor).frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                result.frame(minWidth: 260, idealWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            status
        }
        .frame(minWidth: 680, minHeight: 380)
        .sheet(item: $editor.missing) { MissingSettingsSheet(missing: $0).environmentObject(AppModel.shared) }
    }

    private var bar: some View {
        HStack(spacing: 10) {
            if editor.isRunning {
                Button("停止", systemImage: "stop.fill") { editor.stop() }.keyboardShortcut(".")
            } else {
                Button("试运行", systemImage: "play.fill") { editor.tryOut() }
                    .keyboardShortcut("r")
                    .accessibilityIdentifier("editor.try")
                    .help("运行现在的内容，没保存也行。会记进历史，不影响定时")
            }
            TextField("参数", text: $editor.arguments, prompt: Text("参数，没填的会在运行时问"))
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 360)
                .onSubmit { editor.tryOut() }
            Spacer()
            Button("保存") { Task { await editor.save() } }
                .keyboardShortcut("s")
                .disabled(!editor.isEdited)
                .accessibilityIdentifier("editor.save")
        }
        .padding(10)
    }

    private var conflict: some View {
        HStack {
            Label("这个文件在别处改过，或者被移走了。", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Spacer()
            Button("换成别处改的") { editor.reload() }
            Button("保存这里的…") { Task { await editor.save() } }
        }
        .padding(10)
        .background(.background.secondary)
    }

    @ViewBuilder private var result: some View {
        if let problem = editor.problem {
            message(Label(problem, systemImage: "exclamationmark.triangle"))
        } else if let report = editor.report {
            ScrollView {
                TrialResult(report: report).padding(14)
            }
        } else if editor.isRunning {
            message(HStack { ProgressView().controlSize(.small); Text("正在运行") })
        } else {
            message(Text("点“试运行”，结果会显示在这里。输出是卡片的 JSON 时，直接画出来。"))
        }
    }

    private func message(_ content: some View) -> some View {
        content
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var status: some View {
        HStack(spacing: 12) {
            Text(editor.language.title)
            Text(editor.isEdited ? "有没保存的修改" : "已保存")
            Spacer()
            Text(editor.document.url.lastPathComponent)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

/// 试运行的结果：卡片、输出和错误信息分开放。
private struct TrialResult: View {
    let report: RunCenter.Report

    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                OutcomeIcon(outcome: report.outcome)
                Text("试运行：\(report.outcome.title)")
                if let code = report.exitCode, code != 0 { Text("退出码 \(code)").foregroundStyle(.secondary) }
            }
            switch report.card {
            case .success(let card)?:
                CardPreview(card: card, name: report.script)
                if !model.settings.panel.contains(where: { $0.script == report.script }) {
                    Text("存好以后点一次“运行”，它就会出现在面板上。").note()
                }
            case .failure(let problem)?: Label(problem.message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            case nil: EmptyView()
            }
            if !report.output.isEmpty { part("输出", report.output) }
            if !report.errorOutput.isEmpty { part("错误信息", report.errorOutput) }
            if report.output.isEmpty, report.errorOutput.isEmpty {
                Text(report.text.isEmpty ? "没有输出。" : report.text).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func part(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.callout).foregroundStyle(.secondary)
                Spacer()
                CopyButton(text: text)
            }
            OutputText(text: text, maximumHeight: 400)
        }
    }
}
