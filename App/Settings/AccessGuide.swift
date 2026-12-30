import AgentCore
import SwiftUI

/// 一步步带用户给两项系统授权。能读到、能发送后会自动变成已完成。
struct AccessGuide: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openSettings) private var openSettings
    @State private var style: PermissionStyle
    @State private var scope = ReadingScope.messagesFolder
    /// 已经能读到消息，但用户想换一种给法。
    @State private var isChangingScope = false

    init(style: PermissionStyle) { _style = State(initialValue: style) }

    private var isDone: Bool { (!model.needsReading || model.receiving.canRead) && model.canSend }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Text(introduction)
                    if model.shouldMoveApp && !isDone {
                        Text("BubbleShell 现在不在“应用程序”文件夹里。请先退出，把它拖进“应用程序”再打开，不然授权会失效。")
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("授权引导").font(.title2.bold())
                }
                if model.needsReading { reading }
                sending
            }
            .formStyle(.grouped)
            Divider()
            footer
        }
        .frame(width: 620, height: 650)
        // 开着引导时盯着"信息"，它刚启动时查不到授权结果。
        .task {
            while !Task.isCancelled {
                model.allowQuittingWithGuide()
                if model.messagesAccess == .unknown { model.lookUpMessagesAccess() }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    private var introduction: String {
        if isDone { return model.needsReading ? "都好了，可以收发 iMessage 了。" : "好了，可以发 iMessage 了。" }
        return model.needsReading
            ? "收发 iMessage 要两项系统授权：一项用来收，一项用来发。"
            : "发 iMessage 只要一项系统授权。以后打开收 iMessage 时，再补上另一项。"
    }

    // MARK: 收消息

    @ViewBuilder private var reading: some View {
        Section {
            if model.receiving.canRead {
                GuideStatus(isDone: true, text: "已完成，能读到“信息”里的新消息。") {
                    if style == .folderChoice, !isChangingScope { Button("更改范围") { isChangingScope = true } }
                }
                if isChangingScope { readingSteps(isReplacing: true) }
            } else {
                readingProblem
            }
        } header: {
            Text("1. 收消息")
        }
    }

    @ViewBuilder private var readingProblem: some View {
        switch model.receiving.error {
        case nil:
            GuideStatus(isDone: false, text: "正在检查。") { ProgressView().controlSize(.small) }
        case .notFound?:
            GuideStatus(isDone: false, text: ChatDatabaseError.notFound.localizedDescription) {
                Button("打开“信息”") { model.openMessages() }
            }
        case .queryFailed(let detail)?:
            GuideStatus(isDone: false, text: "读取时出错：\(detail)") { EmptyView() }
        case .noPermission?, .cannotOpen?:
            GuideStatus(isDone: false, text: readingReason) { EmptyView() }
            readingSteps(isReplacing: model.readingLoss == .afterUpdate)
        }
    }

    private var readingReason: String {
        switch model.readingLoss {
        case .neverGranted: return "还没有授权。照下面的步骤做一次。"
        case .afterUpdate: return "BubbleShell 换过版本，系统不认原来的授权了。照下面的步骤删掉旧的，再加一次。"
        case .revoked: return "原来的授权没有了，可能在系统设置里关掉了。照下面的步骤再给一次。"
        }
    }

    @ViewBuilder private func readingSteps(isReplacing: Bool) -> some View {
        if style == .folderChoice {
            Picker("给多大范围", selection: $scope) {
                ForEach(ReadingScope.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(scope.explanation).font(.callout).foregroundStyle(.secondary)
        }
        GuideSteps(steps: AccessGuidance.readingSteps(style: style, scope: scope, isReplacing: isReplacing))
        HStack {
            Button("打开系统设置") { model.openReadingSettings(style) }
            if style == .folderChoice, scope == .messagesFolder {
                Button("拷贝路径") { copyToClipboard(AccessGuidance.messagesFolder) }
            }
            Spacer()
            // 自动检查脚本靠这个标识找到按钮。
            Button("重新打开 BubbleShell") { model.relaunch() }.accessibilityIdentifier("guide.relaunch")
        }
        Button(style == .folderChoice ? "没有看到这样的窗口？看旧系统的步骤" : "看到的是“选取文件夹”的窗口？看新系统的步骤") {
            style = style.other
        }
        .buttonStyle(.link)
        .font(.callout)
    }

    // MARK: 发消息

    @ViewBuilder private var sending: some View {
        Section {
            switch model.messagesAccess {
            case .unknown:
                GuideStatus(
                    isDone: false,
                    text: model.sendingLoss == .neverGranted
                        ? "点“授权”，系统会问是否允许 BubbleShell 控制“信息”，选允许。"
                        : "换过版本后要重新确认一次。点“授权”，系统再问时选允许。"
                ) {
                    Button("授权") { model.checkMessagesAccess() }
                }
            case .checking:
                GuideStatus(isDone: false, text: "请在系统弹出的窗口里选允许。") { ProgressView().controlSize(.small) }
            case .granted(let accounts) where accounts > 0:
                GuideStatus(isDone: true, text: "已完成，可以通过“信息”发送。") { EmptyView() }
            case .granted:
                GuideStatus(isDone: false, text: "授权好了，但“信息”里没有启用的 iMessage 账号。登录后点“重新检查”。") {
                    Button("打开“信息”") { model.openMessages() }
                    Button("重新检查") { model.checkMessagesAccess() }
                }
            case .denied:
                GuideStatus(isDone: false, text: "系统记着“不允许”，不会自己再问。") { EmptyView() }
                GuideSteps(steps: [
                    "点 **重新询问**，在系统弹出的窗口里选允许。",
                    "没有弹出窗口的话，点 **打开系统设置**，在 **自动化** 里打开 BubbleShell 下面的“信息”，再点 **重新检查**。"
                ])
                HStack {
                    Button("重新询问") { model.askAboutMessagesAgain() }
                    Button("打开系统设置") { model.openAutomationSettings() }
                    Spacer()
                    Button("重新检查") { model.checkMessagesAccess() }
                }
            case .problem(let reason):
                GuideStatus(isDone: false, text: reason) { Button("重新检查") { model.checkMessagesAccess() } }
            }
        } header: {
            Text(model.needsReading ? "2. 发消息" : "发消息")
        }
    }

    private var footer: some View {
        HStack {
            let needsContact = model.settings.contacts.isEmpty
            if isDone, needsContact {
                Text("下一步：加上你 iPhone 的 iMessage 地址。").foregroundStyle(.secondary)
            }
            Spacer()
            if isDone {
                Button(needsContact ? "去加联系人" : "完成") {
                    model.closeGuide()
                    if needsContact {
                        model.settingsTab = .messaging
                        openSettings()
                    }
                }
                .keyboardShortcut(.defaultAction)
            } else {
                Button("以后再说") { model.closeGuide() }
                    .accessibilityIdentifier("guide.later")
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding()
    }
}

/// 一项的当前状态，右边可以放按钮。
private struct GuideStatus<Actions: View>: View {
    let isDone: Bool
    let text: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isDone ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(isDone ? Color.green : Color.orange)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer()
            actions
        }
    }
}

private struct GuideSteps: View {
    let steps: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                    // 用 Markdown 显示粗体。
                    Text(LocalizedStringKey(step)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 2)
    }
}
