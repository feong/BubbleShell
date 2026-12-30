import AgentCore
import SwiftUI

struct ScriptsPage: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Form {
            Section {
                if model.scripts.isEmpty { Text("还没有脚本。").foregroundStyle(.secondary) }
                ForEach(model.scripts) { script in
                    LabeledContent {
                        Text("/run \(script.url.deletingPathExtension().lastPathComponent)")
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                    } label: {
                        Text(script.fileName)
                        if !script.summary.isEmpty { Text(script.summary) }
                    }
                }
                HStack {
                    Button("打开脚本目录") { model.openScriptsFolder() }
                    Button("刷新") { model.refreshScripts() }
                }
            } footer: {
                Text("把脚本放进目录就能用。支持 .sh .zsh .py .rb .js .applescript .scpt，以及任何有执行权限的文件。脚本开头第一行注释会当作说明显示。")
            }
        }
        .formStyle(.grouped)
        .onAppear { model.refreshScripts() }
    }
}

struct TasksPage: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Form {
            Section {
                if model.tasks.isEmpty { Text("还没有定时任务。").foregroundStyle(.secondary) }
                ForEach(model.tasks) { task in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("#\(task.id)  \(task.action)")
                            Text(detail(task)).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(task.isPaused ? "恢复" : "暂停") { model.setTask(task, paused: !task.isPaused) }
                        Button("删除", role: .destructive) { model.deleteTask(task) }
                    }
                }
            } footer: {
                Text("在 iPhone 上发消息来新建，例如：\n/daily 9:00 /status\n/at 18:30 开会\n/cron 0 9 * * 1-5 /run 日报")
            }
        }
        .formStyle(.grouped)
        .task { await model.refreshTasks() }
    }

    private func detail(_ task: ScheduledTask) -> String {
        let next = task.isPaused ? "已暂停" : "下次 \(task.nextRun.map(ScheduleParser.format) ?? "未定")"
        return "\(task.spec.summary)，\(next)，\(model.contactName(for: task.owner)) 建的"
    }
}
