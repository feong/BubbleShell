import Foundation

public struct ActivityEntry: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case received, sent, command, schedule, api, blocked, error, info

        public var title: String {
            switch self {
            case .received: return "收到"
            case .sent: return "发出"
            case .command: return "执行"
            case .schedule: return "定时"
            case .api: return "接口"
            case .blocked: return "拦截"
            case .error: return "错误"
            case .info: return "信息"
            }
        }
    }

    public var id: UUID
    public var date: Date
    public var kind: Kind
    public var peer: String?
    public var message: String

    public init(id: UUID = UUID(), date: Date = Date(), kind: Kind, peer: String? = nil, message: String) {
        self.id = id
        self.date = date
        self.kind = kind
        self.peer = peer
        self.message = message
    }
}

/// 记录谁在什么时候让这台 Mac 做了什么。内存里留最近 500 条，文件超过 2 MB 就轮换一次。
public actor ActivityLog {
    private let file: URL?
    private let maxFileBytes: Int
    private var entries: [ActivityEntry] = []
    private var observer: (@Sendable (ActivityEntry) -> Void)?
    private let encoder: JSONEncoder

    public init(file: URL?, maxFileBytes: Int = 2_000_000) {
        self.file = file
        self.maxFileBytes = maxFileBytes
        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
    }

    public func setObserver(_ observer: (@Sendable (ActivityEntry) -> Void)?) {
        self.observer = observer
    }

    public func recent() -> [ActivityEntry] { entries }

    public func record(_ kind: ActivityEntry.Kind, peer: String? = nil, _ message: String) {
        let entry = ActivityEntry(kind: kind, peer: peer, message: String(message.prefix(500)))
        entries.append(entry)
        if entries.count > 500 { entries.removeFirst(entries.count - 500) }
        append(entry)
        observer?(entry)
    }

    private func append(_ entry: ActivityEntry) {
        guard let file, var line = try? encoder.encode(entry) else { return }
        line.append(0x0A)
        let manager = FileManager.default
        let size = (try? manager.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        if size > maxFileBytes {
            let old = file.appendingPathExtension("1")
            try? manager.removeItem(at: old)
            try? manager.moveItem(at: file, to: old)
        }
        if !manager.fileExists(atPath: file.path) {
            manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }
}
