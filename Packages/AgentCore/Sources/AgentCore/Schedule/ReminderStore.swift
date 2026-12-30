import Foundation

/// 到时候发一条 iMessage 的提醒，由脚本里的 bubble remind 建。
public struct Reminder: Codable, Identifiable, Equatable, Sendable {
    public var id: Int
    public var handle: String
    public var text: String
    public var date: Date
}

public actor ReminderStore {
    private struct Stored: Codable {
        var nextID = 1
        var reminders: [Reminder] = []
    }

    private static let maximumCount = 200

    private let file: URL?
    private var stored = Stored()
    private var observer: (@Sendable ([Reminder]) -> Void)?

    public init(file: URL?) {
        self.file = file
        if let file, let saved = try? JSONFile.load(Stored.self, from: file) { stored = saved }
    }

    public func setObserver(_ observer: (@Sendable ([Reminder]) -> Void)?) {
        self.observer = observer
        observer?(list())
    }

    /// 按时间先后。handle 为 nil 时是全部。
    public func list(for handle: String? = nil) -> [Reminder] {
        stored.reminders.filter { handle == nil || $0.handle == handle }.sorted { $0.date < $1.date }
    }

    public func add(_ text: String, at date: Date, for handle: String) throws -> Reminder {
        guard stored.reminders.count < Self.maximumCount else { throw ReasonError("提醒最多 \(Self.maximumCount) 条，请先删掉一些。") }
        let reminder = Reminder(id: stored.nextID, handle: handle, text: text, date: date)
        stored.nextID += 1
        stored.reminders.append(reminder)
        try save()
        return reminder
    }

    @discardableResult
    public func remove(_ id: Int, for handle: String? = nil) throws -> Reminder? {
        guard let index = stored.reminders.firstIndex(where: { $0.id == id && (handle == nil || $0.handle == handle) }) else { return nil }
        let removed = stored.reminders.remove(at: index)
        try save()
        return removed
    }

    /// 取出到点的。先从文件里去掉再发，免得发到一半退出后又发一次。
    public func collectDue(now: Date = Date()) -> [Reminder] {
        let due = list().filter { $0.date <= now }
        guard !due.isEmpty else { return [] }
        stored.reminders.removeAll { $0.date <= now }
        try? save()
        return due
    }

    private func save() throws {
        observer?(list())
        if let file { try JSONFile.save(stored, to: file) }
    }
}
