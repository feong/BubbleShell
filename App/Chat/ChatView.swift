import AgentCore
import SwiftUI

/// 和一个人的对话：收到的在左，发出的在右，脚本的运行在中间。
struct ChatView: View {
    private static let pageSize = 60
    private static let bottom = "bottom"

    let person: ChatPage.Person
    /// 不为空时，只列出正文里有它的。
    let search: String

    private struct Query: Equatable {
        var search: String
        var limit: Int
        var revision: Int
    }

    private struct Line: Identifiable {
        var entry: ChatEntry
        /// 隔了一阵才有的，上面写一行时间。
        var showsTime: Bool
        var id: String { entry.id }
    }

    @EnvironmentObject private var model: AppModel
    @State private var entries: [ChatEntry]?
    @State private var limit = pageSize
    /// 最后一条的下沿离可见区域顶部多远。
    @State private var end: CGFloat = 0
    @State private var isConfirmingClear = false

    private var lines: [Line] {
        var last = Date.distantPast
        return shown.map { entry in
            defer { last = max(last, entry.date) }
            let isNewDay = !Calendar.current.isDate(entry.date, inSameDayAs: last)
            return Line(entry: entry, showsTime: isNewDay && entry.date > last || entry.date.timeIntervalSince(last) > 900)
        }
    }

    /// 点赞已经贴在那条提问的角上，就不用再写一行。后来取消了或者换成别的，回答还是那个回答，照旧写出来。
    private var shown: [ChatEntry] {
        var questions: [ChatMessage] = []
        return (entries ?? []).filter { entry in
            guard case .message(let message) = entry else { return true }
            if message.direction == .question { questions.append(message) }
            guard message.via == ChatMessage.tapped, message.problem == nil else { return true }
            let tap = Reaction(emoji: message.text, isMine: false)
            let question = questions.last { message.direction == .answer ? $0.run == message.run : $0.reactions.contains(tap) }
            return question?.reactions.contains(tap) != true
        }
    }

    private var hasMore: Bool {
        (entries ?? []).filter { if case .message = $0 { return true } else { return false } }.count >= limit
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let entries, entries.isEmpty {
                ContentUnavailableView(
                    "还没有消息", systemImage: "bubble.left.and.bubble.right",
                    description: Text("\(person.name)发来命令，或者脚本给\(person.name)发消息以后，都会列在这里。")
                )
                .frame(maxHeight: .infinity)
            } else {
                messages
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .confirmationDialog("清空和\(person.name)的对话？", isPresented: $isConfirmingClear) {
            Button("清空", role: .destructive) { Task { await model.history.clear(chatWith: person.id) } }
        } message: {
            Text("只删 BubbleShell 里记的消息，不能恢复。脚本的运行记录还在，“信息”里的也不受影响。")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(person.name).font(.headline).lineLimit(1)
            Text(person.address ?? "已经不在白名单里").font(.callout).foregroundStyle(.secondary).lineLimit(1).textSelection(.enabled)
            Spacer(minLength: 0)
            Menu("更多", systemImage: "ellipsis.circle") {
                Button("清空这个对话…") { isConfirmingClear = true }.disabled(entries?.isEmpty ?? true)
            }
            .labelStyle(.iconOnly)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 20)
        .frame(height: 40)
    }

    private var messages: some View {
        GeometryReader { area in
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 6) {
                        if hasMore {
                            Button("显示更早的") { showMore(scroll) }.buttonStyle(.link).padding(.bottom, 4)
                        }
                        ForEach(lines) { line in
                            if line.showsTime {
                                Text(line.entry.date.headerText).font(.caption).foregroundStyle(.secondary).padding(.top, 10).padding(.bottom, 2)
                            }
                            switch line.entry {
                            case .message(let message): MessageView(message: message)
                            case .run(let run): RunCard(run: run)
                            }
                        }
                        Color.clear.frame(height: 12).id(Self.bottom).background(GeometryReader { end in
                            Color.clear.preference(key: BottomKey.self, value: end.frame(in: .named(Self.bottom)).minY)
                        })
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .frame(minHeight: area.size.height, alignment: .top)
                }
                .coordinateSpace(.named(Self.bottom))
                .defaultScrollAnchor(.bottom)
                .onPreferenceChange(BottomKey.self) { end = $0 }
                .onChange(of: area.size) { old, _ in
                    // 改窗口大小时，本来在最下面的还在最下面。
                    if isAtBottom(of: old.height) { scrollToEnd(scroll) }
                }
                .task(id: Query(search: search, limit: limit, revision: model.historyRevision)) {
                    let isFollowing = isAtBottom(of: area.size.height) || entries == nil
                    let new = await model.history.chat(with: person.id, containing: search, limit: limit)
                    guard new != entries else { return }
                    entries = new
                    // 正在看以前的消息时，来了新的也不打断。
                    if isFollowing { scrollToEnd(scroll) }
                }
            }
        }
    }

    private func isAtBottom(of height: CGFloat) -> Bool { end < height + 40 }

    /// 等新的内容排好了再滚。
    private func scrollToEnd(_ scroll: ScrollViewProxy) { DispatchQueue.main.async { scroll.scrollTo(Self.bottom, anchor: .bottom) } }

    /// 多取一些旧的，原来最上面的那条留在原处。
    private func showMore(_ scroll: ScrollViewProxy) {
        let first = lines.first?.id
        Task {
            entries = await model.history.chat(with: person.id, containing: search, limit: limit + Self.pageSize)
            limit += Self.pageSize
            if let first { DispatchQueue.main.async { scroll.scrollTo(first, anchor: .top) } }
        }
    }
}

