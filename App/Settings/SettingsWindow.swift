import AgentCore
import SwiftUI

enum SettingsTab: String, Hashable { case general, access, messaging, variables, llm, agent, api }

/// 设置窗口，用系统标准的样子：上面一排图标，下面是内容。
struct SettingsWindow: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        TabView(selection: $model.settingsTab) {
            GeneralTab().tabItem { Label("通用", systemImage: "gearshape") }.tag(SettingsTab.general)
            AccessTab().tabItem { Label("权限", systemImage: "lock.shield") }.tag(SettingsTab.access)
            MessagingTab().tabItem { Label("iMessage", systemImage: "message") }.tag(SettingsTab.messaging)
            VariablesTab().tabItem { Label("共用变量", systemImage: "curlybraces") }.tag(SettingsTab.variables)
            LLMTab().tabItem { Label("大模型", systemImage: "sparkles") }.tag(SettingsTab.llm)
            AgentTab().tabItem { Label("MCP", systemImage: "wand.and.stars") }.tag(SettingsTab.agent)
            APITab().tabItem { Label("接口", systemImage: "network") }.tag(SettingsTab.api)
        }
        .frame(width: 640, height: 580)
    }
}

/// 不属于哪个对话的记录：被拦下的消息、接口调用。
struct EventList: View {
    let kinds: [AppEvent.Kind]
    let empty: String

    @EnvironmentObject private var model: AppModel
    @State private var events: [AppEvent] = []

    var body: some View {
        Group {
            if events.isEmpty { Text(empty).foregroundStyle(.secondary) }
            ForEach(events) { event in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.text).textSelection(.enabled)
                        Text([event.kind.title, event.person].compactMap { $0 }.joined(separator: " · "))
                            .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer()
                    Text(event.date, format: .dateTime.month().day().hour().minute())
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        .task(id: model.historyRevision) { events = await model.history.events(kinds, limit: 20) }
    }
}

// MARK: 通用

private struct GeneralTab: View {
    @EnvironmentObject private var model: AppModel
    @State private var isConfirmingClear = false
    @State private var staysInRecents = false

    private static let retentions: [(days: Int, title: String)] = [
        (7, "7 天"), (30, "30 天"), (90, "90 天"), (365, "1 年"), (0, "一直保留")
    ]

    var body: some View {
        Form {
            Section {
                Toggle("登录时打开", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
                Toggle("按时运行脚本", isOn: $model.settings.general.runsSchedules)
                Toggle("防止 Mac 因空闲而睡眠", isOn: $model.settings.general.preventsSleep)
            } footer: {
                Text("Mac 睡着时不会运行脚本，错过的也不会补上，历史里会记一笔。").note()
            }

            if staysInRecents {
                Section {
                    LabeledContent("关掉窗口后，程序坞里还有图标") {
                        Button("打开系统设置…") { DockIcon.openSystemSettings() }.accessibilityIdentifier("dock.settings")
                    }
                } footer: {
                    Text("窗口都关掉以后，本来只留状态栏里的图标。系统设置的“桌面与程序坞”里开着“在程序坞中显示建议 App 和最近使用的 App”时，系统会把它留在程序坞右边，关掉这个开关就不留了。").note()
                }
            }

            Section("运行脚本") {
                TextField("在哪个文件夹里运行", text: $model.settings.general.workingDirectory, prompt: Text("留空就是你的个人文件夹"))
                TextField("最长运行（秒）", value: $model.settings.general.timeoutSeconds, format: .number.grouping(.never))
                Stepper("最多同时运行 \(model.settings.general.maximumRuns) 个", value: $model.settings.general.maximumRuns, in: 1...20)
                Stepper(
                    "提问后等 \(model.settings.general.questionTimeoutMinutes) 分钟",
                    value: $model.settings.general.questionTimeoutMinutes, in: 5...720, step: 5
                )
            }

            Section {
                Picker("历史保留多久", selection: $model.settings.general.historyDays) {
                    ForEach(Self.retentions, id: \.days) { Text($0.title).tag($0.days) }
                }
                Button("清空全部历史…") { isConfirmingClear = true }
            } header: {
                Text("历史")
            } footer: {
                Text("历史只存在这台 Mac 上，包括消息内容和脚本的输出。总大小超过 200 MB 时，从最旧的开始删。").note()
            }
        }
        .formStyle(.grouped)
        .onAppear { staysInRecents = DockIcon.staysInRecents }
        // 从系统设置里改完回来。
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            staysInRecents = DockIcon.staysInRecents
        }
        .confirmationDialog("清空全部历史？", isPresented: $isConfirmingClear) {
            Button("清空", role: .destructive) { Task { await model.history.clear() } }
        } message: {
            Text("所有脚本的运行记录和对话都会删掉，不能恢复。脚本和设置不受影响。")
        }
    }
}

// MARK: 权限

private struct AccessTab: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Form {
            Section {
                row(
                    "发 iMessage", needs: "自动化：控制“信息”", isDone: model.canSend,
                    detail: model.canSend ? "已经可以发送。" : "脚本要发消息时才需要。"
                )
                row(
                    "收 iMessage", needs: "完全磁盘访问权限", isDone: model.receiving.canRead,
                    detail: model.receiving.canRead ? "已经能读到新消息。"
                        : model.needsReading ? "还读不到“信息”里的消息。" : "没有打开收 iMessage，现在不需要。"
                )
                Button("打开授权引导…") { model.openGuide() }.accessibilityIdentifier("access.guide")
            } footer: {
                Text("只运行脚本、看面板，两项都不用给。每次更新 BubbleShell 后，用到的要重新给一次，因为这个 app 没有苹果签发的证书，系统会把新版本当成另一个 app。").note()
            }
            Section {
                Text("脚本用到的其他权限，比如读“文稿”文件夹、录屏、控制别的 app，会在脚本第一次用到时由系统问你，授权对象显示为 BubbleShell。")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { if model.messagesAccess == .unknown { model.lookUpMessagesAccess() } }
    }

    private func row(_ title: String, needs: String, isDone: Bool, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: isDone ? "checkmark.circle.fill" : "circle.dashed").foregroundStyle(isDone ? Color.green : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text("\(needs)。\(detail)").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
