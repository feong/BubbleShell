import Foundation
@testable import AgentCore

/// 只存在内存里的"信息"数据库。
actor FakeMessageSource: MessageSource {
    var messages: [IncomingMessage] = []
    var latest: Int64 = 0
    var statusAfterSend: OutgoingStatus = .sent
    /// 每条消息上点表情的动作，键是编号。
    private var tapbacks: [String: [Tapback]] = [:]
    private var tapped: [String] = []

    func latestRowID() async throws -> Int64 { latest }

    func incomingMessages(after rowID: Int64, limit: Int) async throws -> MessageBatch {
        let new = messages.filter { $0.rowID > rowID }.prefix(limit)
        defer { tapped = [] }
        return MessageBatch(messages: Array(new), cursor: new.last?.rowID ?? rowID, tapped: tapped)
    }

    func tapbacks(on guids: [String]) async throws -> [String: [Tapback]] { tapbacks.filter { guids.contains($0.key) } }
    func tappedMessages(since date: Date) async throws -> [String] { Array(tapbacks.keys) }
    func conversation(with handle: String, since date: Date) async throws -> [StoredMessage] { [] }

    func add(_ tapback: Tapback, on guid: String) {
        tapbacks[guid, default: []].append(tapback)
        tapped.append(guid)
    }

    /// 拿正文当编号，测试里好指明点赞点在哪条上。
    func outgoingRecord(after rowID: Int64, recipient: String, text: String) async throws -> OutgoingRecord {
        OutgoingRecord(status: statusAfterSend, guid: text)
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

    /// 写一个脚本。command 是它声明的命令，另外谁能用它，还要在设置里 allow。
    func add(_ name: String, _ text: String = "#!/bin/bash\n", command: String? = nil, permissions: Int = 0o644) throws {
        let url = paths.scriptsDirectory.appendingPathComponent(name)
        let content = command.map { CommandTable.declare(["@command \($0)"], in: text, fileExtension: url.pathExtension) } ?? text
        try Data(content.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    }

    func receive(_ text: String, from contact: Contact = Harness.owner, now: Date = Date()) async {
        await core.messages.handle(Self.message(text, from: contact.handle, date: now), now: now)
    }

    /// 在正文是 target 的那条消息上点 👍 或 👎。
    func tap(_ thumb: String, on target: String, from contact: Contact = Harness.owner, date: Date = Date()) async {
        await core.messages.handle(Self.message(thumb, from: contact.handle, date: date, tapped: target))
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
        date: Date = Date(), isGroup: Bool = false, rowID: Int64 = 1, tapped: String? = nil
    ) -> IncomingMessage {
        IncomingMessage(
            rowID: rowID, guid: UUID().uuidString, text: text, senderHandle: sender, service: service,
            date: date, chatGUID: "any;-;\(sender)", isGroup: isGroup, tapped: tapped
        )
    }
}

extension AppSettings {
    /// 打开一个脚本的收 iMessage，让这些人能用。
    mutating func allow(_ people: [Contact], _ script: String) {
        self[script: script].message = MessageTrigger(allowed: Set(people.map(\.id)))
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
