import AgentCore
import SwiftUI

/// 一个脚本的全部：运行、编辑、怎么触发、它自己的设置和历史。
struct ScriptDetail: View {
    let script: ScriptInfo

    @EnvironmentObject private var model: AppModel
    @State private var isAskingArguments = false
    @State private var isConfirmingRestore = false
    @State private var showsMore = false

    private var name: String { script.fileName }
    private var settings: Binding<ScriptSettings> { $model.settings[script: name] }
    private var options: ScriptSettings { model.settings[script: name] }
    private var missing: Int { model.settings.missingSettings(of: script).count }

    var body: some View {
        Form {
            Section {
                header
                if missing > 0 {
                    Warning("还有 \(missing) 项设置没填。填好以前，定时和消息都不会运行它。")
                }
                ForEach(script.problems, id: \.self) { Warning($0) }
                if let report = model.results[name] { RunResultView(report: report) }
            } footer: {
                if !options.isEnabled { Text("现在关掉了，定时、iMessage 和快捷指令都不会运行它。自己点“运行”还可以。").note() }
            }
            ScriptTriggers(script: script, settings: settings)
            ScriptSettingsSection(script: script)
            more
            ScriptHistory(script: name)
        }
        .formStyle(.grouped)
        .confirmationDialog("把“\(name)”恢复成刚带来的样子？", isPresented: $isConfirmingRestore) {
            Button("恢复原样") { if let item = LibraryScript.named(name) { Task { await model.restore(item) } } }
        } message: {
            Text("你对内容的修改会丢掉，包括命令的名字。填过的设置、定时和谁能用不变。")
        }
    }