private struct BottomKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

// MARK: 一条消息

private struct MessageView: View {
    static let blue = Color(red: 0.04, green: 0.45, blue: 0.94)
    private static let maximumLines = 24

    let message: ChatMessage

    @State private var isOpen = false

    private var isMine: Bool { message.direction != .received && message.direction != .answer }
    private var isMuted: Bool { message.direction == .muted }
    private var hasFailed: Bool { isMine && message.problem != nil }
    private var isLong: Bool { message.text.count > 1000 || message.text.split(separator: "\n").count > Self.maximumLines }

    var body: some View {
        if message.direction == .unanswered {
            remark(message.direction.title)
        } else if message.via == ChatMessage.tapped {
            remark(message.direction == .answer ? "点赞回答：\(message.text)" : "点赞 \(message.text)" + (message.problem.map { "：\($0)" } ?? ""))
        } else if message.direction == .answer, message.via != nil {
            remark("在 Mac 上回答：\(message.text)")
        } else {
            VStack(alignment: isMine ? .trailing : .leading, spacing: 3) {
                HStack(spacing: 6) {
                    bubble
                    if hasFailed { Image(systemName: "exclamationmark.circle").foregroundStyle(.red).font(.title3) }
                }
                if !caption.isEmpty {
                    HStack(spacing: 4) {
                        if isMuted { Image(systemName: "moon.fill").foregroundStyle(.indigo) }
                        Text(caption).multilineTextAlignment(isMine ? .trailing : .leading)
                    }
                    .font(.caption)
                    .foregroundStyle(hasFailed ? .red : .secondary)
                    .padding(.horizontal, 6)
                }
            }
            .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
            .padding(isMine ? .leading : .trailing, 60)
            .padding(.top, message.reactions.isEmpty ? 0 : ReactionBadges.height)
            .accessibilityElement(children: .combine)
        }
    }

    /// 不是谁发的，是中间发生的事。
    private func remark(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(3).frame(maxWidth: .infinity)
    }

    private var bubble: some View {
        let corner: CGFloat = 16, tail: CGFloat = 5
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: corner, bottomLeadingRadius: isMine ? corner : tail, bottomTrailingRadius: isMine ? tail : corner, topTrailingRadius: corner
        )
        return AtMost(width: 480) {
            VStack(alignment: .leading, spacing: 6) {
                Text(message.text)
                    .lineLimit(isLong && !isOpen ? Self.maximumLines : nil)
                    .textSelection(.enabled)
                if isLong {
                    Button(isOpen ? "收起" : "显示全部") { isOpen.toggle() }.buttonStyle(.plain).font(.callout).underline()
                }
            }
            .foregroundStyle(isMuted ? AnyShapeStyle(.secondary) : isMine ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(isMuted ? Color.secondary.opacity(0.08) : isMine ? Self.blue : Color.secondary.opacity(0.18), in: shape)
            .overlay { if isMuted { shape.strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [4, 3])) } }
            .overlay(alignment: isMine ? .topLeading : .topTrailing) {
                if !message.reactions.isEmpty { ReactionBadges(message: message, isOnLeft: isMine) }
            }
        }
    }

    /// 气泡下面的小字：从哪里来的，为什么没发或没处理。
    private var caption: String {
        var parts = [message.via].compactMap { $0 }
        if isMuted || message.direction == .question { parts.append(message.direction.title) }
        if let problem = message.problem { parts.append(isMine ? "没发出去：\(problem)" : problem) }
        return parts.joined(separator: " · ")
    }
}

// MARK: 贴在角上的表情

