import Foundation

/// 用接口的一个客户端，例如 Home Assistant。每个有自己的令牌，历史里靠它分得出是谁。
public struct APIClient: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var token: String

    public init(id: String = UUID().uuidString, name: String, token: String = TokenGenerator.make()) {
        self.id = id
        self.name = name
        self.token = token
    }
}

/// 接口的全部客户端。名字和令牌一起放在钥匙串的一个条目里：每次更新后系统会按条目问一次能不能读，一个条目就只问一次。
///
/// 0.9.0 以前只有一个令牌，条目里存的就是它本身，照样能用，改过一次以后才换成现在的写法。
public final class APIClients: @unchecked Sendable {
    /// 以前那个令牌的名字。用它的可能不止一个设备，换成各自的令牌以后就能删掉。
    public static let originalName = "原来的令牌"
    public static let firstName = "默认"
    public static let maximumNameLength = 30

    private let store: SecretStoring
    private let lock = NSLock()

    public init(store: SecretStoring) { self.store = store }

    /// 还没有用过接口时，先建好一个。全部删光了的不算，不会自己再冒出来一个。
    public func prepare() throws -> [APIClient] {
        try access {
            if let clients = try load() { return clients }
            return try save([APIClient(name: Self.firstName)])
        }
    }

    /// 拿着这个令牌的是谁。读不出来时谁都不是。
    func client(with token: String) -> APIClient? {
        let clients = (try? access { try load() }) ?? nil
        // 每个都比一遍，不从响应时间透露对上的是第几个。
        return (clients ?? []).reduce(nil) { TokenGenerator.matches(token, $1.token) ? $1 : $0 }
    }

    /// 返回改好以后的全部。
    public func add(_ name: String) throws -> [APIClient] {
        try change { clients in clients.append(APIClient(name: try Self.check(name, among: clients))) }
    }

    public func rename(_ id: String, to name: String) throws -> [APIClient] {
        try change { clients in
            let name = try Self.check(name, among: clients.filter { $0.id != id })
            for index in clients.indices where clients[index].id == id { clients[index].name = name }
        }
    }

    /// 换一个令牌，旧的马上不能用。
    public func renew(_ id: String) throws -> [APIClient] {
        try change { clients in
            for index in clients.indices where clients[index].id == id { clients[index].token = TokenGenerator.make() }
        }
    }

    public func remove(_ id: String) throws -> [APIClient] { try change { $0.removeAll { $0.id == id } } }

    private static func check(_ name: String, among others: [APIClient]) throws -> String {
        let name = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !name.isEmpty else { throw ReasonError("还没写名字。") }
        guard name.count <= maximumNameLength else { throw ReasonError("名字太长，最多 \(maximumNameLength) 个字。") }
        guard !others.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw ReasonError("已经有叫“\(name)”的了，历史里会分不清。")
        }
        return name
    }

    private func access<Value>(_ body: () throws -> Value) rethrows -> Value {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func change(_ body: (inout [APIClient]) throws -> Void) throws -> [APIClient] {
        try access {
            let old = try load() ?? []
            var new = old
            try body(&new)
            return new == old ? old : try save(new)
        }
    }

    /// 从来没有存过是 nil。
    private func load() throws -> [APIClient]? {
        guard let text = store.secret(for: .apiToken) else {
            // 有但读不出来时不能当成没有，不然再存的时候会把别的设备手里的令牌都弄没。
            guard !store.hasSecret(for: .apiToken) else {
                throw ReasonError("读不出钥匙串里的接口令牌。请重新打开 BubbleShell，在系统弹窗里输入这台 Mac 的登录密码，选“始终允许”。")
            }
            return nil
        }
        guard text.hasPrefix("[") else { return [APIClient(id: "original", name: Self.originalName, token: text)] }
        guard let clients = try? JSONDecoder().decode([APIClient].self, from: Data(text.utf8)) else {
            throw ReasonError("钥匙串里存的接口令牌读不懂，可能是更新版本的 BubbleShell 存的。")
        }
        return clients
    }

    private func save(_ clients: [APIClient]) throws -> [APIClient] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try store.setSecret(String(decoding: try encoder.encode(clients), as: UTF8.self), for: .apiToken)
        return clients
    }
}
