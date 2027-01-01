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
                HStack(spacing: 6) {
                    Text(schedule.spec.summary)
                    if let followed { SmallTag(text: "跟着“\(followed.question)”", image: "link", color: .blue) }
                    if next?.original != nil { SmallTag(text: "脚本推迟了", image: "clock", color: .blue) }
                }
                Text(note).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("现在运行") { model.runNow(schedule, of: script) }
                if let original = next?.original {
                    Button("取消推迟，回到 \(time(original))") { model.cancelPostponement(of: schedule) }
                }
                Button("修改…") { model.scriptSheet = .schedule(script: script, schedule) }
                Divider()
                Button("删除", role: .destructive) { model.settings[script: script].schedules.removeAll { $0.id == schedule.id } }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityIdentifier("schedule.menu")
            Switch(title: "这条定时", isOn: Binding(get: { !schedule.isPaused }, set: setOn))
        }
    }

    private var next: NextRun? { schedule.isPaused ? nil : model.upcoming.schedules[schedule.id] }

    private var followed: ScriptSetting? {
        model.scripts.first { $0.fileName == script }.flatMap { model.settings.followed(schedule, in: $0) }
    }

    private func setOn(_ isOn: Bool) {
        guard let index = model.settings[script: script].schedules.firstIndex(where: { $0.id == schedule.id }) else { return }
        model.settings[script: script].schedules[index].isPaused = !isOn
    }

    private var note: String {
        var parts: [String] = []
        if schedule.isPaused {
            parts.append("已暂停")
        } else if let next {
            parts.append("下次 \(time(next.date))")
            if let original = next.original { parts.append("原来是 \(time(original))") }
        } else if case .once = schedule.spec {
            parts.append("已经过了")
        } else {
            parts.append("没有在等")
        }
        if let name = schedule.follows, followed == nil { parts.append("原来跟着的设置项 \(name) 没有了，间隔先不变") }
        if !schedule.arguments.isEmpty { parts.append(words(of: schedule.arguments)) }
        return parts.joined(separator: "，")
    }
}

/// 脚本自己约好的那一次，到点运行完就没有了。
struct BookingRow: View {
    let script: String
    let booking: Booking

    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("\(time(booking.date)) 再运行一次")
                    SmallTag(text: "临时预约", image: "clock", color: .blue)
                }
                Text(note).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("取消预约") { model.cancelBooking(of: script) }.accessibilityIdentifier("booking.cancel")
        }
    }

    private var note: String {
        var parts = ["脚本自己约的"]
        if !booking.arguments.isEmpty { parts.append(words(of: booking.arguments)) }
        // 到点了还在这里，就是在等它跑完。
        if model.isRunning(script), booking.date < Date() { parts.append("等现在这次跑完") }
        return parts.joined(separator: "，")
    }
}

/// 今天的只写几点。
func time(_ date: Date) -> String {
    Calendar.current.isDateInToday(date) ? date.formatted(.dateTime.hour().minute()) : ScheduleParser.format(date)
}

/// 带了什么参数。
private func words(of arguments: [String]) -> String {
    "参数 " + arguments.map { $0.isEmpty ? "（没填）" : $0 }.joined(separator: " ")
}

/// 新建或修改一条定时。
struct ScheduleEditor: View {
    let script: String
    let schedule: ScriptSchedule?

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ScheduleDraft()
    /// 间隔跟着哪个设置项，空的是固定的时长。
    @State private var follows = ""
    @State private var values: [String] = []
    @State private var freeArguments = ""
    @State private var problem: String?

    private static let weekdays: [(number: Int, title: String)] = [
        (1, "一"), (2, "二"), (3, "三"), (4, "四"), (5, "五"), (6, "六"), (0, "日")
    ]

    private var info: ScriptInfo? { model.scripts.first { $0.fileName == script } }
    private var parameters: [ScriptParameter] { info?.parameters ?? [] }
    /// 可以跟着的设置项。
    private var durations: [ScriptSetting] { info?.settings.filter { $0.kind == .duration } ?? [] }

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
                        // 用了设置项又没声明参数的，就是不要参数。
                        if info?.settings.isEmpty ?? true {
                            TextField("参数", text: $freeArguments, prompt: Text("可以不填，多个用空格隔开"))
                        }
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
            if !durations.isEmpty {
                Picker("每隔", selection: $follows) {
                    Text("固定的时长").tag("")
                    Divider()
                    ForEach(durations) { Text("跟着“\($0.question)”（\(now($0))）").tag($0.name) }
                }
                .accessibilityIdentifier("schedule.follows")
            }
            if follows.isEmpty {
                HStack {
                    TextField(durations.isEmpty ? "每隔" : "多久", value: $draft.amount, format: .number.grouping(.never))
                    Picker("单位", selection: $draft.unit) {
                        ForEach(ScheduleDraft.Unit.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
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

    /// 设置项现在是多久。
    private func now(_ setting: ScriptSetting) -> String {
        guard let seconds = seconds(of: setting) else { return "还没填" }
        return "现在 \(ScheduleParser.describe(seconds: seconds))"
    }

    private func seconds(of setting: ScriptSetting) -> Int? {
        model.resolve(setting, of: script).value.flatMap(ScheduleParser.duration)
    }

    private var followed: ScriptSetting? { draft.kind == .every ? durations.first { $0.name == follows } : nil }

    /// 跟着设置项的，按它现在的值算。还没填的先按一小时，填了就会改过来。
    private func spec() throws -> ScheduleSpec {
        guard let followed else { return try draft.spec() }
        return .every(seconds: max(ScheduleParser.minimumInterval, seconds(of: followed) ?? 3600))
    }

    private var preview: String {
        do {
            return try spec().firstRun(after: Date()).map(ScheduleParser.format) ?? "永远不会到"
        } catch {
            return error.localizedDescription
        }
    }

    private func load() {
        if let schedule {
            draft = ScheduleDraft(spec: schedule.spec)
            follows = durations.contains { $0.name == schedule.follows } ? schedule.follows ?? "" : ""
            freeArguments = schedule.arguments.map(ShellText.quote).joined(separator: " ")
        } else {
            draft.kind = durations.isEmpty ? .daily : .every
            follows = durations.first?.name ?? ""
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
            let new = ScriptSchedule(
                id: schedule?.id ?? UUID(), spec: try spec(), arguments: arguments, isPaused: schedule?.isPaused ?? false, follows: followed?.name
            )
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
