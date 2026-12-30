import AgentCore
import SwiftUI

struct LogPage: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Table(model.activity) {
            TableColumn("时间") { Text($0.date.formatted(date: .numeric, time: .standard)) }.width(min: 130, ideal: 150)
            TableColumn("类型") { Text($0.kind.title) }.width(50)
            TableColumn("来自") { Text($0.peer ?? "") }.width(min: 80, ideal: 120)
            TableColumn("内容") { Text($0.message).textSelection(.enabled).help($0.message) }
        }
        .overlay {
            if model.activity.isEmpty { Text("还没有记录。").foregroundStyle(.secondary) }
        }
        .toolbar {
            Button("在访达中显示记录文件") { NSWorkspace.shared.activateFileViewerSelecting([model.paths.logFile]) }
        }
    }
}

struct SettingsPage: View {
    @EnvironmentObject private var model: AppModel

    private var shell: Binding<ShellConfiguration> { $model.configuration.shell }

    var body: some View {
        Form {
            Section("运行") {
                Toggle("登录时打开", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
                Toggle("启动时在后台打开“信息”", isOn: $model.configuration.opensMessagesAtLaunch)
                Toggle("防止 Mac 因空闲而睡眠", isOn: $model.configuration.preventsSleep)
            }

            Section {
                TextField("Shell", text: shell.shellPath)
                TextField("工作目录", text: shell.workingDirectory, prompt: Text("留空就是用户主目录"))
                TextField("最长运行（秒）", value: shell.timeoutSeconds, format: .number.grouping(.never))
                Stepper("最多同时运行 \(model.configuration.shell.maxConcurrentJobs) 个", value: shell.maxConcurrentJobs, in: 1...20)
                Toggle("还原 iPhone 的智能标点", isOn: shell.fixSmartPunctuation)
            } header: {
                Text("命令和脚本")
            } footer: {
                Text("iPhone 键盘会把直引号换成弯引号、把两个连字符换成破折号，命令会因此出错。打开后，执行前会换回来。")
            }

            Section {
                TextField("多旧的消息不再执行（秒）", value: $model.configuration.maxMessageAgeSeconds, format: .number.grouping(.never))
                TextField("每分钟最多处理多少条", value: $model.configuration.commandsPerMinute, format: .number.grouping(.never))
                TextField("单条回复最多多少字", value: $model.configuration.maxReplyCharacters, format: .number.grouping(.never))
            } header: {
                Text("消息")
            } footer: {
                Text("Mac 睡眠或断网后恢复时，积压的旧消息不会执行，会回复你一声。")
            }
        }
        .formStyle(.grouped)
    }
}