/// 和"信息"里一样：右边的气泡贴在左上角，左边的气泡贴在右上角，压着角，大半在外面。对方点的是灰底，自己点的是蓝底。
private struct ReactionBadges: View {
    private static let size: CGFloat = 27
    /// 圆心离气泡的角多远：往里 2，往上 8。
    private static let inset = CGSize(width: size / 2 - 2, height: size / 2 + 8)
    /// 上面要多留出来的地方。
    static let height: CGFloat = 18

    let message: ChatMessage
    let isOnLeft: Bool

    @Environment(\.colorScheme) private var scheme

    private struct Badge: Identifiable {
        var id: Int
        var reaction: Reaction
    }

    var body: some View {
        // 先点的在角上，后面的往气泡里面排。
        let badges = message.reactions.enumerated().map { Badge(id: $0.offset, reaction: $0.element) }
        HStack(spacing: -3) {
            ForEach(isOnLeft ? badges : badges.reversed()) { badge in
                view(of: badge.reaction, hasTail: badge.id == 0).zIndex(Double(-badge.id))
            }
        }
        .fixedSize()
        .offset(x: isOnLeft ? -Self.inset.width : Self.inset.width, y: -Self.inset.height)
    }

    private func view(of reaction: Reaction, hasTail: Bool) -> some View {
        let shape = BadgeShape(tail: hasTail ? (isOnLeft ? -1 : 1) : 0)
        let title = "\(reaction.isMine ? "这台 Mac" : message.peer.name)：\(reaction.emoji ?? "贴纸")"
        return Group {
            if let emoji = reaction.emoji {
                Text(emoji).font(.system(size: 14))
            } else {
                Image(systemName: "face.smiling").font(.system(size: 14)).foregroundStyle(reaction.isMine ? .white : .secondary)
            }
        }
        .frame(width: Self.size, height: Self.size)
        .background(reaction.isMine ? MessageView.blue : Color(white: scheme == .dark ? 0.27 : 0.9), in: shape)
        // 底色和气泡一样时，靠这一圈分开。
        .background { shape.stroke(Color(nsColor: .textBackgroundColor), lineWidth: 2) }
        .help(title)
        .accessibilityElement()
        .accessibilityLabel(title)
    }
}

/// 一个圆，外侧下方带两个越来越小的圆点，指向外面。tail 是朝哪边：-1 朝左，1 朝右，0 没有。
private struct BadgeShape: Shape {
    var tail: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path(ellipseIn: rect)
        guard tail != 0 else { return path }
        for (x, y, size) in [(9, 12, 8), (14.5, 19, 4)] as [(CGFloat, CGFloat, CGFloat)] {
            path.addEllipse(in: CGRect(x: rect.midX + x * tail - size / 2, y: rect.midY + y - size / 2, width: size, height: size))
        }
        return path
    }
}

/// 里面的内容需要多宽就多宽，但不超过 width。
private struct AtMost: Layout {
    var width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(limited(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }

    private func limited(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: min(proposal.width ?? width, width), height: proposal.height)
    }
}

// MARK: 脚本运行了一次

private struct RunCard: View {
    let run: RunRecord

    @EnvironmentObject private var model: AppModel
    @State private var isOpen = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: isOpen ? 12 : 15)
        VStack(alignment: .leading, spacing: 8) {
            Button { isOpen.toggle() } label: { title }
                .buttonStyle(.plain)
                .accessibilityValue(isOpen ? "已展开" : "已收起")
            if isOpen { details }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: isOpen ? 460 : nil)
        .background(Color.secondary.opacity(0.07), in: shape)
        .overlay { shape.strokeBorder(.separator) }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity)
    }

    private var title: some View {
        HStack(spacing: 8) {
            Image(systemName: "scroll").foregroundStyle(.secondary)
            Text(run.script).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            Text(run.origin.title).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                OutcomeIcon(outcome: run.outcome)
                Text(run.outcome.title)
            }
            if let duration = run.durationText { Text(duration).foregroundStyle(.secondary).monospacedDigit() }
            if isOpen { Spacer(minLength: 0) }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isOpen ? 90 : 0))
        }
        .font(.callout)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var details: some View {
        OutputText(text: run.output.flatMap { $0.isEmpty ? nil : $0 } ?? (run.outcome.isFinished ? "没有输出。" : "还没有结果。"))
        HStack {
            if !run.arguments.isEmpty {
                Text("参数：\(run.arguments)").foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
            }
            Spacer(minLength: 0)
            if model.scripts.contains(where: { $0.fileName == run.script }) {
                Button("打开脚本") { model.showScript(run.script) }.buttonStyle(.link)
            }
        }
        .font(.caption)
        .padding(.bottom, 4)
    }
}
