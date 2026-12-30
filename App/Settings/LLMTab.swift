import AgentCore
import SwiftUI

struct LLMTab: View {
    @EnvironmentObject private var model: AppModel
    @State private var key = ""
    @State private var result = ""
    @State private var isTesting = false

    private var llm: Binding<LLMSettings> { $model.settings.llm }

    var body: some View {
        Form {
            Section {
                Toggle("使用大模型", isOn: llm.isEnabled)
                if model.settings.llm.isEnabled, model.settings.messaging.isReceiving, model.settings.scripts[LibraryScript.chat.fileName] != nil {
                    Toggle(isOn: $model.settings[script: LibraryScript.chat.fileName].isEnabled) {
                        Text("用 iMessage 和它聊天")
                        Text("没有别的脚本接的消息，都由自带的“\(LibraryScript.chat.name)”脚本交给它回答。")
                    }
                }
            } footer: {
                Text("脚本用 bubble ai 就能问它。密钥只存在钥匙串里，脚本拿不到。脚本交给它的内容会发到下面填的服务。").note()
            }

            Section("服务") {
                Picker("接口类型", selection: providerBinding) {
                    ForEach(LLMProvider.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                TextField("接口地址", text: llm.baseURL)
                TextField("模型名", text: llm.model, prompt: Text("按服务商文档填写"))
                HStack {
                    SecureField("API 密钥", text: $key, prompt: Text(model.hasLLMKey ? "已保存，输入新的可替换" : "本地模型可以不填"))
                    Button("保存密钥") {
                        model.setLLMKey(key)
                        key = ""
                    }
                    .disabled(key.isEmpty)
                    if model.hasLLMKey { Button("删除密钥") { model.setLLMKey("") } }
                }
            }

            Section("默认怎么回答") {
                TextField("对它的要求", text: llm.systemPrompt, axis: .vertical).lineLimit(2...6)
                Stepper("聊天时记得最近 \(model.settings.llm.historyTurns) 轮", value: llm.historyTurns, in: 0...50)
                TextField("最多等待（秒）", value: llm.timeoutSeconds, format: .number.grouping(.never))
                if model.settings.llm.provider == .anthropic {
                    TextField("回答长度上限（token）", value: llm.maxTokens, format: .number.grouping(.never))
                }
            }

            Section {
                HStack {
                    Button("测试连接", action: test).disabled(isTesting)
                    if isTesting { ProgressView().controlSize(.small) }
                    Text(result).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
    }

    /// 换接口类型时，如果地址还是默认的，就跟着换。
    private var providerBinding: Binding<LLMProvider> {
        Binding(
            get: { model.settings.llm.provider },
            set: { new in
                var changed = model.settings.llm
                if changed.baseURL == changed.provider.defaultBaseURL || changed.baseURL.isEmpty { changed.baseURL = new.defaultBaseURL }
                changed.provider = new
                model.settings.llm = changed
            }
        )
    }

    private func test() {
        isTesting = true
        result = ""
        Task {
            result = await model.testLLM()
            isTesting = false
        }
    }
}
