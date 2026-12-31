import AgentCore
import Foundation
import Security

/// 这一份 app 的身份。系统按签名认 app，临时签名每编译一次都不一样，授权也就跟着失效。
enum AppIdentity {
    static let bundleID = Bundle.main.bundleIdentifier ?? "io.github.feong.BubbleShell"

    /// 签名里的代码指纹，取不到就用版本号代替。
    static let build: String = codeHash() ?? version

    /// 从哪里打开的。
    static let location = AppLocation(of: Bundle.main.bundleURL)

    /// 给 AI 看的写脚本说明，编译时从 docs 打包进来，和这一版对得上。
    static func guide() throws -> AgentGuide {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return try AgentGuide(version: version, folder: Bundle.main.resourceURL ?? Bundle.main.bundleURL)
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] ?? "")-\(info?["CFBundleVersion"] ?? "")"
    }

    private static func codeHash() -> String? {
        var running: SecCode?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let code = running else { return nil }
        var onDisk: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &onDisk) == errSecSuccess, let file = onDisk else { return nil }
        var copied: CFDictionary?
        guard SecCodeCopySigningInformation(file, [], &copied) == errSecSuccess,
              let details = copied as? [String: Any],
              let hash = details[kSecCodeInfoUnique as String] as? Data
        else { return nil }
        return hash.map { String(format: "%02x", $0) }.joined()
    }
}

/// 自动测试用的开关，只有同时换了数据目录才生效。
struct TestOverrides {
    /// 换一个消息库，用来模拟没有权限的情况。
    var messagesDatabase: String?
    /// 假装是某个系统版本，例如 27.3。
    var systemVersion: (major: Int, minor: Int)?

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard environment["BUBBLESHELL_HOME"] != nil else { return }
        messagesDatabase = environment["BUBBLESHELL_TEST_DATABASE"]
        let numbers = (environment["BUBBLESHELL_TEST_MACOS"] ?? "").split(separator: ".").compactMap { Int($0) }
        if numbers.count == 2 { systemVersion = (numbers[0], numbers[1]) }
    }
}
