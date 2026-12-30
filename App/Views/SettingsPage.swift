import AgentCore
import SwiftUI

struct SettingsPage: View {
    @EnvironmentObject private var model: AppModel

    private static let retentions: [(days: Int, title: String)] = [
        (7, "7 天"), (30, "30 天"), (90, "90 天"), (365, "1 年"), (0, "一直保留")
    ]

    private var shell: Binding<ShellConfiguration> { $model.configuration.shell }

    var body: some View {
        Form {
            Section("运行") {
                Toggle("登录时打开", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
                Toggle("启动时在后台打开“信息”", isOn: $model.configuration.opensMessagesAtLaunch)
                Toggle("防止 Mac 因空闲而睡眠", isOn: $model.configuration.preventsSleep)
            }

            Section {
                Picker("历史保留多久", selection: $model.configuration.historyRetentionDays) {
                    ForEach(Self.retentions, id: \.days) { Text($0.title).tag($0.days) }
                }
                .onChange(of: model.configuration.historyRetentionDays) { model.pruneHistory() }
            } header: {
                Text("历史")
            } footer: {
                Text("历史只存在这台 Mac 上，过期的会自动删除。总大小超过 200 MB 时，从最旧的开始删。")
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
