import AgentCore
import SwiftUI

/// 一个脚本的全部：运行、编辑、什么时候运行、怎么从别处运行，以及它自己的历史。
struct ScriptDetail: View {
    let script: ScriptInfo

    @EnvironmentObject private var model: AppModel
    @State private var values: [String] = []
    @State private var freeArguments = ""
    @State private var argumentProblem: String?
    @State private var isConfirmingRestore = false

    private var name: String { script.fileName }
    private var settings: Binding<ScriptSettings> { $model.settings[script: name] }
    private var options: ScriptSettings { model.settings[script: name] }
    private var missing: Int { model.settings.missingSettings(of: script).count }

    var body: some View {
        Form {
            Section {
                header
                if missing > 0 {
                    Label("还有 \(missing) 项设置没填。填好以前，定时和消息都不会运行它。", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 6))
                }
                parameters
                if let argumentProblem { Text(argumentProblem).foregroundStyle(.red).font(.callout) }
                ForEach(script.problems, id: \.self) { problem in
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
                }
                if let report = model.results[name] { RunResultView(report: report) }
            }
            ScriptSettingsSection(script: script)
            schedule
            MessageTriggerSection(script: script, settings: settings)
            panel
            more
            ScriptHistory(script: name)
        }
        .formStyle(.grouped)
        .onAppear { values = script.parameters.map { $0.defaultValue ?? "" } }
        .onChange(of: script.parameters) { _, parameters in values = parameters.map { $0.defaultValue ?? "" } }
        .confirmationDialog("把“\(name)”恢复成刚带来的样子？", isPresented: $isConfirmingRestore) {
            Button("恢复原样") { if let item = LibraryScript.named(name) { Task { await model.restore(item) } } }
        } message: {
            Text("你对内容的修改会丢掉，包括命令的名字。填过的设置、定时和谁能用不变。")
        }
    }

    // MARK: 运行

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.title2.bold()).textSelection(.enabled)
                if !script.summary.isEmpty { Text(script.summary).foregroundStyle(.secondary) }
            }
            Spacer()
            Menu {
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
            Button("编辑") { model.editScript(name) }.accessibilityIdentifier("script.edit")
            if model.isRunning(name) {
                if model.questions.contains(where: { $0.script == name }) {
                    Button("回答…") { QuestionWindow.shared.show() }
                }
                Button("停止") { model.stop(name) }
            } else {
                Button("运行", action: start)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("script.run")
            }
        }
    }

    @ViewBuilder private var parameters: some View {
        if script.parameters.isEmpty {
            // 用了设置项又没声明参数的，就是不要参数。
            if script.settings.isEmpty {
                TextField("参数", text: $freeArguments, prompt: Text("可以不填，多个用空格隔开")).onSubmit(start)
            }
        } else {
            ForEach(Array(script.parameters.enumerated()), id: \.element.id) { index, parameter in
                ParameterField(parameter: parameter, value: value(index), isJustForThisRun: !script.settings.isEmpty).onSubmit(start)
            }
        }
    }

    private func value(_ index: Int) -> Binding<String> {
        Binding(
            get: { values.indices.contains(index) ? values[index] : "" },
            set: { if values.indices.contains(index) { values[index] = $0 } }
        )
    }

    private func start() {
        guard !model.isRunning(name) else { return }
        argumentProblem = nil
        if script.parameters.isEmpty {
            guard let arguments = ShellText.splitArguments(ShellText.undoSmartPunctuation(freeArguments)) else {
                argumentProblem = "参数里的引号没有配对。"
                return
            }
            model.run(name, arguments: arguments)
        } else {
            model.run(name, arguments: values)
        }
    }

    // MARK: 定时和面板

    private var schedule: some View {
        Section {
            ForEach(options.schedules) { ScheduleRow(script: name, schedule: $0) }
            Button("添加定时…") { model.scriptSheet = .schedule(script: name, nil) }
                .accessibilityIdentifier("script.schedule")
            if !options.schedules.isEmpty {
                Picker("结果发到我的 iPhone", selection: settings.report) {
                    ForEach(ScriptSettings.Report.allCases) { Text($0.title).tag($0) }
                }
            }
        } header: {
            Text("定时运行")
        } footer: {
            if !options.schedules.isEmpty {
                if options.schedules.contains(where: { $0.follows != nil && model.settings.followed($0, in: script) != nil }) {
                    Text("改了跟着的时长，从改的时候起按新的间隔排下一次。").note()
                }
                if !model.settings.general.runsSchedules {
                    Text("所有脚本的定时现在都关着，在设置的“通用”里打开。").foregroundStyle(.orange).note()
                } else if options.report != .never, model.settings.owner == nil {
                    Text("还没有添加你自己的 iMessage 地址，结果只记在历史里。").note()
                }
            }
        }
    }

    private var panel: some View {
        Section {
            Toggle("在面板上显示卡片", isOn: Binding(
                get: { model.settings.isOnPanel(name) }, set: { model.settings.setOnPanel(name, $0) }
            ))
            if model.settings.isOnPanel(name) { RefreshPicker(script: name) }
        } footer: {
            if model.settings.isOnPanel(name) {
                Text("面板看得见时才刷新，不算正式运行，历史里只留出错和恢复。").note()
            }
        }
    }

    // MARK: 其他

    private var more: some View {
        Section {
            Toggle(isOn: settings.isEnabled) {
                Text("启用")
                Text("关掉后，定时、消息、面板和快捷指令都不会运行它。自己点“运行”还可以。")
            }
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
        } header: {
            Text("更多")
        } footer: {
            Text("在“快捷指令”里加一个“运行 Shell 脚本”，把上面那行贴进去，就能拿到脚本的输出。有新文件、连上 Wi-Fi 这类条件，用快捷指令的“自动化”来触发。").note()
        }
    }

    private var timeouts: [Int] {
        let common = [30, 60, 300, 1800, 3600, 21600, 0]
        guard let current = options.timeoutSeconds, !common.contains(current) else { return common }
        return [current] + common
    }
}

