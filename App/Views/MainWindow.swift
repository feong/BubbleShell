import AgentCore
import SwiftUI

struct MainWindow: View {
    static let id = "main"

    private enum Page: String, CaseIterable, Identifiable {
        case overview = "概览"
        case contacts = "联系人"
        case scripts = "脚本"
        case tasks = "定时任务"
        case llm = "大模型"
        case api = "局域网接口"
        case log = "记录"
        case settings = "设置"

        var id: String { rawValue }

        var icon: String {
            switch self {
            case .overview: return "gauge.with.dots.needle.67percent"
            case .contacts: return "person.crop.circle.badge.checkmark"
            case .scripts: return "scroll"
            case .tasks: return "clock"
            case .llm: return "sparkles"
            case .api: return "network"
            case .log: return "list.bullet.rectangle"
            case .settings: return "gearshape"
            }
        }
    }

    @EnvironmentObject private var model: AppModel
    @State private var page: Page? = .overview

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: $page) { page in
                Label(page.rawValue, systemImage: page.icon).tag(page)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 180)
        } detail: {
            Group {
                switch page ?? .overview {
                case .overview: OverviewPage()
                case .contacts: ContactsPage()
                case .scripts: ScriptsPage()
                case .tasks: TasksPage()
                case .llm: LLMPage()
                case .api: APIPage()
                case .log: LogPage()
                case .settings: SettingsPage()
                }
            }
            .navigationTitle((page ?? .overview).rawValue)
        }
        .alert("出了点问题", isPresented: Binding(
            get: { model.alertMessage != nil },
            set: { if !$0 { model.alertMessage = nil } }
        )) {
            Button("好") { model.alertMessage = nil }
        } message: {
            Text(model.alertMessage ?? "")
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

func copyToClipboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
