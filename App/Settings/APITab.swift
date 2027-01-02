import AgentCore
import SwiftUI

struct APITab: View {
    @EnvironmentObject private var model: AppModel

    private var api: Binding<APISettings> { $model.settings.api }

    private var curlExample: String { APIExample.message(base: model.apiBase, token: model.apiToken) }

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
        .onAppear { if model.settings.api.isEnabled { model.loadTokens() } }
    }

    @ViewBuilder private var tokens: some View {
        Section {
            tokenRow("令牌", model.apiToken) { model.regenerateAPIToken() }
            HStack(alignment: .top) {
                Text(curlExample).font(.callout.monospaced()).textSelection(.enabled)
                Spacer()
                CopyButton(text: curlExample)
            }
        } header: {
            Text("发消息")
        } footer: {
            Text("加上 \"to\" 字段可以指定收件人，不写就发给默认收件人。").note()
        }

        Section {
            LabeledContent("允许运行的脚本", value: runnable)
        } header: {
            Text("运行脚本")
        } footer: {
            Text("用的是上面那个令牌，拿到它的人随时能运行这些脚本。每个脚本在自己的页面上单独打开“允许外部接口触发”，那里也有调用的例子。").note()
        }

        Section {
            tokenRow("Webhook 地址", "\(model.apiBase)/hook/\(model.webhookToken)") { model.regenerateWebhookToken() }
        } header: {
            Text("Webhook")
        } footer: {
            Text("给不能自定义请求头的应用用，内容可以是纯文本、JSON 或表单，只会发给默认收件人。知道这个地址的人就能给你发消息，请不要公开。").note()
        }
    }

    private func tokenRow(_ title: String, _ value: String, regenerate: @escaping () -> Void) -> some View {
        LabeledContent(title) {
            HStack {
                Text(value).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                CopyButton(text: value)
                Button("换一个", action: regenerate)
            }
        }
    }
}
