import Foundation

/// 脚本设置项里的密钥。全部放在钥匙串的一个条目里：app 没有签名，每次更新后系统会按条目问一次能不能读，一个条目就只问一次。
///
/// 读钥匙串时系统可能弹窗，会一直等到用户回答，所以在主线程和 actor 里都要经过 perform。
public final class ScriptVault: @unchecked Sendable {
    private struct Contents: Codable, Equatable {
        var shared: [String: String] = [:]
        var scripts: [String: [String: String]] = [:]
    }

    /// 太短的不遮，免得把普通的数字和词也换掉。
    static let minimumMaskedLength = 6
    static let mask = "••••••"

    private let store: SecretStoring
    private let queue = DispatchQueue(label: "io.github.feong.BubbleShell.vault")
    private let lock = NSLock()
    private var contents: Contents?
    /// 读过、用过的密钥，遮的时候用。单独一把锁，等系统弹窗时也不会卡住。
    private let maskLock = NSLock()
    private var masked: Set<String> = []

    public init(store: SecretStoring) { self.store = store }

    /// 排着队在后台做，不占别人的线程。
    public func perform<Value: Sendable>(_ work: @escaping @Sendable (ScriptVault) throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work(self) }) }
        }
    }

    /// 先读一次。更新以后第一次读会弹窗，趁用户刚打开 app 时弹，好过半夜定时运行时弹。
    public func warmUp() { _ = try? access { try load() } }

    /// 要用的几个密钥。钥匙串读不出来时抛出原因，没有的就不在结果里。script 为 nil 时是共用的。
    func values(_ wanted: [(name: String, script: String?)]) throws -> [String: String] {
        guard !wanted.isEmpty else { return [:] }
        let contents = try access { try load() }
        var values: [String: String] = [:]
        for item in wanted { values[item.name] = item.script.map { contents.scripts[$0]?[item.name] } ?? contents.shared[item.name] }
        return values
    }

    public func set(_ value: String?, _ name: String, of script: String?) throws {
        try change { contents in
            if let script { contents.scripts[script, default: [:]][name] = value } else { contents.shared[name] = value }
        }
    }

    public func rename(_ script: String, to name: String) throws {
        try change { $0.scripts[name] = $0.scripts.removeValue(forKey: script) }
    }

    public func forget(_ script: String) throws { try change { $0.scripts[script] = nil } }

    /// 共用的改了名字。
    public func renameShared(_ name: String, to new: String) throws {
        try change { $0.shared[new] = $0.shared.removeValue(forKey: name) }
    }

    /// 把密钥换成几个点。只认原样出现的，脚本变过样子的认不出来。
    public func mask(_ text: String) -> String {
        maskLock.lock()
        let secrets = masked.sorted { $0.count > $1.count }
        maskLock.unlock()
        return secrets.reduce(text) { $0.replacingOccurrences(of: $1, with: Self.mask) }
    }

    private func access<Value>(_ body: () throws -> Value) rethrows -> Value {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func load() throws -> Contents {
        if let contents { return contents }
        guard let text = store.secret(for: .scriptSecrets) else {
            // 有但读不出来时不能当成空的，不然下次存的时候会把原来的全盖掉。
            guard !store.hasSecret(for: .scriptSecrets) else {
                throw ReasonError("读不出钥匙串里的密钥。再试一次，在系统弹窗里输入这台 Mac 的登录密码，选“始终允许”。")
            }
            return remember(Contents())
        }
        guard let contents = try? JSONDecoder().decode(Contents.self, from: Data(text.utf8)) else {
            throw ReasonError("钥匙串里存的密钥读不懂，可能是更新版本的 BubbleShell 存的。")
        }
        return remember(contents)
    }

    private func change(_ body: (inout Contents) -> Void) throws {
        try access {
            let old = try load()
            var new = old
            body(&new)
            new.scripts = new.scripts.filter { !$0.value.isEmpty }
            guard new != old else { return }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let text = new == Contents() ? nil : String(decoding: try encoder.encode(new), as: UTF8.self)
            try store.setSecret(text, for: .scriptSecrets)
            _ = remember(new)
        }
    }

    private func remember(_ contents: Contents) -> Contents {
        self.contents = contents
        let all = Array(contents.shared.values) + contents.scripts.values.flatMap(\.values)
        maskLock.lock()
        // 换掉的旧密钥也继续遮，正在运行的脚本手里可能还是旧的。
        masked.formUnion(all.filter { $0.count >= Self.minimumMaskedLength })
        maskLock.unlock()
        return contents
    }
}
