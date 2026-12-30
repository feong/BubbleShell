import Foundation

public struct OutgoingMessage: Equatable, Sendable {
    /// 规范化后的手机号或邮箱。
    public var recipient: String
    /// 已有会话的标识。有它就在原会话里回复，没有就按地址发。
    public var chatGUID: String?
    public var text: String

    public init(recipient: String, chatGUID: String? = nil, text: String) {
        self.recipient = recipient
        self.chatGUID = chatGUID
        self.text = text
    }
}

public protocol MessageSending: Sendable {
    /// 把消息交给"信息"。返回只表示"信息"接受了，不表示对方收到。
    func send(_ message: OutgoingMessage) async throws
}

public enum SendError: LocalizedError, Equatable {
    case notAuthorized
    case noAccount
    case timedOut
    case scriptFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notAuthorized:
            return "没有控制“信息”的权限。请在 系统设置 > 隐私与安全性 > 自动化 里打开 BubbleShell 下的“信息”。"
        case .noAccount:
            return "这台 Mac 的“信息”里没有启用 iMessage 账号。"
        case .timedOut:
            return "“信息”没有响应。"
        case .scriptFailed(let detail):
            return "“信息”拒绝了发送：\(detail)"
        }
    }
}

/// 通过系统自带的 osascript 让"信息"发送。
///
/// 正文写进一个只有当前用户能读的临时文件，脚本从文件读，收件人作为参数传入。
/// 没有任何外来文字会被拼进脚本里，所以消息内容不可能变成脚本来执行。
public struct AppleScriptMessageSender: MessageSending {
    private let runner: ProcessRunning
    private let outgoingDirectory: URL
    private let timeout: TimeInterval

    public init(runner: ProcessRunning, outgoingDirectory: URL, timeout: TimeInterval = 30) {
        self.runner = runner
        self.outgoingDirectory = outgoingDirectory
        self.timeout = timeout
    }

    static let sendScript = """
    on run argv
        set bodyFile to POSIX file (item 1 of argv)
        set targetKind to item 2 of argv
        set targetID to item 3 of argv
        set bodyText to read bodyFile as «class utf8»
        tell application "Messages"
            if targetKind is "chat" then
                send bodyText to chat id targetID
            else
                set imessageAccounts to (every account whose service type is iMessage and enabled is true)
                if (count of imessageAccounts) is 0 then error "NO_IMESSAGE_ACCOUNT" number 9001
                send bodyText to participant targetID of (item 1 of imessageAccounts)
            end if
        end tell
    end run
    """

    static let accountsScript = """
    tell application "Messages"
        set imessageAccounts to (every account whose service type is iMessage and enabled is true)
        return (count of imessageAccounts) as text
    end tell
    """

    public func send(_ message: OutgoingMessage) async throws {
        let file = outgoingDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        guard FileManager.default.createFile(
            atPath: file.path,
            contents: Data(message.text.utf8),
            attributes: [.posixPermissions: 0o600]
        ) else { throw SendError.scriptFailed("写不了临时文件") }
        defer { try? FileManager.default.removeItem(at: file) }

        if let chat = message.chatGUID {
            do {
                try await run(Self.sendScript, [file.path, "chat", chat])
                return
            } catch SendError.scriptFailed {
                // 会话在"信息"里找不到时（删过会话，或系统换了标识写法），改为按地址发。
            }
        }
        try await run(Self.sendScript, [file.path, "address", message.recipient])
    }

    /// 检查有没有控制"信息"的权限。第一次调用会弹出系统的授权窗口。
    /// 返回启用的 iMessage 账号数。
    public func checkAccess() async throws -> Int {
        let output = try await run(Self.accountsScript, [], timeout: 120)
        return Int(output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    @discardableResult
    private func run(_ script: String, _ arguments: [String], timeout: TimeInterval? = nil) async throws -> String {
        let result = try await runner.run(ProcessRequest(
            executable: URL(fileURLWithPath: "/usr/bin/osascript"),
            arguments: ["-e", script] + arguments,
            timeout: timeout ?? self.timeout
        ))
        if result.ending == .timedOut { throw SendError.timedOut }
        guard result.exitCode == 0 else { throw Self.error(from: result.output) }
        return result.output
    }

    static func error(from output: String) -> SendError {
        // -1743：用户没有允许控制"信息"。
        if output.contains("-1743") { return .notAuthorized }
        if output.contains("NO_IMESSAGE_ACCOUNT") { return .noAccount }
        if output.contains("-1712") { return .timedOut }
        return .scriptFailed(output.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
