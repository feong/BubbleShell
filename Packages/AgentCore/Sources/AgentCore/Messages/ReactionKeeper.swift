import Foundation

/// 让历史里的每条消息带着现在贴在它上面的表情。
///
/// 表情以"信息"的数据库为准：哪条有变化，就把那条上的动作重新走一遍，不靠自己记的先后。
/// 所以 app 没开时点的、取消的，打开后都能补上。表情只用来显示，回答提问由 QuestionCenter 管。
actor ReactionKeeper {
    /// 对不上历史里哪一条时，等多久再放弃。发出去的消息要过一会儿才知道编号。
    private static let patience: TimeInterval = 60
    /// 历史和"信息"里的时间差多少还算同一条。发的先记历史再发，收的要等读到、等 app 打开才记。
    private static let sentRange: ClosedRange<TimeInterval> = -5...300
    private static let receivedRange: ClosedRange<TimeInterval> = -7 * 86400...5
    /// 找不到编号的消息，过了这么久就不再找。
    private static let searchPeriod: TimeInterval = 600

    private let source: MessageSource
    private let history: HistoryStore
    private var settings: AppSettings
    /// 有变化、还没处理的消息，和到什么时候放弃。
    private var waiting: [String: Date] = [:]
    private var hasCaughtUp = false
    private var nextTry = Date.distantPast

    init(source: MessageSource, history: HistoryStore, settings: AppSettings) {
        self.source = source
        self.history = history
        self.settings = settings
    }

    func update(_ settings: AppSettings) {
        // 关着收消息的时候读不到，重新打开时要补一遍。新加进白名单的人，以前的消息可能已经有表情了。
        if !settings.messaging.isReceiving || settings.contacts != self.settings.contacts { hasCaughtUp = false }
        self.settings = settings
    }

    /// 每读一次新消息就来一次，guids 是刚刚有变化的消息。
    func refresh(_ guids: [String], now: Date = Date()) async {
        for guid in guids { waiting[guid] = now.addingTimeInterval(Self.patience) }
        guard now >= nextTry, !hasCaughtUp || !waiting.isEmpty else { return }
        do {
            if !hasCaughtUp { try await catchUp(now: now) }
            try await settle(now: now)
        } catch {
            // 收消息的那边会说明读不到的原因，这里过一会儿从头再来。
            hasCaughtUp = false
            nextTry = now.addingTimeInterval(30)
        }
    }

    /// 把 app 没开着时的变化补上。
    private func catchUp(now: Date) async throws {
        hasCaughtUp = true
        try await identify(now: now)
        guard let first = await history.firstMessageDate() else { return }
        let tapped = try await source.tappedMessages(since: first)
        let reacted = await history.reacted().compactMap(\.guid)
        for guid in tapped + reacted where waiting[guid] == nil { waiting[guid] = now }
    }

    private func settle(now: Date) async throws {
        var found: [ChatMessage] = []
        var hasSearched = false
        for guid in waiting.keys {
            var message = await history.message(as: guid)
            if message == nil, !hasSearched {
                // 可能是刚发的，或者发的时候没等到确认。
                hasSearched = true
                try await identify(now: now)
                message = await history.message(as: guid)
            }
            if let message { found.append(message) }
            if message != nil || waiting[guid].map({ $0 <= now }) ?? true { waiting[guid] = nil }
        }
        try await show(on: found)
    }

    /// 只认这个对话里的两个人点的：自己，和白名单里的对方。
    private func show(on messages: [ChatMessage]) async throws {
        let wanted = messages.filter { message in settings.contacts.contains { $0.peer.id == message.peer.id } }
        guard !wanted.isEmpty else { return }
        let tapbacks = try await source.tapbacks(on: wanted.compactMap(\.guid))
        var changes: [Int64: [Reaction]] = [:]
        for message in wanted {
            // "信息"里已经删掉的消息，表情留着原来的样子。
            guard let all = message.guid.flatMap({ tapbacks[$0] }) else { continue }
            let reactions = Reaction.current(after: all.filter { tapback in
                tapback.isMine || tapback.sender.flatMap(settings.contact(for:))?.peer.id == message.peer.id
            })
            if reactions != message.reactions { changes[message.id] = reactions }
        }
        await history.setReactions(changes)
    }

    /// 给还不知道编号的消息找到"信息"里的那一条：同一个人、同一边、同样的文字，时间最近。
    private func identify(now: Date) async throws {
        let messages = await history.unidentified()
        for (peer, group) in Dictionary(grouping: messages, by: \.peer.id) {
            guard let contact = settings.contacts.first(where: { $0.peer.id == peer }), let first = group.first else { continue }
            let since = first.date.addingTimeInterval(Self.receivedRange.lowerBound)
            let known = await history.guids(since: since)
            let conversation = try await source.conversation(with: contact.handle, since: since).filter { !known.contains($0.guid) }
            var stored = Dictionary(grouping: conversation) { Key(isMine: $0.isMine, text: $0.text) }
            var found: [Int64: String] = [:]
            var lost: [Int64] = []
            for message in group {
                let isMine = message.direction == .sent || message.direction == .question
                let key = Key(isMine: isMine, text: MessageText.clean(message.text))
                let range = isMine ? Self.sentRange : Self.receivedRange
                let same = stored[key] ?? []
                let gap = { (index: Int) in same[index].date.timeIntervalSince(message.date) }
                if let nearest = same.indices.filter({ range.contains(gap($0)) }).min(by: { abs(gap($0)) < abs(gap($1)) }) {
                    found[message.id] = stored[key]?.remove(at: nearest).guid
                } else if now.timeIntervalSince(message.date) > Self.searchPeriod {
                    lost.append(message.id)
                }
            }
            await history.identify(found, lost: lost)
        }
    }

    private struct Key: Hashable {
        var isMine: Bool
        var text: String
    }
}
