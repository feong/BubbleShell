import Foundation
@testable import AgentCore

/// 只存在内存里的"信息"数据库。
actor FakeMessageSource: MessageSource {
    var messages: [IncomingMessage] = []
    var latest: Int64 = 0
    var statusAfterSend: OutgoingStatus = .sent

    func latestRowID() async throws -> Int64 { latest }

    func incomingMessages(after rowID: Int64, limit: Int) async throws -> MessageBatch {
        let new = messages.filter { $0.rowID > rowID }.prefix(limit)
        return MessageBatch(messages: Array(new), cursor: new.last?.rowID ?? rowID)
    }

    func outgoingStatus(after rowID: Int64, recipient: String, text: String) async throws -> OutgoingStatus {
        statusAfterSend
    }

    func setLatest(_ value: Int64) { latest = value }
    func setStatus(_ status: OutgoingStatus) { statusAfterSend = status }
    func add(_ message: IncomingMessage) {
        messages.append(message)
        latest = max(latest, message.rowID)
    }
}

actor FakeSender: MessageSending {
    private(set) var sent: [OutgoingMessage] = []
    private var error: SendError?

    func fail(with error: SendError?) { self.error = error }

    func send(_ message: OutgoingMessage) async throws {
        if let error { throw error }
        sent.append(message)
    }

    var texts: [String] { sent.map(\.text) }
}

actor FakeRunner: ProcessRunning {
    private(set) var requests: [ProcessRequest] = []
    private var result = ProcessResult(exitCode: 0, output: "ok")
    private var gate: AsyncStream<Void>?

    func setResult(_ result: ProcessResult) { self.result = result }

    /// 之后的运行都停在半路，直到返回的 continuation 放行。
    func hold() -> AsyncStream<Void>.Continuation {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        gate = stream
        return continuation
    }

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        // 查 PATH 的那一次不算脚本运行。
        if request.arguments.last?.contains("BUBBLESHELL_PATH") == true {
            return ProcessResult(exitCode: 0, output: "欢迎\nBUBBLESHELL_PATH=/custom/bin:/usr/bin\n")
        }
        requests.append(request)
        if let gate { for await _ in gate { break } }
        return Task.isCancelled ? ProcessResult(exitCode: 15, output: "", ending: .cancelled) : result
    }
}

actor FakeLLM: LLMClient {
    private(set) var received: [[ChatTurn]] = []

    func answer(system: String, turns: [ChatTurn]) async throws -> String {
        received.append(turns)
        return "回答：\(turns.last?.text ?? "")"
    }
}

/// 搭好一整套，用假的收发件，默认也用假的命令执行。
struct Harness {
    let source = FakeMessageSource()
    let sender = FakeSender()
    let runner = FakeRunner()
    let llm = FakeLLM()
    let secrets = InMemorySecretStore()
    let core: BubbleCore
    let paths: AppPaths

    static let owner = Contact(name: "我", handle: "+8613800138000", isOwner: true)
    static let friend = Contact(name: "小明", handle: "xiaoming@example.com")

    /// 打开了收消息，白名单里有我和小明。
    static var settings: AppSettings {
        var settings = AppSettings()
        settings.messaging.isReceiving = true
        settings.contacts = [owner, friend]
        settings.llm.isEnabled = true
        settings.llm.model = "test"
        return settings
    }

    init(settings: AppSettings = Harness.settings, usesRealProcesses: Bool = false) throws {
        // 套接字的路径不能太长，所以不用系统给的临时目录。
        paths = AppPaths(root: URL(fileURLWithPath: "/tmp/bs-\(UUID().uuidString.prefix(8))", isDirectory: true))
        try paths.prepare()
        let llm = self.llm
        core = BubbleCore(settings: settings, dependencies: .init(
            paths: paths, runner: usesRealProcesses ? SystemProcessRunner() : runner, source: source, sender: sender,
            historyFile: nil, confirmationTimeout: 0.2, secrets: secrets, makeLLM: { _ in llm }
        ))
    }

    func cleanUp() { try? FileManager.default.removeItem(at: paths.root) }

    /// 写一个脚本，并让我能用指令名触发它。
    func add(_ name: String, _ text: String = "#!/bin/bash\n", permissions: Int = 0o644) throws {
        let url = paths.scriptsDirectory.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    }

    func receive(_ text: String, from contact: Contact = Harness.owner, now: Date = Date()) async {
        await core.messages.handle(Self.message(text, from: contact.handle, date: now), now: now)
    }

    /// 等到有问题在等回答，要发到 iPhone 的也已经发了。
    func nextQuestion(after id: Int = 0) async throws -> Question {
        for _ in 0..<500 {
            if let question = await core.questions.questions.last, question.id > id {
                if question.handle == nil { return question }
                if await sender.texts.contains(where: { $0.contains("#\(question.id)，") }) { return question }
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw ReasonError("一直没有等到提问")
    }

    static func message(
        _ text: String, from sender: String = owner.handle, service: String = "iMessage",
        date: Date = Date(), isGroup: Bool = false, rowID: Int64 = 1
    ) -> IncomingMessage {
        IncomingMessage(
            rowID: rowID, guid: UUID().uuidString, text: text, senderHandle: sender, service: service,
            date: date, chatGUID: "any;-;\(sender)", isGroup: isGroup
        )
    }
}

extension AppSettings {
    /// 让这些人能用指令名触发一个脚本。
    mutating func allow(_ people: [Contact], _ script: String, words: [String], kind: MessageTrigger.Kind = .command) {
        self[script: script].message = MessageTrigger(kind: kind, words: words, allowed: Set(people.map(\.id)))
    }
}

/// 最多等 10 秒，直到条件成立。
func waitUntil(_ isTrue: () async -> Bool) async throws {
    for _ in 0..<1000 {
        if await isTrue() { return }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    throw ReasonError("等了很久条件也没有成立")
}
