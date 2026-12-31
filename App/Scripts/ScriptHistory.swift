import AgentCore
import SwiftUI

/// 这个脚本自己的历史：每次运行，还有 AI 改过的时候。
struct ScriptHistory: View {
    private static let pageSize = 20

    let script: String

    @EnvironmentObject private var model: AppModel
    @State private var items: [Item] = []
    @State private var limit = pageSize
    @State private var hasMore = false
    @State private var isConfirmingClear = false

    private struct Query: Equatable {
        var limit: Int
        var revision: Int
    }

    private enum Item: Identifiable {
        case run(RunRecord)
        case edit(ScriptEdit)

        var id: String {
            switch self {
            case .run(let run): return "r\(run.id)"
            case .edit(let edit): return "e\(edit.id)"
            }
        }

        var date: Date {
            switch self {
            case .run(let run): return run.date
            case .edit(let edit): return edit.date
            }
        }
    }

    var body: some View {
        Section {
            if items.isEmpty { Text("还没有运行过。").foregroundStyle(.secondary) }
            ForEach(items) { item in
                switch item {
                case .run(let run): RunRow(run: run)
                case .edit(let edit): EditRow(edit: edit)
                }
            }
            if hasMore { Button("显示更早的") { limit += Self.pageSize * 2 } }
        } header: {
            HStack {
                Text("历史")
                Spacer()
                if !items.isEmpty {
                    Button("清空") { isConfirmingClear = true }.buttonStyle(.link).font(.callout)
                }
            }
        }
        .confirmationDialog("清空“\(script)”的历史？", isPresented: $isConfirmingClear) {
            Button("清空", role: .destructive) { Task { await model.history.clear(runsOf: script) } }
        } message: {
            Text("它的运行记录、发过的消息，还有 AI 改之前的内容都会删掉，不能恢复。脚本和定时不受影响。")
        }
        .task(id: Query(limit: limit, revision: model.historyRevision)) {
            let loaded = await model.history.runs(of: script, limit: limit + 1)
            let runs = loaded.prefix(limit)
            hasMore = loaded.count > limit
            // 更早的运行还没列出来时，更早的修改也先不列。
            let start = hasMore ? runs.last?.date ?? .distantPast : .distantPast
            let edits = await model.history.edits(of: script).filter { $0.date >= start }
            items = (runs.map(Item.run) + edits.map(Item.edit)).sorted { $0.date > $1.date }
        }
    }
}

/// AI 改过一次，或者更新时 BubbleShell 改过。改之前的内容可以拿回来。
private struct EditRow: View {
    let edit: ScriptEdit

    @EnvironmentObject private var model: AppModel
    @State private var isOpen = false

    var body: some View {
        Disclosure(isOpen: $isOpen) {
            if edit.isNew {
                Text("这个脚本是它新建的。").foregroundStyle(.secondary)
            } else {
                HStack {
                    Text("改之前的内容还留着。换回来以后先看一眼，再保存。").foregroundStyle(.secondary)
                    Spacer()
                    Button("在编辑器里换回来") {
                        Task { if let text = await model.history.text(before: edit.id) { model.editScript(edit.script, replacingWith: text) } }
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "wand.and.stars").foregroundStyle(.purple)
                Text(edit.date, format: .dateTime.month().day().hour().minute()).monospacedDigit()
                Text(edit.summary).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
            }
        }
    }
}

private struct RunRow: View {
    let run: RunRecord

    @EnvironmentObject private var model: AppModel
    @State private var isOpen = false
    @State private var messages: [ChatMessage] = []

    var body: some View {
        Disclosure(isOpen: $isOpen) {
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
                if let duration = run.durationText { Text(duration).foregroundStyle(.secondary).monospacedDigit() }
            }
        }
    }
}

/// 运行期间来往的一条消息。
private struct MessageRow: View {
    let message: ChatMessage

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(message.direction.title) · \(message.via ?? message.peer.name)").font(.caption).foregroundStyle(.secondary)
                if !message.text.isEmpty { Text(message.text).font(.callout).textSelection(.enabled).lineLimit(12) }
                if let problem = message.problem {
                    Text("没发出去：\(problem)").font(.callout).foregroundStyle(.orange)
                }
            }
        }
    }

    private var icon: String {
        switch message.direction {
        case .received, .answer, .unanswered: return "arrow.down.left"
        case .sent, .question: return "arrow.up.right"
        case .muted: return "moon"
        }
    }
}
