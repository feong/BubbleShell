import AgentCore
import SwiftUI

struct TasksPage: View {
    @EnvironmentObject private var model: AppModel
    @State private var toDelete: ScheduledTask?

    var body: some View {
        Form {
            if !model.configuration.remoteControlEnabled {
                Section { Text("“允许遥控”已关闭，定时任务现在不会执行。").foregroundStyle(.orange) }
            }
            Section {
                if model.tasks.isEmpty { Text("还没有定时任务。").foregroundStyle(.secondary) }
                ForEach(model.tasks) { task in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.action).lineLimit(2)
                            Text(detail(task)).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("现在运行") { model.runTaskNow(task) }
                        Button("修改") { model.taskEditor = TaskEditorState(task: task) }
                        Button(task.isPaused ? "恢复" : "暂停") { model.setTask(task, paused: !task.isPaused) }
                        Button("删除", role: .destructive) { toDelete = task }
                    }
                }
            } footer: {
                Text("到点后结果用 iMessage 发给接收的人。手机上也能新建，例如 /daily 9:00 /status。")
            }
        }
        .formStyle(.grouped)
        .toolbar {
            Button("新建", systemImage: "plus") { model.taskEditor = TaskEditorState(task: nil) }
        }
        .sheet(item: $model.taskEditor) { state in
            TaskEditor(task: state.task).environmentObject(model)
        }
        .confirmationDialog(
            "删除这个定时任务？",
            isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }),
            presenting: toDelete
        ) { task in
            Button("删除", role: .destructive) { model.deleteTask(task) }
        } message: { task in
            Text(task.action)
        }
        .task { await model.refreshTasks() }
    }

    private func detail(_ task: ScheduledTask) -> String {
        let next = task.isPaused ? "已暂停" : "下次 \(task.nextRun.map(ScheduleParser.format) ?? "未定")"
        return "#\(task.id)，\(task.spec.summary)，\(next)，发给 \(model.contactName(for: task.owner))"
    }
}

/// 新建或修改一个定时任务。
private struct TaskEditor: View {
    let task: ScheduledTask?

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var owner = ""
    @State private var action = ActionDraft()
    @State private var schedule = ScheduleDraft()
    @State private var problem: String?
    @State private var isSaving = false

    private static let weekdays: [(number: Int, title: String)] = [
        (1, "一"), (2, "二"), (3, "三"), (4, "四"), (5, "五"), (6, "六"), (0, "日")
    ]

    private var contact: Contact? { model.configuration.contact(for: owner) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("做什么") {
                    Picker("类型", selection: $action.kind) {
                        ForEach(ActionDraft.Kind.allCases) { Text($0.title).tag($0) }
                    }
                    actionFields
                }
                Section("什么时候") {
                    Picker("重复", selection: $schedule.kind) {
                        ForEach(ScheduleDraft.Kind.allCases) { Text($0.title).tag($0) }
                    }
                    scheduleFields
                    LabeledContent("下次执行", value: preview)
                }
                Section {
                    Picker("结果发给", selection: $owner) {
                        ForEach(model.configuration.contacts) { Text($0.name).tag($0.handle) }
                    }
                } footer: {
                    if model.configuration.contacts.isEmpty {
                        Text("还没有联系人，请先到“联系人”页添加。")
                    } else if let contact, let permission = action.kind.permission, !contact.permissions.contains(permission) {
                        Text("\(contact.name) 没有“\(permission.title)”权限，请先到“联系人”页打开。").foregroundStyle(.orange)
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if let problem { Text(problem).foregroundStyle(.red).font(.callout) }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(task == nil ? "新建" : "保存", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving || contact == nil)
            }
            .padding()
        }
        .frame(width: 520, height: 520)
        .onAppear(perform: load)
    }

    @ViewBuilder private var actionFields: some View {
        switch action.kind {
        case .reminder:
            TextField("提醒内容", text: $action.text)
        case .script:
            Picker("脚本", selection: $action.scriptName) {
                Text("请选择").tag("")
                ForEach(model.scripts) { Text($0.fileName).tag($0.fileName) }
                // 手机上建的任务可能没写扩展名，或者脚本已经删了，也要显示出来。
                if !action.scriptName.isEmpty, !model.scripts.contains(where: { $0.fileName == action.scriptName }) {
                    Text(action.scriptName).tag(action.scriptName)
                }
            }
            TextField("参数", text: $action.scriptArguments, prompt: Text("可以不填"))
        case .shell:
            TextField("命令", text: $action.text, prompt: Text("例如 df -h")).font(.body.monospaced())
        case .status:
            Picker("内容", selection: $action.query) {
                ForEach(ActionDraft.queries, id: \.command) { Text($0.title).tag($0.command) }
            }
        case .ask:
            TextField("问题", text: $action.text, axis: .vertical).lineLimit(2...5)
        }
    }

    @ViewBuilder private var scheduleFields: some View {
        switch schedule.kind {
        case .once:
            DatePicker("时间", selection: $schedule.date)
        case .every:
            HStack {
                TextField("每隔", value: $schedule.amount, format: .number.grouping(.never))
                Picker("单位", selection: $schedule.unit) {
                    ForEach(ScheduleDraft.Unit.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
        case .daily:
            DatePicker("时间", selection: $schedule.date, displayedComponents: .hourAndMinute)
        case .weekly:
            LabeledContent("哪几天") {
                HStack(spacing: 4) {
                    ForEach(Self.weekdays, id: \.number) { day in
                        Toggle(day.title, isOn: weekday(day.number)).toggleStyle(.button)
                    }
                }
            }
            DatePicker("时间", selection: $schedule.date, displayedComponents: .hourAndMinute)
        case .cron:
            TextField("分 时 日 月 星期", text: $schedule.cron).font(.body.monospaced())
        }
    }

    private func weekday(_ number: Int) -> Binding<Bool> {
        Binding(
            get: { schedule.weekdays.contains(number) },
            set: { isOn in
                if isOn { schedule.weekdays.insert(number) } else { schedule.weekdays.remove(number) }
            }
        )
    }

    private var preview: String {
        do {
            return try schedule.spec().firstRun(after: Date()).map(ScheduleParser.format) ?? "永远不会到"
        } catch {
            return error.localizedDescription
        }
    }

    private func load() {
        model.refreshScripts()
        if let task {
            owner = task.owner
            action = ActionDraft(action: task.action)
            schedule = ScheduleDraft(spec: task.spec)
        } else {
            owner = model.configuration.contacts.first?.handle ?? ""
        }
    }

    private func save() {
        isSaving = true
        Task {
            problem = await model.saveTask(id: task?.id, owner: owner, action: action, schedule: schedule)
            isSaving = false
            if problem == nil { dismiss() }
        }
    }
}
