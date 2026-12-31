import AgentCore
import SwiftUI

/// 让 AI 工具来写脚本：接上 MCP，或者把说明拷给网页聊天。
struct AgentTab: View {
    @EnvironmentObject private var model: AppModel

    private let setup = AgentSetup(program: Bundle.main.executablePath ?? "/Applications/BubbleShell.app/Contents/MacOS/BubbleShell")

    var body: some View {
        Form {
            Section {
                Toggle("让 AI 工具读写和试运行脚本", isOn: $model.settings.agent.isEnabled)
            } footer: {
                Text("""
                打开后，Claude Code、Cursor 这类支持 MCP 的 AI 工具能列出、读取、新建、修改和试运行这里的脚本。\
                它们看不到联系人、消息和密钥，也改不了设置里填的值、定时、收不收 iMessage 和谁能用。\
                试运行会真的执行脚本里的命令，只是不会真的发消息、提问和设提醒。只有这台 Mac 上的程序能用，不经过网络。
                """).note()
            }

            if model.settings.agent.isEnabled {
                connection
                Section("AI 最近改的") { EditList() }
            }

            Section {
                LabeledContent("给 BubbleShell 写脚本的说明") { CopyGuideButton() }
            } header: {
                Text("不支持 MCP 的网页聊天")
            } footer: {
                Text("把说明贴给它，它就知道怎么写。说明是这一版的，更新 BubbleShell 以后要重新拷贝。用 MCP 的不用管，每次连上拿到的都是最新的。").note()
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var connection: some View {
        Section {
            if AppIdentity.location != .settled {
                Label("先把 BubbleShell 放进“应用程序”，从那里打开，再来拷贝。换了位置，下面的配置就用不了了。", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            code("Claude Code", setup.claudeCommand)
            code("其他工具", setup.json)
        } header: {
            Text("接上")
        } footer: {
            Text("Claude Code 的，在终端里运行一次。其他工具的，贴进它的 MCP 配置文件。只用做一次，BubbleShell 换了位置才要重新来。").note()
        }
    }

    private func code(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                CopyButton(text: text)
            }
            Text(text).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }
}

private struct CopyGuideButton: View {
    @EnvironmentObject private var model: AppModel
    @State private var isCopied = false

    var body: some View {
        Button(isCopied ? "已拷贝" : "拷贝完整说明") {
            do {
                copyToClipboard(try AppIdentity.guide().text)
            } catch {
                model.alertMessage = "说明读不出来，请重新安装 BubbleShell：\(error.localizedDescription)"
                return
            }
            isCopied = true
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                isCopied = false
            }
        }
    }
}

/// AI 改过哪些脚本，最近的在前。
private struct EditList: View {
    @EnvironmentObject private var model: AppModel
    @State private var edits: [ScriptEdit] = []

    var body: some View {
        Group {
            if edits.isEmpty { Text("还没有改过。").foregroundStyle(.secondary) }
            ForEach(edits) { edit in
                LabeledContent {
                    Text(edit.date, format: .dateTime.month().day().hour().minute()).monospacedDigit()
                } label: {
                    Text(edit.script)
                    Text(edit.summary)
                }
            }
        }
        .task(id: model.historyRevision) { edits = await model.history.edits(limit: 20).filter { $0.author != ScriptEdit.update } }
    }
}

extension ScriptEdit {
    var summary: String { "\(author) \(isNew ? "新建" : "改了内容")" }
}
