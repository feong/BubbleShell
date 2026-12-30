import AgentCore
import SwiftUI

/// 以前收发过的消息、执行过的命令和结果，重启后还在。
struct HistoryPage: View {
    private static let pageSize = 100

    @EnvironmentObject private var model: AppModel
    @State private var category = HistoryCategory.all
    @State private var search = ""
    @State private var entries: [HistoryEntry] = []
    @State private var hasMore = false
    @State private var hasLoaded = false
    @State private var selection: HistoryEntry.ID?
    @State private var isConfirmingClear = false

    /// 这几样里任何一样变了就重新读。
    private struct Query: Equatable {
        var category: HistoryCategory
        var search: String
        var revision: Int
    }

    private var selected: HistoryEntry? { entries.first { $0.id == selection } }

    var body: some View {
        HSplitView {
            list.frame(minWidth: 280, idealWidth: 360, maxWidth: 460, maxHeight: .infinity)
            detail.frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
        }
        .searchable(text: $search, prompt: "搜索消息、命令和结果")
        .toolbar {
            Picker("类型", selection: $category) {
                ForEach(HistoryCategory.allCases) { Text($0.title).tag($0) }
            }
            Button("清空", systemImage: "trash") { isConfirmingClear = true }
                .help("清空全部历史")
        }
        .confirmationDialog("清空全部历史？", isPresented: $isConfirmingClear) {
            Button("清空", role: .destructive) {
                Task { await model.history.clear() }
            }
        } message: {
            Text("消息、命令和结果的记录都会删除，不能恢复。定时任务和设置不受影响。")
        }
        .task(id: Query(category: category, search: search, revision: model.historyRevision)) {
            // 打字时等停下来再查，刚打开这一页时马上查。
            if hasLoaded { try? await Task.sleep(nanoseconds: 150_000_000) }
            guard !Task.isCancelled else { return }
            await reload()
        }
    }

    private var list: some View {
        List(selection: $selection) {
            ForEach(entries) { entry in
                HistoryRow(entry: entry)
                    .contextMenu {
                        Button("复制内容") { copyToClipboard(entry.text) }
                        if let detail = entry.detail { Button("复制结果") { copyToClipboard(detail) } }
                        Divider()
                        Button("删除这一条", role: .destructive) {
                            Task { await model.history.delete(entry.id) }
                        }
                    }
            }
            if hasMore {
                Button("显示更早的") { Task { await loadMore() } }
                    .frame(maxWidth: .infinity)
            }
        }
        .overlay {
            if hasLoaded, entries.isEmpty {
                Text(search.isEmpty && category == .all ? "还没有历史。" : "没有符合条件的历史。").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let entry = selected {
            HistoryDetail(entry: entry)
        } else {
            Text("选一条查看完整内容").foregroundStyle(.secondary)
        }
    }

    /// 有新记录时，已经翻出来的旧记录不收回去。
    private func reload() async {
        let wanted = max(Self.pageSize, entries.count)
        let loaded = await model.history.entries(in: category, matching: search, limit: wanted + 1)
        entries = Array(loaded.prefix(wanted))
        hasMore = loaded.count > wanted
        hasLoaded = true
    }

    private func loadMore() async {
        guard let last = entries.last else { return }
        let loaded = await model.history.entries(in: category, matching: search, before: last.id, limit: Self.pageSize + 1)
        entries += loaded.prefix(Self.pageSize)
        hasMore = loaded.count > Self.pageSize
    }
}

private struct HistoryRow: View {
    let entry: HistoryEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: entry.kind.icon)
                .foregroundStyle(entry.outcome == .failed || entry.kind == .error ? Color.red : Color.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.text).lineLimit(2)
                HStack(spacing: 6) {
                    Text(entry.date, format: .dateTime.month().day().hour().minute())
                    if let peer = entry.peer { Text(peer).lineLimit(1) }
                    if let state = entry.outcome.title { Text(state) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct HistoryDetail: View {
    let entry: HistoryEntry

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label(entry.kind.title, systemImage: entry.kind.icon).font(.headline)
                    if let state = entry.outcome.title { Text(state).foregroundStyle(.secondary) }
                    Spacer()
                }
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
                block("内容", entry.text)
                if let detail = entry.detail, !detail.isEmpty { block("结果", detail) }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var subtitle: String {
        var parts = [entry.date.formatted(date: .long, time: .standard)]
        if let peer = entry.peer { parts.append(peer) }
        if let duration = entry.duration { parts.append("用时 " + String(format: "%.1f", duration) + " 秒") }
        return parts.joined(separator: " · ")
    }

    private func block(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Button("复制") { copyToClipboard(text) }.controlSize(.small)
            }
            Text(text)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

private extension HistoryEntry.Kind {
    var icon: String {
        switch self {
        case .received: return "arrow.down.left.circle"
        case .sent: return "arrow.up.right.circle"
        case .command: return "terminal"
        case .script: return "scroll"
        case .schedule: return "calendar.badge.clock"
        case .ai: return "sparkles"
        case .api: return "network"
        case .blocked: return "hand.raised"
        case .error: return "exclamationmark.triangle"
        case .info: return "info.circle"
        }
    }
}

private extension HistoryEntry.Outcome {
    var title: String? {
        switch self {
        case .noted: return nil
        case .running: return "运行中"
        case .success: return "成功"
        case .failed: return "失败"
        case .stopped: return "已停止"
        }
    }
}