    // MARK: 名字、开关和运行

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.title2.bold()).textSelection(.enabled)
                    if !script.summary.isEmpty { Text(script.summary).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Text("开启")
                    Switch(title: "开启", isOn: settings.isEnabled).accessibilityIdentifier("script.enabled")
                }
            }
            HStack(spacing: 8) {
                run
                Button("编辑") { model.editScript(name) }.accessibilityIdentifier("script.edit")
                menu
                Spacer(minLength: 8)
                latest
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var run: some View {
        if model.isRunning(name) {
            if model.questions.contains(where: { $0.script == name }) {
                Button("回答…") { QuestionWindow.shared.show() }
            }
            Button("停止") { model.stop(name) }
        } else {
            Button("运行") {
                // 声明了参数的先填一下，没有的直接运行。
                if script.parameters.isEmpty { model.run(name, arguments: []) } else { isAskingArguments = true }
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("script.run")
            .popover(isPresented: $isAskingArguments, arrowEdge: .bottom) {
                RunArguments(script: script) { arguments in
                    isAskingArguments = false
                    model.run(name, arguments: arguments)
                }
            }
        }
    }

    private var menu: some View {
        Menu {
            // 用了设置项又没声明参数的，就是不要参数。
            if script.parameters.isEmpty, script.settings.isEmpty {
                Button("带参数运行…") { isAskingArguments = true }.disabled(model.isRunning(name))
                Divider()
            }
            Button("改名…") { model.scriptSheet = .rename(script) }
            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([script.url]) }
            if LibraryScript.named(name) != nil { Button("恢复原样…") { isConfirmingRestore = true } }
            Divider()
            Button("移到废纸篓", role: .destructive) { model.scriptToDelete = script }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityIdentifier("script.menu")
    }

    /// 上次运行得怎么样。
    @ViewBuilder private var latest: some View {
        HStack(spacing: 6) {
            if let active = model.active.last(where: { $0.script == name }) {
                ProgressView().controlSize(.small)
                Text(active.isWaiting ? "在等回答" : "正在运行")
            } else if let run = model.latestRuns[name] {
                OutcomeIcon(outcome: run.outcome)
                Text("上次 \(time(run.date))，\(run.outcome.title)")
            } else {
                Text("还没有运行过")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private func time(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.formatted(.dateTime.hour().minute()) : ScheduleParser.format(date)
    }

    // MARK: 更多选项

    private var more: some View {
        Section {
            Disclosure(isOpen: $showsMore) {} label: {
                HStack {
                    Text("更多选项")
                    Spacer(minLength: 12)
                    Text(changed ?? "运行前先问我、免打扰、最长运行、快捷指令")
                        .font(.callout).foregroundStyle(changed == nil ? .tertiary : .secondary).lineLimit(1)
                }
            }
            .accessibilityIdentifier("script.more")
            if showsMore { choices }
        } footer: {
            if showsMore {
                Text("在“快捷指令”里加一个“运行 Shell 脚本”，把上面那行贴进去，就能拿到脚本的输出。有新文件、连上 Wi-Fi 这类条件，用快捷指令的“自动化”来触发。").note()
            }
        }
    }

    /// 改过的几项，收起来时也看得到。
    private var changed: String? {
        var parts: [String] = []
        if options.asksFirst { parts.append("运行前先问我") }
        if model.quiet.scripts[name] != nil { parts.append("正在免打扰") }
        if let seconds = options.timeoutSeconds { parts.append(seconds == 0 ? "运行多久都行" : "最长运行 \(ScheduleParser.describe(seconds: seconds))") }
        return parts.isEmpty ? nil : parts.joined(separator: "、")
    }

    @ViewBuilder private var choices: some View {
        Toggle(isOn: settings.asksFirst) {
            Text("自动运行前先问我")
            Text("在这台 Mac 上弹窗，也发消息问你的 iPhone。没人回答就不运行。")
        }
        QuietControl(script: name)
        Picker("最长运行", selection: settings.timeoutSeconds) {
            Text("和其他脚本一样（\(ScheduleParser.describe(seconds: model.settings.general.timeoutSeconds))）").tag(Int?.none)
            ForEach(timeouts, id: \.self) { seconds in
                Text(seconds == 0 ? "不限" : ScheduleParser.describe(seconds: seconds)).tag(Int?.some(seconds))
            }
        }
        LabeledContent("从快捷指令或终端运行") {
            HStack {
                let command = model.shellCommand(for: name)
                Text(command).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(command)
                CopyButton(text: command)
            }
        }
    }

    private var timeouts: [Int] {
        let common = [30, 60, 300, 1800, 3600, 21600, 0]
        guard let current = options.timeoutSeconds, !common.contains(current) else { return common }
        return [current] + common
    }
}

/// 橙色的一句提醒，后面可以带按钮。
struct Warning<Action: View>: View {
    let text: String
    let action: Action

    init(_ text: String, @ViewBuilder action: () -> Action) {
        self.text = text
        self.action = action()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            Spacer(minLength: 8)
            action
        }
        .font(.callout)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 6))
    }
}

extension Warning where Action == EmptyView {
    init(_ text: String) { self.init(text) { EmptyView() } }
}

/// 点运行以后先填参数，默认值已经填好。
private struct RunArguments: View {
    let script: ScriptInfo
    let run: ([String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var values: [String]
    @State private var free = ""
    @State private var problem: String?

    init(script: ScriptInfo, run: @escaping ([String]) -> Void) {
        self.script = script
        self.run = run
        _values = State(initialValue: script.parameters.map { $0.defaultValue ?? "" })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("运行“\(script.fileName)”").font(.headline)
            Form {
                if script.parameters.isEmpty {
                    TextField("参数", text: $free, prompt: Text("多个用空格隔开")).accessibilityIdentifier("arguments.free")
                }
                ForEach(Array(script.parameters.enumerated()), id: \.element.id) { index, parameter in
                    ParameterField(parameter: parameter, value: value(index), isJustForThisRun: !script.settings.isEmpty)
                }
            }
            if let problem { Text(problem).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("运行", action: start).keyboardShortcut(.defaultAction).accessibilityIdentifier("arguments.run")
            }
        }
        .padding(16)
        .frame(width: 400)
    }

    private func value(_ index: Int) -> Binding<String> {
        Binding(
            get: { values.indices.contains(index) ? values[index] : "" },
            set: { if values.indices.contains(index) { values[index] = $0 } }
        )
    }

    private func start() {
        guard script.parameters.isEmpty else { return run(values) }
        guard let arguments = ShellText.splitArguments(ShellText.undoSmartPunctuation(free)) else {
            problem = "参数里的引号没有配对。"
            return
        }
        run(arguments)
    }
}

/// 按参数的类型给出合适的控件。
struct ParameterField: View {
    let parameter: ScriptParameter
    @Binding var value: String
    /// 脚本另有设置项时，标明这里填的只管这一次。
    var isJustForThisRun = false

    var body: some View {
        switch parameter.kind {
        case .text, .number:
            TextField(text: $value, prompt: Text(prompt)) { label }
        case .choice(let options):
            Picker(selection: $value) {
                if parameter.defaultValue == nil { Text(prompt).tag("") }
                ForEach(options, id: \.self) { Text($0).tag($0) }
            } label: { label }
        case .yesNo:
            Picker(selection: $value) {
                if parameter.defaultValue == nil { Text(prompt).tag("") }
                Text("是").tag(ScriptParameter.yes)
                Text("否").tag(ScriptParameter.no)
            } label: { label }
        }
    }

    private var label: some View {
        HStack(spacing: 6) {
            Text(parameter.question)
            if isJustForThisRun { SmallTag(text: "只管这一次") }
        }
    }

    private var prompt: String { parameter.isOptional ? "可以不填" : "没填会在运行时问" }
}