/// 收不收 iMessage。认哪些命令写在脚本里，这里只列出来，重复的标明归了谁。
private struct MessageTriggerSection: View {
    let script: ScriptInfo
    @Binding var settings: ScriptSettings

    @EnvironmentObject private var model: AppModel
    @Environment(\.openSettings) private var openSettings

    private var name: String { script.fileName }
    private var isDeclared: Bool { !script.commands.isEmpty || script.takesAnything }
    /// 能执行任意命令的，放出去之前要说清楚。
    private var isDangerous: Bool { LibraryScript.named(name)?.isDangerous ?? false }
    /// 白名单里只有你自己时，不用再选谁能用，打开就是给你用。
    private var onlyOwner: Contact? { model.settings.contacts.count == 1 ? model.settings.owner : nil }

    private var isOn: Bool {
        guard let message = settings.message else { return false }
        return onlyOwner.map { message.allowed.contains($0.id) } ?? true
    }

    var body: some View {
        Section {
            Toggle("收到 iMessage 时运行", isOn: Binding(get: { isOn }, set: turn))
                .disabled(!isDeclared && !isOn)
                .accessibilityIdentifier("script.message")
            if let words = settings.message?.oldKeywords, !words.isEmpty { oldKeywords(words) }
            ForEach(script.commands, id: \.self) { command in
                CommandRow(command: command, usage: script.usage, occupant: model.commandTable.occupant(of: command, besides: name))
                    .foregroundStyle(isOn ? .primary : .secondary)
            }
            if script.takesAnything {
                CommandRow(command: nil, usage: "", occupant: model.commandTable.fallbackOccupant(besides: name))
                    .foregroundStyle(isOn ? .primary : .secondary)
            }
            if isOn, onlyOwner == nil { people }
            if isOn, isDangerous {
                Label("能用它的人，等于能完全控制这台 Mac。", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if isOn, !model.settings.messaging.isReceiving {
                    HStack(spacing: 4) {
                        Text("现在没有打开收 iMessage。").foregroundStyle(.orange)
                        Button("去打开", action: openMessaging).buttonStyle(.link)
                    }
                }
                if !isDeclared {
                    Text("脚本里还没有声明命令。点“编辑”，在开头加一行“# @command 名字”，发这个名字就能运行它。")
                } else if isOn, script.commands.isEmpty {
                    Text("没对上任何命令的消息都交给它，脚本的输出发回给对方。")
                } else if isOn {
                    Text("命令后面空一格写参数，脚本的输出发回给对方。命令写在脚本开头，要改就点“编辑”。")
                }
            }
            .note()
        }
    }

    /// 0.4.0 里靠关键词运行的，说一次为什么现在不运行了。
    private func oldKeywords(_ words: [String]) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Label(
                "以前消息里有\(words.map { "“\($0)”" }.joined())就会运行它，现在只认命令，不再认关键词。",
                systemImage: "exclamationmark.triangle"
            )
            .foregroundStyle(.orange)
            Spacer()
            Button("知道了") { settings.message?.oldKeywords = [] }
        }
        .font(.callout)
    }

    @ViewBuilder private var people: some View {
        if model.settings.contacts.isEmpty {
            LabeledContent("谁能用") { Button("添加联系人…", action: openMessaging) }
        } else {
            LabeledContent("谁能用") {
                VStack(alignment: .trailing, spacing: 6) {
                    ForEach(model.settings.contacts) { contact in
                        Toggle(contact.name, isOn: isAllowed(contact)).toggleStyle(.checkbox)
                    }
                }
            }
        }
    }

    private func openMessaging() {
        model.settingsTab = .messaging
        openSettings()
    }

    private func turn(_ isOn: Bool) {
        guard isOn else {
            settings.message = nil
            return
        }
        // 人多的时候，能执行任意命令的要你自己勾给谁用。
        let owner = isDangerous ? onlyOwner : model.settings.owner
        settings.message = MessageTrigger(allowed: Set([owner?.id].compactMap { $0 }))
    }

    private func isAllowed(_ contact: Contact) -> Binding<Bool> {
        Binding(
            get: { settings.message?.allowed.contains(contact.id) ?? false },
            set: { isOn in
                if isOn { settings.message?.allowed.insert(contact.id) } else { settings.message?.allowed.remove(contact.id) }
            }
        )
    }
}

/// 一条命令和它的参数。command 为 nil 时，是没对上命令的其他所有消息。
private struct CommandRow: View {
    let command: String?
    let usage: String
    /// 先用了它的那个脚本。
    let occupant: String?

    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let command {
                Text(command).font(.body.monospaced()).strikethrough(occupant != nil)
                if !usage.isEmpty { Text(usage).foregroundStyle(.secondary).lineLimit(1) }
            } else {
                Text("其他所有消息").strikethrough(occupant != nil)
            }
            Spacer(minLength: 8)
            if let occupant {
                Label("“\(occupant)”先用了，这里不响应", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.callout).lineLimit(1).truncationMode(.middle)
                Button("去看看") { model.showScript(occupant) }.buttonStyle(.link).font(.callout)
            }
        }
        .textSelection(.enabled)
        .accessibilityElement(children: .contain)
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
