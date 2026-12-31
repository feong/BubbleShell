import AgentCore
import SwiftUI

/// 左边是每个人，右边是和他的对话。只用来看，发消息靠脚本。
struct ChatPage: View {
    struct Person: Identifiable, Equatable {
        var id: String
        var name: String
        /// nil 表示已经不在白名单里。
        var address: String?
        var latest: ChatMessage?
    }

    private struct Query: Equatable {
        var search: String
        var revision: Int
    }

    @EnvironmentObject private var model: AppModel
    @Environment(\.openSettings) private var openSettings
    @State private var latest: [ChatMessage] = []
    /// 正文里有搜索内容的，每个人最近的一条。
    @State private var found: [ChatMessage] = []
    @State private var search = ""

    private var words: String { search.trimmingCharacters(in: .whitespaces) }

    /// 白名单里的每个人，加上以前聊过、现在不在白名单里的。最近有消息的在前。
    private var people: [Person] {
        let messages = Dictionary(latest.compactMap { message in message.peer.id.map { ($0, message) } }, uniquingKeysWith: { first, _ in first })
        let known = model.settings.contacts.map {
            Person(id: $0.id.uuidString, name: $0.name, address: $0.handle, latest: messages[$0.id.uuidString])
        }
        let ids = Set(known.map(\.id))
        let others = latest.compactMap { message -> Person? in
            guard let id = message.peer.id, !ids.contains(id) else { return nil }
            return Person(id: id, name: message.peer.name, latest: message)
        }
        let all = known + others
        return all.filter { $0.latest != nil }.sorted { ($0.latest?.id ?? 0) > ($1.latest?.id ?? 0) } + all.filter { $0.latest == nil }
    }

    /// 搜的是这个人，还是他说过的话。
    private func isNamed(_ person: Person) -> Bool {
        [person.name, person.address ?? ""].contains { $0.localizedCaseInsensitiveContains(words) }
    }

    private var shown: [Person] {
        guard !words.isEmpty else { return people }
        return people.compactMap { person in
            if isNamed(person) { return person }
            guard let message = found.first(where: { $0.peer.id == person.id }) else { return nil }
            var person = person
            person.latest = message
            return person
        }
    }

    var body: some View {
        Group {
            if people.isEmpty {
                ContentUnavailableView {
                    Label("还没有对话", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text("把你的 iPhone 加进白名单，它和脚本来往的消息就会列在这里。")
                } actions: {
                    Button("打开 iMessage 设置") {
                        model.settingsTab = .messaging
                        openSettings()
                    }
                }
            } else {
                HSplitView {
                    list.frame(minWidth: 200, idealWidth: 240, maxWidth: 280, maxHeight: .infinity)
                    Group {
                        if let person = shown.first(where: { $0.id == model.selectedChat }) {
                            ChatView(person: person, search: isNamed(person) ? "" : words).id(person.id)
                        } else {
                            ContentUnavailableView("选一个人", systemImage: "bubble.left.and.bubble.right")
                        }
                    }
                    .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
                }
            }
        }
        .task(id: Query(search: words, revision: model.historyRevision)) {
            latest = await model.history.latestMessages()
            found = words.isEmpty ? [] : await model.history.latestMessages(containing: words)
            if !shown.contains(where: { $0.id == model.selectedChat }) { model.selectedChat = shown.first?.id }
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            TextField("搜索", text: $search)
                .textFieldStyle(.roundedBorder)
                .padding(10)
            List(selection: $model.selectedChat) {
                ForEach(shown) { PersonRow(person: $0).tag($0.id) }
            }
            .overlay {
                if shown.isEmpty { Text("没有找到").foregroundStyle(.secondary) }
            }
        }
    }
}

private struct PersonRow: View {
    let person: ChatPage.Person

    var body: some View {
        HStack(spacing: 10) {
            Avatar(id: person.id, name: person.name)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(person.name).lineLimit(1)
                    Spacer(minLength: 4)
                    if let date = person.latest?.date { Text(date.shortText).font(.caption).foregroundStyle(.secondary) }
                }
                Text(preview).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }

    private var preview: String {
        guard let message = person.latest else { return "还没有消息" }
        let text = message.text.split(whereSeparator: \.isNewline).joined(separator: " ")
        switch message.direction {
        case .muted: return "没有发：\(text)"
        case .unanswered: return message.direction.title
        case .sent, .question: return message.problem == nil ? text : "没发出去：\(text)"
        case .received, .answer: return text
        }
    }
}

/// 一个圆，里面是称呼的第一个字。
private struct Avatar: View {
    private static let colors: [Color] = [.blue, .orange, .green, .purple, .pink, .teal]

    let id: String
    let name: String

    var body: some View {
        let number = id.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        Text(name.prefix(1))
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 32, height: 32)
            .background(Self.colors[number % Self.colors.count].gradient, in: Circle())
            .accessibilityHidden(true)
    }
}

extension Date {
    private var time: String { formatted(date: .omitted, time: .shortened) }

    /// 列表里的：今天的只写时间，更早的只写日期。
    var shortText: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(self) { return time }
        if calendar.isDateInYesterday(self) { return "昨天" }
        return formatted(.dateTime.month().day())
    }

    /// 对话中间的一行。
    var headerText: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(self) { return "今天 \(time)" }
        if calendar.isDateInYesterday(self) { return "昨天 \(time)" }
        let isThisYear = calendar.isDate(self, equalTo: Date(), toGranularity: .year)
        return "\(formatted(isThisYear ? .dateTime.month().day().weekday() : .dateTime.year().month().day())) \(time)"
    }
}
