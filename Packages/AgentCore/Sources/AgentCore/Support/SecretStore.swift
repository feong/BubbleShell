import Foundation
import Security

public enum SecretKey: String, CaseIterable, Sendable {
    case llmAPIKey = "llm-api-key"
    /// 接口的全部客户端，见 APIClients。
    case apiToken = "api-token"
    case webhookToken = "webhook-token"
    /// 脚本设置项里的全部密钥，见 ScriptVault。
    case scriptSecrets = "script-secrets"
}

public protocol SecretStoring: AnyObject, Sendable {
    func secret(for key: SecretKey) -> String?
    /// 只看有没有存过，不读内容，所以系统不会弹窗。
    func hasSecret(for key: SecretKey) -> Bool
    func setSecret(_ value: String?, for key: SecretKey) throws
}

public struct KeychainError: LocalizedError {
    public let status: OSStatus

    public var errorDescription: String? {
        let detail = SecCopyErrorMessageString(status, nil) as String? ?? "未知错误"
        return "钥匙串操作失败：\(detail)（\(status)）"
    }
}

/// 令牌和大模型密钥都存在登录钥匙串里，不写进配置文件。
///
/// 换了新版 app 后第一次读，系统会问是否允许。读过的留在内存里，每次打开 app 最多问一次。
public final class KeychainSecretStore: SecretStoring, @unchecked Sendable {
    private let service: String
    /// 同时只碰一次钥匙串。系统弹窗没人回答时会一直占着。
    private let lock = NSLock()
    /// 读过的单独锁，别的条目在等弹窗时也能马上拿到，不然接口会跟着停住。
    private let cacheLock = NSLock()
    private var cache: [SecretKey: String] = [:]

    public init(service: String) { self.service = service }

    private func cached(_ key: SecretKey) -> String? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cache[key]
    }

    private func remember(_ value: String?, for key: SecretKey) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        cache[key] = value
    }

    private func query(for key: SecretKey) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue
        ]
    }

    public func hasSecret(for key: SecretKey) -> Bool {
        var request = query(for: key)
        request[kSecReturnAttributes as String] = true
        var item: CFTypeRef?
        return SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess
    }

    public func secret(for key: SecretKey) -> String? {
        if let cached = cached(key) { return cached }
        lock.lock()
        defer { lock.unlock() }
        // 等的时候别处可能已经读到了。
        if let cached = cached(key) { return cached }
        var request = query(for: key)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return nil }
        let value = String(data: data, encoding: .utf8)
        remember(value, for: key)
        return value
    }

    public func setSecret(_ value: String?, for key: SecretKey) throws {
        lock.lock()
        defer { lock.unlock() }
        // 先删再加，不用"更新"：旧版 app 存的条目，新版去改可能被系统拦下。
        let base = query(for: key)
        let removal = SecItemDelete(base as CFDictionary)
        guard removal == errSecSuccess || removal == errSecItemNotFound else { throw KeychainError(status: removal) }
        remember(nil, for: key)
        guard let value, !value.isEmpty else { return }
        var attributes = base
        attributes[kSecValueData as String] = Data(value.utf8)
        attributes[kSecAttrLabel as String] = "BubbleShell"
        let add = SecItemAdd(attributes as CFDictionary, nil)
        guard add == errSecSuccess else { throw KeychainError(status: add) }
        remember(value, for: key)
    }
}

/// 只存在内存里，测试用。
public final class InMemorySecretStore: SecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [SecretKey: String]

    public init(_ values: [SecretKey: String] = [:]) { self.values = values }

    public func secret(for key: SecretKey) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    public func hasSecret(for key: SecretKey) -> Bool { secret(for: key) != nil }

    public func setSecret(_ value: String?, for key: SecretKey) throws {
        lock.lock()
        defer { lock.unlock() }
        values[key] = value
    }
}

public enum TokenGenerator {
    /// 32 字节随机数，写成网址里能直接用的字符。
    public static func make() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: UInt8.min...UInt8.max, using: &generator) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// 比较用时和内容无关，避免从响应时间猜出令牌。
    public static func matches(_ candidate: String, _ expected: String) -> Bool {
        let a = Array(candidate.utf8)
        let b = Array(expected.utf8)
        guard !b.isEmpty, a.count == b.count else { return false }
        var difference: UInt8 = 0
        for index in a.indices { difference |= a[index] ^ b[index] }
        return difference == 0
    }
}
