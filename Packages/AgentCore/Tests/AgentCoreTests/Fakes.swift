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

    func setResult(_ result: ProcessResult) { self.result = result }

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        requests.append(request)
        return result
    }
}

struct FakeSystem: SystemInspecting {
    func summary() async -> String { "状态正常" }
    func runningApps() async -> String { "备忘录" }
    func addresses() async -> String { "en0：192.168.1.2" }
}

actor FakeLLM: LLMClient {
    private(set) var received: [[ChatTurn]] = []

    func answer(system: String, turns: [ChatTurn]) async throws -> String {
        received.append(turns)
        return "回答：\(turns.last?.text ?? "")"
    }
}

/// 搭好一整套，用假的收发件和假的命令执行。
struct Harness {
    let source = FakeMessageSource()
    let sender = FakeSender()
    let runner = FakeRunner()
    let llm = FakeLLM()
    let scheduler = TaskScheduler(file: nil)
    let history = HistoryStore(file: nil)
    let gateway: MessageGateway
    let engine: AgentEngine
    let scripts: URL

    static let owner = "+8613800138000"

    static func configuration(permissions: Set<Permission> = Set(Permission.allCases)) -> AgentConfiguration {
        var configuration = AgentConfiguration()
        configuration.contacts = [Contact(name: "我", handle: owner, permissions: permissions)]
        return configuration
    }

    init(configuration: AgentConfiguration = Harness.configuration()) throws {
        scripts = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        gateway = MessageGateway(sender: sender, source: source, confirmationTimeout: 0.2, confirmationInterval: 0.02)
        let llm = self.llm
        engine = AgentEngine(configuration: configuration, dependencies: .init(
            source: source, gateway: gateway, runner: runner, jobs: JobManager(runner: runner),
            scripts: ScriptLibrary(directory: scripts), scheduler: scheduler, system: FakeSystem(), history: history,
            makeLLM: { _ in llm }, cursorFile: nil
        ))
    }

    static func message(
        _ text: String, from sender: String = owner, service: String = "iMessage",
        date: Date = Date(), isGroup: Bool = false, rowID: Int64 = 1
    ) -> IncomingMessage {
        IncomingMessage(
            rowID: rowID, guid: UUID().uuidString, text: text, senderHandle: sender, service: service,
            date: date, chatGUID: "any;-;\(sender)", isGroup: isGroup
        )
    }
}
