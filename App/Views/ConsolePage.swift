import AgentCore
import SwiftUI

/// 不用手机，直接在这台 Mac 上发指令，写法和 iMessage 里一样。
struct ConsolePage: View {
    @EnvironmentObject private var model: AppModel
    @State private var input = ""
    @FocusState private var isFocused: Bool

    private static let shortcuts: [(title: String, command: String)] = [
        ("状态", "/status"), ("进程", "/top"), ("app", "/apps"), ("网络", "/ip"), ("帮助", "/help")
    ]

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if model.console.isEmpty {
                            Text("在下面输入指令，写法和手机上一样，例如 /sh df -h。打开大模型后，直接输入问题也可以。结果只显示在这里，不会发消息。")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(model.console) { line in
                            ConsoleBubble(line: line).id(line.id)
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: model.console) { _, lines in
                    if let last = lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                RunningJobs()
                HStack {
                    ForEach(Self.shortcuts, id: \.command) { shortcut in
                        Button(shortcut.title) { model.submitConsole(shortcut.command) }
                    }
                    Spacer()
                    Button("清空") { model.clearConsole() }.disabled(model.console.isEmpty)
                }
                .controlSize(.small)
                HStack {
                    TextField("指令或问题", text: $input)
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospaced())
                        .focused($isFocused)
                        .onSubmit(submit)
                    Button("执行", action: submit)
                        .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding()
        }
        .onAppear { isFocused = true }
    }

    private func submit() {
        model.submitConsole(input)
        input = ""
        isFocused = true
    }
}

private struct ConsoleBubble: View {
    let line: AppModel.ConsoleLine

    var body: some View {
        HStack {
            if line.isInput { Spacer(minLength: 60) }
            Text(line.text)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    line.isInput ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 12)
                )
            if !line.isInput { Spacer(minLength: 60) }
        }
        .contextMenu { Button("复制") { copyToClipboard(line.text) } }
    }
}
