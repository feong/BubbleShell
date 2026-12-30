import AgentCore
import SwiftUI

struct OverviewPage: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle("允许遥控", isOn: $model.configuration.remoteControlEnabled)
            } footer: {
                Text("关掉后不处理任何收到的消息，也不跑定时任务。局域网接口不受影响。")
            }

            Section("权限") {
                databaseRow
                messagesRow
            }

            Section("状态") {
                contactsRow
                serverRow
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var databaseRow: some View {
        if let error = model.engineStatus.databaseError {
            StatusRow(
                level: .bad, title: "读取消息",
                detail: "需要“完全磁盘访问权限”。在系统设置里打开 BubbleShell，然后退出并重新打开这个 app。\n\(error)"
            ) {
                Button("打开系统设置") { model.openPrivacySettings("Privacy_AllFiles") }
            }
        } else if model.engineStatus.lastPoll == nil {
            StatusRow(level: .idle, title: "读取消息", detail: "正在检查。") { EmptyView() }
        } else {
            StatusRow(level: .good, title: "读取消息", detail: "能读到“信息”里的新消息。") { EmptyView() }
        }
    }

    @ViewBuilder private var messagesRow: some View {
        switch model.messagesAccess {
        case .unknown:
            StatusRow(level: .idle, title: "发送消息", detail: "点“检查”，系统会问是否允许控制“信息”，请选允许。") {
                Button("检查") { model.checkMessagesAccess() }
            }
        case .checking:
            StatusRow(level: .idle, title: "发送消息", detail: "正在检查，请留意系统弹出的窗口。") {
                ProgressView().controlSize(.small)
            }
        case .granted(let accounts):
            StatusRow(
                level: accounts > 0 ? .good : .bad, title: "发送消息",
                detail: accounts > 0 ? "可以通过“信息”发送。" : "“信息”里没有启用的 iMessage 账号，请先打开“信息”登录。"
            ) {
                Button("重新检查") { model.checkMessagesAccess() }
            }
        case .problem(let reason):
            StatusRow(level: .bad, title: "发送消息", detail: reason) {
                Button("打开系统设置") { model.openPrivacySettings("Privacy_Automation") }
                Button("重新检查") { model.checkMessagesAccess() }
            }
        }
    }

    private var contactsRow: some View {
        let count = model.configuration.contacts.count
        return StatusRow(
            level: count > 0 ? .good : .warning, title: "联系人",
            detail: count > 0 ? "\(count) 个人可以遥控这台 Mac。" : "还没有人能遥控这台 Mac。在“联系人”页加上你 iPhone 用的 iMessage 地址。"
        ) { EmptyView() }
    }

    @ViewBuilder private var serverRow: some View {
        switch model.serverState {
        case .stopped:
            StatusRow(level: .idle, title: "局域网接口", detail: "没有打开。") { EmptyView() }
        case .starting:
            StatusRow(level: .idle, title: "局域网接口", detail: "正在启动。") { EmptyView() }
        case .running(let port):
            StatusRow(
                level: .good, title: "局域网接口",
                detail: model.configuration.api.allowsLAN ? "端口 \(String(port))，同一局域网可以访问。" : "端口 \(String(port))，只有这台 Mac 能访问。"
            ) { EmptyView() }
        case .failed(let reason):
            StatusRow(level: .bad, title: "局域网接口", detail: reason) { EmptyView() }
        }
    }
}
