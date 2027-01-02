import AgentCore
import SwiftUI
import UniformTypeIdentifiers

/// 左边是全部脚本，右边是选中的那个。
struct ScriptsPage: View {
    @EnvironmentObject private var model: AppModel
    @State private var isImporting = false
    @State private var search = ""

    private var words: [Substring] { search.split(whereSeparator: \.isWhitespace) }

    private func isOn(_ script: ScriptInfo) -> Bool { model.settings[script: script.fileName].isEnabled }

    private var found: [ScriptInfo] {
        let words = self.words
        return model.scripts.filter { script in
            words.allSatisfy { script.fileName.localizedCaseInsensitiveContains($0) || script.summary.localizedCaseInsensitiveContains($0) }
        }
    }

    /// 平常只列开着的。选中的那个刚关掉时先留着，换到别的脚本再收起来，点错了能马上开回来。
    private var shown: [ScriptInfo] {
        model.showsAllScripts ? model.scripts : model.scripts.filter { isOn($0) || $0.fileName == model.selectedScript }
    }

    private var selected: ScriptInfo? { model.scripts.first { $0.fileName == model.selectedScript } }

    var body: some View {
        // 不用 HSplitView：换一个脚本它就重新分一次宽度，列表会忽宽忽窄，窗口小的时候两边还会被切掉。
        HStack(spacing: 0) {
            list.frame(width: 240).frame(maxHeight: .infinity)
            Divider().ignoresSafeArea(edges: .top)
            Group {
                if let selected {
                    ScriptDetail(script: selected).id(selected.id)
                } else {
                    ContentUnavailableView("选一个脚本", systemImage: "scroll", description: Text("在这里运行、编辑，设定什么时候运行，看它的历史。"))
                }
            }
            .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar {
            Menu("新建", systemImage: "plus") {
                Button("新建脚本…") { model.askForNewScript(.plain) }
                Button("新建画卡片的脚本…") { model.askForNewScript(.card) }
                Menu("自带的脚本") {
                    ForEach(LibraryScript.Group.allCases) { group in
                        Section(group.title) {
                            ForEach(LibraryScript.all(in: group)) { item in
                                Button(item.name) { if model.add(item) { model.showScript(item.fileName) } }
                            }
                        }
                    }
                }
                Divider()
                Button("添加已有的文件…") { isImporting = true }
                Button("打开脚本文件夹") { model.openScriptsFolder() }
            } primaryAction: {
                model.askForNewScript(.plain)
            }
            .help("新建或添加脚本")
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.item], allowsMultipleSelection: true) {
            model.importScripts($0)
        }
        .onAppear {
            model.refreshScripts()
            if selected == nil { model.selectedScript = (model.scripts.first(where: isOn) ?? model.scripts.first)?.fileName }
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                TextField("搜索", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("scripts.search")
                Picker("显示哪些", selection: $model.showsAllScripts) {
                    Text("仅开启").tag(false)
                    Text("全部").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fillsWidth()
                .accessibilityIdentifier("scripts.filter")
            }
            .padding(10)
            List(selection: $model.selectedScript) {
                if words.isEmpty {
                    rows(shown)
                    if shown.count < model.scripts.count { others }
                } else {
                    // 搜索时两种都找，没开启的另放一组。
                    rows(found.filter(isOn))
                    let off = found.filter { !isOn($0) }
                    if !off.isEmpty { Section("没开启的") { rows(off) } }
                }
            }
            .overlay {
                if model.scripts.isEmpty {
                    VStack(spacing: 8) {
                        Text("还没有脚本").foregroundStyle(.secondary)
                        Button("新建脚本…") { model.askForNewScript(.plain) }
                    }
                } else if !words.isEmpty, found.isEmpty {
                    Text("没有符合的脚本").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func rows(_ scripts: [ScriptInfo]) -> some View {
        ForEach(scripts) { ScriptRow(script: $0).tag($0.fileName) }
    }

    /// 写在最下面，免得以为脚本丢了。
    private var others: some View {
        VStack(spacing: 3) {
            Text("还有 \(model.scripts.count - shown.count) 个没开启").foregroundStyle(.secondary)
            Button("显示全部") { model.showsAllScripts = true }.buttonStyle(.link)
        }
        .font(.callout)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .listRowSeparator(.hidden)
        .selectionDisabled()
    }
}

private struct ScriptRow: View {
    let script: ScriptInfo

    @EnvironmentObject private var model: AppModel

    private var settings: ScriptSettings { model.settings[script: script.fileName] }
    private var missing: Int { model.settings.missingSettings(of: script).count }

    /// 收 iMessage 但是没有哪条消息能运行它，或者有命令归了别的脚本。
    private var conflict: String? {
        guard settings.isEnabled else { return nil }
        if let old = settings.oldReport { return old == .always ? "定时成功时不再发结果" : "定时失败时会发消息" }
        guard let message = settings.message else { return nil }
        if !message.oldKeywords.isEmpty { return "不再认关键词，要改用命令" }
        guard !message.allowed.isEmpty else { return nil }
        let table = model.commandTable
        if let word = script.words.first(where: { table.occupant(of: $0, besides: script.fileName) != nil }) { return "命令“\(word)”重复了" }
        return script.takesAnything && table.fallbackOccupant(besides: script.fileName) != nil ? "已经有脚本接其他所有消息了" : nil
    }

    /// 什么时候运行：定时、消息、外部接口、面板，都没有就是手动。
    private var subtitle: String {
        guard settings.isEnabled else { return "已关掉" }
        if missing > 0 { return "还有 \(missing) 项设置没填" }
        if let conflict { return conflict }
        var parts = settings.schedules.filter { !$0.isPaused }.prefix(1).map(\.spec.brief)
        if let booking = model.upcoming.bookings[script.fileName] { parts.append("约了 \(time(booking.date))") }
        if settings.message != nil {
            if let word = script.words.first { parts.append("命令“\(word)”") } else if script.takesAnything { parts.append("其他所有消息") }
        }
        if settings.allowsAPI { parts.append("外部接口") }
        if let card = model.shownCards.first(where: { $0.id == script.fileName }) {
            parts.append("面板")
            if let interval = card.card?.refresh { parts.append("每 \(ScheduleParser.describe(seconds: Int(interval)))") }
        }
        return parts.isEmpty ? "手动运行" : parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(script.fileName).lineLimit(1).truncationMode(.middle)
                    if model.unsavedScripts.contains(script.fileName) {
                        Circle().fill(.secondary).frame(width: 6, height: 6).help("有没保存的修改")
                    }
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .opacity(settings.isEnabled ? 1 : 0.6)
            Spacer(minLength: 4)
            if missing > 0, settings.isEnabled {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).help("还有设置没填")
            } else if let conflict {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(conflict)
            } else if let outcome = model.latestRuns[script.fileName]?.outcome { OutcomeIcon(outcome: outcome) }
        }
        .padding(.vertical, 3)
        .contextMenu {
            Button("运行") { model.run(script.fileName, arguments: []) }
            Button("编辑") { model.editScript(script.fileName) }
            Button("改名…") { model.scriptSheet = .rename(script) }
            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([script.url]) }
            Divider()
            Button("移到废纸篓", role: .destructive) { model.scriptToDelete = script }
        }
    }
}

struct OutcomeIcon: View {
    let outcome: RunRecord.Outcome

    var body: some View {
        switch outcome {
        case .running: ProgressView().controlSize(.mini).help("正在运行")
        case .waiting: Image(systemName: "questionmark.circle.fill").foregroundStyle(.blue).help("在等回答")
        case .success: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("成功")
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).help("失败")
        case .stopped: Image(systemName: "minus.circle").foregroundStyle(.secondary).help("没有跑完")
        }
    }
}

private extension View {
    /// macOS 26 的分段按钮默认只有字那么宽，和上面的搜索框对不齐。
    @ViewBuilder func fillsWidth() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) { buttonSizing(.flexible) } else { self }
        #else
        self
        #endif
    }
}
