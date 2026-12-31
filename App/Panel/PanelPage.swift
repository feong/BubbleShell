import AgentCore
import SwiftUI

struct PanelPage: View {
    @EnvironmentObject private var model: AppModel
    @State private var isShowingHidden = false

    var body: some View {
        ScrollView {
            if !model.cardsWithOldIntervals.isEmpty { oldIntervals }
            if model.shownCards.isEmpty {
                empty
            } else {
                PanelLayout {
                    ForEach(model.shownCards) { card in
                        PanelCardView(card: card).cardWidth(card.card?.width ?? 1)
                    }
                }
                .padding(16)
            }
        }
        .toolbar {
            if !model.hiddenCards.isEmpty {
                Button { isShowingHidden = true } label: { Label("查看隐藏的面板", systemImage: "eye.slash").labelStyle(.titleAndIcon) }
                    .accessibilityIdentifier("panel.hidden")
                    .popover(isPresented: $isShowingHidden, arrowEdge: .bottom) { HiddenCards() }
            }
            Button("全部刷新", systemImage: "arrow.clockwise") { model.refreshPanel() }
                .disabled(model.shownCards.isEmpty)
        }
        .onAppear {
            model.refreshScripts()
            model.isPanelShown = true
        }
        .onDisappear { model.isPanelShown = false }
    }

    /// 0.5.0 里在这里选过间隔的，说一次现在按什么来。
    private var oldIntervals: some View {
        Warning("\(model.cardsWithOldIntervals.map { "“\($0)”" }.joined())以前在这里选过多久刷新一次。现在都由脚本决定：输出里写了 refresh 就按它刷新，没写就等脚本自己运行。") {
            Button("知道了") { model.forgetOldIntervals() }
        }
        .padding([.horizontal, .top], 16)
    }

    private var empty: some View {
        ContentUnavailableView {
            Label(model.hiddenCards.isEmpty ? "面板还是空的" : "卡片都隐藏了", systemImage: "square.grid.2x2")
        } description: {
            Text("脚本运行后输出一段 JSON，就会自己变成这里的一张卡片。" + (model.hiddenCards.isEmpty ? "先放几个现成的看看。" : ""))
        } actions: {
            if model.hiddenCards.isEmpty {
                HStack {
                    ForEach(LibraryScript.all(in: .panel).prefix(3)) { item in
                        Button(item.name) { model.showCard(of: item) }
                    }
                }
                Button("新建画卡片的脚本…") { model.askForNewScript(.card) }.buttonStyle(.link)
            }
        }
        .padding(.top, 80)
    }
}

/// 隐藏起来的卡片，可以放回来，还在原来的位置上。
private struct HiddenCards: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("隐藏的面板").font(.headline).padding(.bottom, 6)
            ForEach(model.hiddenCards) { card in
                HStack(spacing: 10) {
                    Image(systemName: card.card?.icon ?? "rectangle")
                        .foregroundStyle(card.card?.color?.color ?? .accentColor)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(card.card?.title ?? card.item.script).lineLimit(1)
                        Text(card.item.script).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 12)
                    Button("放回来") { withAnimation { model.settings.setHidden(card.item.script, false) } }
                }
                .padding(.vertical, 7)
            }
            Text("隐藏的不刷新，脚本照常运行。放回来还在原来的位置。").note().padding(.top, 6)
        }
        .padding(16)
        .frame(width: 330)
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
                Group {
                    Button("隐藏", systemImage: "eye.slash", action: hide).help("隐藏，以后能从右上角放回来")
                    Button("刷新", systemImage: "arrow.clockwise") { model.refreshCard(script) }.help("现在刷新")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(height: 16)
    }

    private func hide() { withAnimation { model.settings.setHidden(script, true) } }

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
        Divider()
        Button("打开脚本") { model.showScript(script) }
        Button("编辑脚本") { model.editScript(script) }
        Divider()
        Button("隐藏") { hide() }
    }
}
