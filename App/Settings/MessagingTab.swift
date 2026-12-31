import AgentCore
import SwiftUI

/// iMessage：收不收、白名单、每个人能用什么、被拦下的消息。
struct MessagingTab: View {
    @EnvironmentObject private var model: AppModel

    private var missing: [LibraryScript] { model.missing(in: .messages) }

    var body: some View {
        Form {
            Section {
                Toggle("收 iMessage", isOn: $model.settings.messaging.isReceiving).accessibilityIdentifier("messaging.receive")
                if model.settings.messaging.isReceiving {
                    let health = model.messagingHealth
                    LabeledContent("现在", value: health.text)
                    if !missing.isEmpty {
                        LabeledContent("自带的命令少了 \(missing.count) 个") { Button("放回来") { model.addMessageCommands() } }
                    }
                }
            } footer: {
                Text("打开后，白名单里的人发来的消息可以触发脚本，还需要“完全磁盘访问权限”。不打开时，脚本照样能用 bubble send 发消息。").note()
            }

            Section {
                QuietControl(script: nil)
                ForEach(model.quiet.scripts.keys.sorted(), id: \.self) { QuietControl(script: $0, title: $0) }
            } footer: {
                Text("只拦脚本、定时和接口主动发给你的消息。你从 iPhone 发的命令照常回复，提醒也照常发。没发的记在历史里，恢复时汇总成一条告诉你。").note()
            }

            ForEach(model.settings.contacts) { ContactSection(contact: $0) }
            AddContact()

            if !model.reminders.isEmpty {
                Section("还没到的提醒") {
                    ForEach(model.reminders) { reminder in
                        LabeledContent {
                            Button("删除") { model.removeReminder(reminder) }
                        } label: {
                            Text(reminder.text)
                            Text("\(ScheduleParser.format(reminder.date))，发给 \(model.settings.contact(for: reminder.handle)?.name ?? reminder.handle)")
                        }
                    }
                }
            }

            Section {
                EventList(kinds: [.blocked], empty: "没有。")
            } header: {
                Text("拦下的消息")
            } footer: {
                Text("陌生人、短信和群聊的消息一律不处理，也不回复。这里只记谁在什么时候发的，不记内容。").note()
            }

            Section("细节") {
                Toggle("打开 BubbleShell 时，在后台打开“信息”", isOn: $model.settings.messaging.opensMessagesAtLaunch)
                Toggle(isOn: $model.settings.messaging.restoresPunctuation) {
                    Text("还原 iPhone 的智能标点")
                    Text("iPhone 键盘会把直引号换成弯引号、两个连字符换成破折号，命令会因此出错。")
                }
                TextField("多旧的消息不再处理（秒）", value: $model.settings.messaging.maximumAgeSeconds, format: .number.grouping(.never))
                TextField("每人每分钟最多处理几条", value: $model.settings.messaging.messagesPerMinute, format: .number.grouping(.never))
                TextField("一条回复最多多少字", value: $model.settings.messaging.maximumReplyLength, format: .number.grouping(.never))
            }
        }
        .formStyle(.grouped)
    }
}

private struct ContactSection: View {
    let contact: Contact

    @EnvironmentObject private var model: AppModel
    @State private var testResult = ""

    /// 能由消息触发的脚本，按名字排。
    private var scripts: [String] {
        model.settings.scripts.filter { $0.value.message != nil }.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var body: some View {
        Section {
            Toggle(isOn: isOwner) {
                Text("这是我自己")
                Text("定时运行的结果、“先询问”和没写收件人的消息，都发到这里。")
            }
            if scripts.isEmpty {
                LabeledContent("能用的脚本", value: "还没有由消息触发的脚本")
            } else if model.settings.contacts.count > 1 || !contact.isOwner {
                DisclosureGroup("能用的脚本：\(scripts.filter(isAllowed).count) 个") {
                    ForEach(scripts, id: \.self) { script in
                        Toggle(isOn: allows(script)) {
                            Text(script)
                            if let note = note(script) { Text(note) }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
            HStack {
                Button("发一条测试消息") {
                    testResult = "正在发送…"
                    Task { testResult = await model.sendTest(to: contact) }
                }
                Text(testResult).foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button("移除", role: .destructive) { remove() }
            }
        } header: {
            Text("\(contact.name)  \(contact.handle)")
        }
    }

    private func note(_ script: String) -> String? {
        if LibraryScript.named(script)?.isDangerous ?? false { return "能在这台 Mac 上执行任何命令，只给你自己用" }
        return model.settings[script: script].isEnabled ? nil : "现在停用着"
    }

    private func isAllowed(_ script: String) -> Bool { model.settings[script: script].message?.allowed.contains(contact.id) ?? false }

    private func allows(_ script: String) -> Binding<Bool> {
        Binding(
            get: { isAllowed(script) },
            set: { isOn in
                if isOn {
                    model.settings[script: script].message?.allowed.insert(contact.id)
                } else {
                    model.settings[script: script].message?.allowed.remove(contact.id)
                }
            }
        )
    }

    /// 只能有一个"我自己"。
    private var isOwner: Binding<Bool> {
        Binding(
            get: { contact.isOwner },
            set: { isOn in
                for index in model.settings.contacts.indices {
                    model.settings.contacts[index].isOwner = isOn && model.settings.contacts[index].id == contact.id
                }
            }
        )
    }

    private func remove() {
        model.settings.remove(contact)
        if model.settings.api.defaultRecipient == contact.handle { model.settings.api.defaultRecipient = "" }
    }
}

private struct AddContact: View {
    @EnvironmentObject private var model: AppModel
    @State private var name = ""
    @State private var handle = ""

    private var normalized: String? { HandleNormalizer.normalize(handle) }

    private var problem: String? {
        if handle.isEmpty { return nil }
        guard normalized != nil else { return "请填邮箱，或带国家码的手机号，例如 +8613800138000" }
        return model.settings.contact(for: handle) == nil ? nil : "已经在白名单里了"
    }

    var body: some View {
        Section {
            TextField("称呼", text: $name, prompt: Text("例如 我"))
            TextField("iMessage 地址", text: $handle, prompt: Text("+8613800138000 或 me@example.com"))
            HStack {
                if let problem { Text(problem).foregroundStyle(.red).font(.callout) }
                Spacer()
                Button("添加", action: add).disabled(normalized == nil || problem != nil)
            }
        } header: {
            Text("把一个人加进白名单")
        } footer: {
            Text("填 iPhone 发消息时显示的地址，在 iPhone 的 设置 > App > 信息 > 发送与接收 里，“开始新对话时使用”的那一个。").note()
        }
    }

    private func add() {
        guard let normalized else { return }
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // 第一个加进来的多半是自己。
        let contact = Contact(name: label.isEmpty ? normalized : label, handle: normalized, isOwner: model.settings.contacts.isEmpty)
        var settings = model.settings
        settings.contacts.append(contact)
        if contact.isOwner {
            if settings.api.defaultRecipient.isEmpty { settings.api.defaultRecipient = normalized }
            // 先打开了收消息、后加的联系人，也要能用。能执行任意命令的除外。
            for (name, script) in settings.scripts where script.message?.allowed.isEmpty ?? false && LibraryScript.named(name)?.isDangerous != true {
                settings.scripts[name]?.message?.allowed = [contact.id]
            }
        }
        model.settings = settings
        name = ""
        handle = ""
    }
}
