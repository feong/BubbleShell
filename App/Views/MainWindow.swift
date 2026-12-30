import AgentCore
import SwiftUI

/// 左边栏的各页。
enum Page: String, CaseIterable, Identifiable, Hashable {
    case overview, console, history, scripts, tasks, contacts, llm, api, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "概览"
        case .console: return "控制台"
        case .history: return "历史"
        case .scripts: return "脚本"
        case .tasks: return "定时任务"
        case .contacts: return "联系人"
        case .llm: return "大模型"
        case .api: return "局域网接口"
        case .settings: return "设置"
        }
    }

    var icon: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.67percent"
        case .console: return "terminal"
        case .history: return "clock.arrow.circlepath"
        case .scripts: return "scroll"
        case .tasks: return "calendar.badge.clock"
        case .contacts: return "person.crop.circle.badge.checkmark"
        case .llm: return "sparkles"
        case .api: return "network"
        case .settings: return "gearshape"
        }
    }
}

struct MainWindow: View {
    static let id = "main"

    private static let sections: [(title: String, pages: [Page])] = [
        ("使用", [.overview, .console, .history, .scripts, .tasks]),
        ("设置", [.contacts, .llm, .api, .settings])
    ]

    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationSplitView {
            List(selection: $model.page) {
                ForEach(Self.sections, id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.pages) { page in
                            Label(page.title, systemImage: page.icon).tag(page)
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
        } detail: {
            detail
                .navigationTitle((model.page ?? .overview).title)
        }
        .frame(minWidth: 780, minHeight: 480)
        .task { await model.keepFresh() }
        .alert("出了点问题", isPresented: Binding(
            get: { model.alertMessage != nil },
            set: { if !$0 { model.alertMessage = nil } }
        )) {
            Button("好") { model.alertMessage = nil }
        } message: {
            Text(model.alertMessage ?? "")
        }
    }

    @ViewBuilder private var detail: some View {
        switch model.page ?? .overview {
        case .overview: OverviewPage()
        case .console: ConsolePage()
        case .history: HistoryPage()
        case .scripts: ScriptsPage()
        case .tasks: TasksPage()
        case .contacts: ContactsPage()
        case .llm: LLMPage()
        case .api: APIPage()
        case .settings: SettingsPage()
        }
    }
}

enum StatusLevel { case good, warning, bad, idle }

/// 一行状态：图标、说明，右边可以放按钮。
struct StatusRow<Actions: View>: View {
    let level: StatusLevel
    let title: String
    let detail: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer()
            actions
        }
    }

    private var icon: String {
        switch level {
        case .good: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.circle.fill"
        case .bad: return "xmark.circle.fill"
        case .idle: return "circle"
        }
    }

    private var color: Color {
        switch level {
        case .good: return .green
        case .warning: return .orange
        case .bad: return .red
        case .idle: return .secondary
        }
    }
}

/// 正在运行的命令，可以停掉。没有时不占地方。
struct RunningJobs: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ForEach(model.jobs) { job in
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("#\(job.id)").foregroundStyle(.secondary)
                Text(job.title).lineLimit(1).truncationMode(.middle)
                Text(job.startedAt, style: .timer).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("停止") { model.stopJob(job.id) }
            }
        }
    }
}

func copyToClipboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
