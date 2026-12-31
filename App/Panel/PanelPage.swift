import AgentCore
import SwiftUI

struct PanelPage: View {
    @EnvironmentObject private var model: AppModel

    private var available: [ScriptInfo] { model.scripts.filter { !model.settings.isOnPanel($0.fileName) } }

    var body: some View {
        ScrollView {
            if model.panelCards.isEmpty {
                empty
            } else {
                PanelLayout {
                    ForEach(model.panelCards) { card in
                        PanelCardView(card: card).cardWidth(card.card?.width ?? 1)
                    }
                }
                .padding(16)
            }
        }
        .toolbar {
            Button("全部刷新", systemImage: "arrow.clockwise") { model.refreshPanel() }
                .disabled(model.panelCards.isEmpty)
            Menu("添加", systemImage: "plus") { choices }
                .help("把脚本放到面板上")
        }
        .onAppear {
            model.refreshScripts()
            model.isPanelShown = true
        }
        .onDisappear { model.isPanelShown = false }
    }

    @ViewBuilder private var choices: some View {
        ForEach(available) { script in
            Button(script.fileName) { model.settings.setOnPanel(script.fileName, true) }
        }
        if !available.isEmpty { Divider() }
        Menu("自带的卡片") {
            ForEach(LibraryScript.all(in: .panel)) { item in
                Button(item.name) { model.add(item, toPanel: true) }
            }
        }
        Button("新建画卡片的脚本…") { model.askForNewScript(.card) }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("面板还是空的", systemImage: "square.grid.2x2")
        } description: {
            Text("脚本输出一段 JSON，这里就画成卡片。先放几个现成的看看。")
        } actions: {
            HStack {
                ForEach(LibraryScript.all(in: .panel).prefix(3)) { item in
                    Button(item.name) { model.add(item, toPanel: true) }
                }
            }
            Button("新建画卡片的脚本…") { model.askForNewScript(.card) }.buttonStyle(.link)
        }
        .padding(.top, 80)
    }
}

private struct PanelCardView: View {
    let card: PanelCard

    @EnvironmentObject private var model: AppModel
    @State private var isHovering = false

    private var script: String { card.item.script }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardHeader(title: script, card: card.card)
            if let content = card.card {
                CardContent(card: content).equatable()
            } else if card.problem == nil {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 60)
            }
            if let problem = card.problem { failure(problem) }
            Spacer(minLength: 0)
            footer
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.separator) }
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onHover { isHovering = $0 }
        .contextMenu { menu }
        .draggable(script)
        .dropDestination(for: String.self) { names, _ in
            guard let name = names.first else { return false }
            return model.moveCard(name, to: script)
        }
    }

    private func failure(_ problem: String) -> some View {
        Label {
            Text(problem).lineLimit(4).textSelection(.enabled)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .font(.callout)
        .foregroundStyle(.orange)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(problem)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Text(script).lineLimit(1).truncationMode(.middle)
            if let date = card.updatedAt {
                Text("·")
                // 每隔一会儿自己更新"几分钟前"。
                TimelineView(.periodic(from: .now, by: 20)) { context in Text(age(of: date, at: context.date)) }
            }
            if let warnings = card.card?.warnings, !warnings.isEmpty {
                Image(systemName: "info.circle").help(warnings.joined(separator: "\n"))
            }
            Spacer(minLength: 0)
            if card.isRunning {
                ProgressView().controlSize(.mini)
            } else if isHovering {
                Button("刷新", systemImage: "arrow.clockwise") { model.refreshCard(script) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(height: 16)
    }

    private func age(of date: Date, at now: Date) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return "刚刚更新"
        case ..<3600: return "\(seconds / 60) 分钟前"
        case ..<86400: return "\(seconds / 3600) 小时前"
        default: return "\(seconds / 86400) 天前"
        }
    }

    @ViewBuilder private var menu: some View {
        Button("刷新") { model.refreshCard(script) }
        RefreshPicker(script: script)
        Divider()
        Button("打开脚本") { model.showScript(script) }
        Button("编辑脚本") { model.editScript(script) }
        Divider()
        Button("从面板移除") { model.settings.setOnPanel(script, false) }
    }
}

/// 选多久刷新一次。默认跟随脚本，选了固定的以这里为准。
struct RefreshPicker: View {
    let script: String

    @EnvironmentObject private var model: AppModel

    private static let choices: [(seconds: Int, title: String)] = [
        (5, "5 秒"), (15, "15 秒"), (60, "1 分钟"), (300, "5 分钟"), (900, "15 分钟"), (3600, "1 小时"), (0, "只手动刷新")
    ]

    var body: some View {
        Picker("刷新间隔", selection: model.interval(of: script)) {
            Text("跟随脚本").tag(Int?.none)
            ForEach(Self.choices, id: \.seconds) { Text($0.title).tag(Int?.some($0.seconds)) }
        }
    }
}
