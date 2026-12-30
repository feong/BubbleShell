import AgentCore
import SwiftUI

struct ContactsPage: View {
    @EnvironmentObject private var model: AppModel
    @State private var name = ""
    @State private var handle = ""
    @State private var testResults: [UUID: String] = [:]

    private var normalized: String? { HandleNormalizer.normalize(handle) }

    private var problem: String? {
        if handle.isEmpty { return nil }
        guard normalized != nil else { return "请填邮箱，或带国家码的手机号，例如 +8613800138000" }
        return model.configuration.contact(for: handle) == nil ? nil : "已经在列表里了"
    }

    var body: some View {
        Form {
            Section {
                TextField("称呼", text: $name)
                TextField("iMessage 地址", text: $handle, prompt: Text("+8613800138000 或 me@example.com"))
                HStack {
                    if let problem { Text(problem).foregroundStyle(.red).font(.callout) }
                    Spacer()
                    Button("添加", action: add).disabled(normalized == nil || problem != nil)
                }
            } header: {
                Text("添加联系人")
            } footer: {
                Text("填 iPhone 发消息时显示的地址：iPhone 上 设置 > App > 信息 > 发送与接收 里的“开始新对话时使用”。只有列表里的地址能遥控这台 Mac，其他人发来的消息不会得到任何回应。")
            }

            ForEach($model.configuration.contacts) { $contact in
                Section {
                    ForEach(Permission.allCases, id: \.self) { permission in
                        Toggle(isOn: binding(permission, $contact)) {
                            Text(permission.title)
                            if permission == .shell {
                                Text("能在这台 Mac 上执行任何命令，包括删除文件。只给你自己开。")
                            }
                        }
                    }
                    HStack {
                        Button("发测试消息") { sendTest(contact) }
                        Text(testResults[contact.id] ?? "").foregroundStyle(.secondary).font(.callout)
                        Spacer()
                        Button("移除", role: .destructive) { remove(contact) }
                    }
                } header: {
                    Text("\(contact.name)  \(contact.handle)")
                }
            }
        }
        .formStyle(.grouped)
    }

    private func binding(_ permission: Permission, _ contact: Binding<Contact>) -> Binding<Bool> {
        Binding(
            get: { contact.wrappedValue.permissions.contains(permission) },
            set: { isOn in
                if isOn {
                    contact.wrappedValue.permissions.insert(permission)
                } else {
                    contact.wrappedValue.permissions.remove(permission)
                }
            }
        )
    }

    private func add() {
        guard let normalized else { return }
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        model.configuration.contacts.append(Contact(name: label.isEmpty ? normalized : label, handle: normalized))
        // 第一个联系人顺便当作接口的默认收件人。
        if model.configuration.api.defaultRecipient.isEmpty { model.configuration.api.defaultRecipient = normalized }
        name = ""
        handle = ""
    }

    private func remove(_ contact: Contact) {
        model.configuration.contacts.removeAll { $0.id == contact.id }
        if model.configuration.api.defaultRecipient == contact.handle { model.configuration.api.defaultRecipient = "" }
    }

    private func sendTest(_ contact: Contact) {
        testResults[contact.id] = "正在发送…"
        Task { testResults[contact.id] = await model.sendTest(to: contact) }
    }
}
