import AgentCore
import SwiftUI

/// 这个脚本自己的运行历史。
struct ScriptHistory: View {
    private static let pageSize = 20

    let script: String

    @EnvironmentObject private var model: AppModel
    @State private var runs: [RunRecord] = []
    @State private var limit = pageSize
    @State private var hasMore = false
    @State private var isConfirmingClear = false

    private struct Query: Equatable {
        var limit: Int
        var revision: Int
    }

    var body: some View {
        Section {
            if runs.isEmpty { Text("还没有运行过。").foregroundStyle(.secondary) }
            ForEach(runs) { RunRow(run: $0) }
            if hasMore { Button("显示更早的") { limit += Self.pageSize * 2 } }
        } header: {
            HStack {
                Text("历史")
                Spacer()
                if !runs.isEmpty {
                    Button("清空") { isConfirmingClear = true }.buttonStyle(.link).font(.callout)
                }
            }
        }
        .confirmationDialog("清空“\(script)”的历史？", isPresented: $isConfirmingClear) {
            Button("清空", role: .destructive) { Task { await model.history.clear(runsOf: script) } }
        } message: {
            Text("只删它的运行记录，不能恢复。脚本和定时不受影响。")
        }
        .task(id: Query(limit: limit, revision: model.historyRevision)) {
            let loaded = await model.history.runs(of: script, limit: limit + 1)
            runs = Array(loaded.prefix(limit))
            hasMore = loaded.count > limit
        }
    }
}

private struct RunRow: View {
    let run: RunRecord

    @EnvironmentObject private var model: AppModel
    @State private var isOpen = false
    @State private var messages: [RunMessage] = []

    var body: some View {
        DisclosureGroup(isExpanded: $isOpen) {
            VStack(alignment: .leading, spacing: 8) {
                if !run.arguments.isEmpty {
                    LabeledContent("参数") { Text(run.arguments).font(.callout.monospaced()).textSelection(.enabled) }
                }
                ForEach(messages) { MessageRow(message: $0) }
                if let output = run.output, !output.isEmpty { OutputText(text: output) }
                if run.arguments.isEmpty, messages.isEmpty, (run.output ?? "").isEmpty {
                    Text("没有输出。").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .task(id: model.historyRevision) { messages = await model.history.messages(in: run.id) }
        } label: {
            HStack(spacing: 8) {
                OutcomeIcon(outcome: run.outcome)
                Text(run.date, format: .dateTime.month().day().hour().minute()).monospacedDigit()
                Text([run.origin.title, run.person].compactMap { $0 }.joined(separator: " · "))
                    .foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if run.outcome != .success { Text(run.outcome.title).foregroundStyle(.secondary) }
                if let duration = run.duration {
                    Text(Self.text(duration)).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { isOpen.toggle() }
        }
    }

    private static func text(_ duration: TimeInterval) -> String {
        let seconds = Int(duration.rounded())
        switch duration {
        case ..<10: return String(format: "%.1f 秒", duration)
        case ..<60: return "\(seconds) 秒"
        case ..<3600: return "\(seconds / 60) 分 \(seconds % 60) 秒"
        default: return "\(seconds / 3600) 小时 \(seconds % 3600 / 60) 分"
        }
    }
}

/// 运行期间来往的一条消息。
private struct MessageRow: View {
    let message: RunMessage

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(message.direction.title) · \(message.person)").font(.caption).foregroundStyle(.secondary)
                Text(message.text).font(.callout).textSelection(.enabled).lineLimit(12)
                if let problem = message.problem {
                    Text("没发出去：\(problem)").font(.callout).foregroundStyle(.orange)
                }
            }
        }
    }

    private var icon: String {
        switch message.direction {
        case .received, .answer: return "arrow.down.left"
        case .sent, .question: return "arrow.up.right"
        case .muted: return "moon"
        }
    }
}
