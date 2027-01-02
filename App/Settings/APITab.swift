import AgentCore
import SwiftUI

struct APITab: View {
    @EnvironmentObject private var model: AppModel
    @State private var naming: NamedClient?
    @State private var toRenew: APIClient?
    @State private var toRemove: APIClient?

    private var api: Binding<APISettings> { $model.settings.api }

    /// 能由接口运行的脚本。
    private var runnable: String {
        let names = model.scripts.map(\.fileName).filter { model.settings[script: $0].allowsAPI }
        return names.isEmpty ? "还没有" : names.map { model.settings[script: $0].isEnabled ? $0 : "\($0)（已关掉）" }.joined(separator: "、")
    }

    var body: some View {
        Form {
            Section {
                Toggle("打开接口", isOn: api.isEnabled).accessibilityIdentifier("api.enabled")
                Toggle("允许局域网里的其他设备访问", isOn: api.allowsLAN)
                TextField("端口", value: api.port, format: .number.grouping(.never))
                if case .failed(let reason) = model.serverState { Text(reason).foregroundStyle(.red) }
            } footer: {
                Text("只接受局域网里的请求。接口用的是 HTTP，令牌在局域网里没有加密，请只在信任的网络里打开。").note()
            }

            Section("收件人") {
                Picker("默认收件人", selection: api.defaultRecipient) {
                    Text("不设").tag("")
                    ForEach(model.settings.contacts) { Text($0.name).tag($0.handle) }
                }
                Toggle("可以发给白名单以外的人", isOn: api.allowsAnyRecipient)
            }

            if model.settings.api.isEnabled { tokens }

            Section("最近的调用") {
                EventList(kinds: [.api], empty: "没有。")
            }
        }
        .formStyle(.grouped)
        .sheet(item: $naming) { ClientSheet(client: $0.client) }
        .confirmationDialog("给“\(toRenew?.name ?? "")”换一个令牌？", isPresented: isPresented($toRenew), presenting: toRenew) { client in
            Button("换一个") { Task { await model.renewClient(client) } }
        } message: { client in
            Text("旧的马上不能用，要在“\(client.name)”那边换成新的。别的客户端不受影响。")
        }
        .confirmationDialog("删除“\(toRemove?.name ?? "")”？", isPresented: isPresented($toRemove), presenting: toRemove) { client in
            Button("删除", role: .destructive) { Task { await model.removeClient(client) } }
        } message: { _ in
            Text("它的令牌马上不能用，还在用的设备会收到 401。别的客户端不受影响，以前的历史还在。")
        }
        .onAppear { if model.settings.api.isEnabled { model.loadTokens() } }
    }

    private func isPresented(_ client: Binding<APIClient?>) -> Binding<Bool> {
        Binding(get: { client.wrappedValue != nil }, set: { if !$0 { client.wrappedValue = nil } })
    }

    @ViewBuilder private var tokens: some View {
        Section {
            if model.apiClients?.isEmpty ?? true {
                Text(model.apiClients == nil ? "还没有从钥匙串里读到令牌。" : "还没有客户端，谁都不能调用。").foregroundStyle(.secondary)
            }
            ForEach(model.apiClients ?? []) { client in
                LabeledContent {
                    HStack {
                        TokenText(token: client.token)
                        Menu {
                            Button("改名字…") { naming = NamedClient(client: client) }
                            Button("换一个令牌…") { toRenew = client }
                            Divider()
                            Button("删除…", role: .destructive) { toRemove = client }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityIdentifier("client.menu.\(client.name)")
                    }
                } label: {
                    Text(client.name)
                }
            }
            Button("添加客户端…") { naming = NamedClient(client: nil) }.accessibilityIdentifier("client.add")
        } header: {
            Text("客户端")
        } footer: {
            Text("每个设备或应用用自己的令牌，历史里会写明是谁调用的。换掉或删除一个，别的不受影响。").note()
        }

        if let client = model.exampleClient {
            Section {
                ExampleClientPicker()
                let example = APIExample.message(base: model.apiBase, token: client.token)
                HStack(alignment: .top) {
                    Text(example).font(.callout.monospaced()).textSelection(.enabled)
                    Spacer()
                    CopyButton(text: example)
                }
            } header: {
                Text("发消息")
            } footer: {
                Text("加上 \"to\" 字段可以指定收件人，不写就发给默认收件人。").note()
            }
        }

        Section {
            LabeledContent("允许运行的脚本", value: runnable)
        } header: {
            Text("运行脚本")
        } footer: {
            Text("上面的每个客户端都能随时运行这些脚本。每个脚本在自己的页面上单独打开“允许外部接口触发”，那里也有调用的例子。").note()
        }

        Section {
            LabeledContent("Webhook 地址") {
                HStack {
                    TokenText(token: "\(model.apiBase)/hook/\(model.webhookToken)")
                    Button("换一个") { model.regenerateWebhookToken() }
                }
            }
        } header: {
            Text("Webhook")
        } footer: {
            Text("给不能自定义请求头的应用用，内容可以是纯文本、JSON 或表单，只会发给默认收件人。只有这一个，不分客户端，历史里写的是 Webhook。知道这个地址的人就能给你发消息，请不要公开。").note()
        }
    }
}

/// 太长的从中间省掉，旁边能拷贝。
private struct TokenText: View {
    let token: String

    var body: some View {
        Text(token).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        CopyButton(text: token)
    }
}

/// 有几个客户端时，选例子里用谁的令牌。只有一个就不用选。
struct ExampleClientPicker: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let clients = model.apiClients, clients.count > 1 {
            Picker("给谁用", selection: Binding(get: { model.exampleClient?.id ?? "" }, set: { model.exampleClientID = $0 })) {
                ForEach(clients) { Text($0.name).tag($0.id) }
            }
            .accessibilityIdentifier("client.example")
        }
    }
}

/// 正在起名字的，nil 是新加一个。
private struct NamedClient: Identifiable {
    let id = UUID()
    let client: APIClient?
}

private struct ClientSheet: View {
    let client: APIClient?

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var problem: String?
    @State private var isSaving = false

    init(client: APIClient?) {
        self.client = client
        _name = State(initialValue: client?.name ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("名字", text: $name, prompt: Text("例如 Home Assistant")).accessibilityIdentifier("client.name")
                } footer: {
                    Text(client == nil ? "添加后会有自己的令牌，拷到那个设备上就能用。" : "只改名字，令牌不变。以前的历史里还是原来的名字。").note()
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(client == nil ? "添加" : "保存", action: save).keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || isSaving)
                    .accessibilityIdentifier("client.save")
            }
            .padding()
        }
        .frame(width: 440, height: 190)
    }

    private func save() {
        isSaving = true
        Task {
            problem = await model.saveClient(client, named: name)
            isSaving = false
            if problem == nil { dismiss() }
        }
    }
}
