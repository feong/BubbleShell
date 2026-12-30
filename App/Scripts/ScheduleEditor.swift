import AgentCore
import SwiftUI

/// 一条定时：什么时候、下次，右边可以开关、修改。
struct ScheduleRow: View {
    let script: String
    let schedule: ScriptSchedule

    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(schedule.spec.summary)
                Text(note).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("现在运行") { model.runNow(schedule, of: script) }
                Button("修改…") { model.scriptSheet = .schedule(script: script, schedule) }
                Divider()
                Button("删除", role: .destructive) { model.settings[script: script].schedules.removeAll { $0.id == schedule.id } }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            Toggle("", isOn: Binding(get: { !schedule.isPaused }, set: setOn)).labelsHidden()
        }
    }

    private func setOn(_ isOn: Bool) {
        guard let index = model.settings[script: script].schedules.firstIndex(where: { $0.id == schedule.id }) else { return }
        model.settings[script: script].schedules[index].isPaused = !isOn
    }

    private var note: String {
        var parts: [String] = []
        if schedule.isPaused {
            parts.append("已暂停")
        } else if let next = model.nextRuns[schedule.id] {
            parts.append("下次 \(ScheduleParser.format(next))")
        } else if case .once = schedule.spec {
            parts.append("已经过了")
        } else {
            parts.append("没有在等")
        }
        if !schedule.arguments.isEmpty { parts.append("参数 " + schedule.arguments.map { $0.isEmpty ? "（没填）" : $0 }.joined(separator: " ")) }
        return parts.joined(separator: "，")
    }
}

/// 新建或修改一条定时。
struct ScheduleEditor: View {
    let script: String
    let schedule: ScriptSchedule?

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ScheduleDraft()
    @State private var values: [String] = []
    @State private var freeArguments = ""
    @State private var problem: String?

    private static let weekdays: [(number: Int, title: String)] = [
        (1, "一"), (2, "二"), (3, "三"), (4, "四"), (5, "五"), (6, "六"), (0, "日")
    ]

    private var parameters: [ScriptParameter] { model.scripts.first { $0.fileName == script }?.parameters ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("什么时候运行“\(script)”") {
                    Picker("重复", selection: $draft.kind) {
                        ForEach(ScheduleDraft.Kind.allCases) { Text($0.title).tag($0) }
                    }
                    scheduleFields
                    LabeledContent("下次运行", value: preview)
                }
                Section {
                    if parameters.isEmpty {
                        TextField("参数", text: $freeArguments, prompt: Text("可以不填，多个用空格隔开"))
                    } else {
                        ForEach(Array(parameters.enumerated()), id: \.element.id) { index, parameter in
                            ParameterField(parameter: parameter, value: Binding(
                                get: { values.indices.contains(index) ? values[index] : "" },
                                set: { if values.indices.contains(index) { values[index] = $0 } }
                            ))
                        }
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if let problem { Text(problem).foregroundStyle(.red).font(.callout) }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(schedule == nil ? "添加" : "保存", action: save).keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 500, height: 420)
        .onAppear(perform: load)
    }

    @ViewBuilder private var scheduleFields: some View {
        switch draft.kind {
        case .once:
            DatePicker("时间", selection: $draft.date)
        case .every:
            HStack {
                TextField("每隔", value: $draft.amount, format: .number.grouping(.never))
                Picker("单位", selection: $draft.unit) {
                    ForEach(ScheduleDraft.Unit.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
        case .daily:
            DatePicker("时间", selection: $draft.date, displayedComponents: .hourAndMinute)
        case .weekly:
            LabeledContent("哪几天") {
                HStack(spacing: 4) {
                    ForEach(Self.weekdays, id: \.number) { day in
                        Toggle(day.title, isOn: weekday(day.number)).toggleStyle(.button)
                    }
                }
            }
            DatePicker("时间", selection: $draft.date, displayedComponents: .hourAndMinute)
        case .cron:
            TextField("分 时 日 月 星期", text: $draft.cron).font(.body.monospaced())
        }
    }

    private func weekday(_ number: Int) -> Binding<Bool> {
        Binding(
            get: { draft.weekdays.contains(number) },
            set: { isOn in
                if isOn { draft.weekdays.insert(number) } else { draft.weekdays.remove(number) }
            }
        )
    }

    private var preview: String {
        do {
            return try draft.spec().firstRun(after: Date()).map(ScheduleParser.format) ?? "永远不会到"
        } catch {
            return error.localizedDescription
        }
    }

    private func load() {
        if let schedule {
            draft = ScheduleDraft(spec: schedule.spec)
            freeArguments = schedule.arguments.map(ShellText.quote).joined(separator: " ")
        } else {
            draft.kind = .daily
        }
        values = parameters.enumerated().map { index, parameter in
            if let saved = schedule?.arguments, saved.indices.contains(index) { return saved[index] }
            return parameter.defaultValue ?? ""
        }
    }

    private func save() {
        do {
            var arguments = values
            if parameters.isEmpty {
                guard let words = ShellText.splitArguments(ShellText.undoSmartPunctuation(freeArguments)) else {
                    throw ReasonError("参数里的引号没有配对。")
                }
                arguments = words
            }
            let new = ScriptSchedule(id: schedule?.id ?? UUID(), spec: try draft.spec(), arguments: arguments, isPaused: schedule?.isPaused ?? false)
            if let index = model.settings[script: script].schedules.firstIndex(where: { $0.id == new.id }) {
                model.settings[script: script].schedules[index] = new
            } else {
                model.settings[script: script].schedules.append(new)
            }
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }
}
