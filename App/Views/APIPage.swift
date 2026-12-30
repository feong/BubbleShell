import AgentCore
import SwiftUI

struct APIPage: View {
    @EnvironmentObject private var model: AppModel

    private var api: Binding<APIConfiguration> { $model.configuration.api }

    private var host: String {
        guard model.configuration.api.allowsLAN else { return "127.0.0.1" }
        let address = NetworkInterfaces.current().first { !$0.isLoopback && $0.addressBytes.count == 4 && $0.name.hasPrefix("en") }
        return address?.address ?? "127.0.0.1"
    }

    private var base: String { "http://\(host):\(model.configuration.api.port)" }

    private var curlExample: String {
        """
        curl -X POST \(base)/v1/messages \\
          -H 'Authorization: Bearer \(model.apiToken)' \\
          -H 'Content-Type: application/json' \\
          -d '{"text": "备份完成"}'
        """
    }

    var body: some View {
        Form {
            Section {
                Toggle("打开接口", isOn: api.enabled)
                Toggle("允许局域网里的其他设备访问", isOn: api.allowsLAN)
                TextField("端口", value: api.port, format: .number.grouping(.never))
                if case .failed(let reason) = model.serverState { Text(reason).foregroundStyle(.red) }
            } footer: {
                Text("只接受局域网里的请求。接口用的是 HTTP，令牌在局域网里没有加密，请只在信任的网络里打开。")
            }

            Section("收件人") {
                Picker("默认收件人", selection: api.defaultRecipient) {
                    Text("不设").tag("")
                    ForEach(model.configuration.contacts) { Text($0.name).tag($0.handle) }
                }
                Toggle("可以发给白名单以外的人", isOn: api.allowsAnyRecipient)
            }

            Section {
                tokenRow("令牌", model.apiToken) { model.regenerateAPIToken() }
                Text(curlExample)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                Button("复制示例") { copyToClipboard(curlExample) }
            } header: {
                Text("发消息接口")
            } footer: {
                Text("加上 \"to\" 字段可以指定收件人，不写就发给默认收件人。")
            }

            Section {
                tokenRow("Webhook 地址", "\(base)/hook/\(model.webhookToken)") { model.regenerateWebhookToken() }
            } header: {
                Text("Webhook")
            } footer: {
                Text("给不能自定义请求头的应用用，内容可以是纯文本、JSON 或表单，只会发给默认收件人。知道这个地址的人就能给你发消息，请不要公开。")
            }
        }
        .formStyle(.grouped)
        .onAppear { model.loadTokens() }
    }

    private func tokenRow(_ title: String, _ value: String, regenerate: @escaping () -> Void) -> some View {
        LabeledContent(title) {
            HStack {
                Text(value).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Button("复制") { copyToClipboard(value) }
                Button("换一个", action: regenerate)
            }
        }
    }
}
