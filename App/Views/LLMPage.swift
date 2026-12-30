import AgentCore
import SwiftUI

struct LLMPage: View {
    @EnvironmentObject private var model: AppModel
    @State private var key = ""
    @State private var result = ""
    @State private var isTesting = false

    private var llm: Binding<LLMConfiguration> { $model.configuration.llm }

    var body: some View {
        Form {
            Section {
                Toggle("使用大模型", isOn: llm.enabled)
                Toggle("普通消息也交给大模型", isOn: llm.answersPlainText)
            } footer: {
                Text("打开第二项后，不带斜杠的消息会直接由大模型回答。消息内容会发给下面填的服务。")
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

            Section("回答") {
                TextField("系统提示词", text: llm.systemPrompt, axis: .vertical).lineLimit(2...6)
                Stepper("带上最近 \(model.configuration.llm.historyTurns) 轮对话", value: llm.historyTurns, in: 0...50)
                TextField("最多等待（秒）", value: llm.timeoutSeconds, format: .number.grouping(.never))
                if model.configuration.llm.provider == .anthropic {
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
            get: { model.configuration.llm.provider },
            set: { new in
                var changed = model.configuration.llm
                if changed.baseURL == changed.provider.defaultBaseURL || changed.baseURL.isEmpty { changed.baseURL = new.defaultBaseURL }
                changed.provider = new
                model.configuration.llm = changed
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
