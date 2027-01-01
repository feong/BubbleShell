import Foundation

/// app 自己的可执行文件兼作命令行工具。
///
/// 在脚本里它叫 bubble，能发消息、提问、问大模型；从"快捷指令"和终端调用时，只能用来运行脚本：
/// /Applications/BubbleShell.app/Contents/MacOS/BubbleShell run 脚本 参数…
/// AI 工具用 BubbleShell mcp 启动它，在标准输入输出上说 MCP。
public struct CommandLineTool: Sendable {
    public static let name = "bubble"

    static let usage = """
    在 BubbleShell 运行的脚本里：
      bubble send [--to 谁] 内容            发 iMessage，不写内容就读标准输入
      bubble ask [--to 谁] 问题 [选项…]     提问，把回答打印出来
             --number 要数字，--yesno 要 yes 或 no，--timeout 10m 等多久
      bubble confirm [--to 谁] 问题         问是或否，是就正常退出
      bubble ai [--chat] [--system 要求] 问题   问大模型，标准输入里的内容会附在后面
             --chat 记得之前聊的，--forget 重新开始
      bubble remind 时间 内容               到时候发一条提醒，例如 18:30 关火、10m 关火
             --list 列出，--cancel 编号 删除
      bubble mute [脚本] [多久]             免打扰：先不主动发消息给你，例如 mute 2小时、mute 磁盘提醒 18:30
             --list 看现在的，--check 这个脚本发给你的会被拦就正常退出
      bubble unmute [脚本]                  结束免打扰，没发的汇总成一条
      bubble commands [命令]                列出发消息的人能用的命令，或者一条命令的全部用法
      bubble next 多久 [参数…]              过多久再运行这个脚本一次，例如 next 5m、next 1m monitor
             clear 取消，也可以写 cancel

    任何地方：
      bubble run [--stdin] 脚本 [参数…]     运行脚本，输出它的结果
      bubble scripts                        列出脚本
      bubble mcp                            给 AI 工具用的 MCP 服务，由它们自己启动

    不写 --to 时，发给触发这次运行的人；定时和手动运行的发给你自己。
    run 的退出码就是脚本的退出码，\(ExternalResult.couldNotRun) 表示没能开始运行，\(ExternalResult.wasStopped) 表示运行太久或被停掉。

    """

    private static let nextUsage = "要先写过多久再运行，例如 bubble next 5m、bubble next 1小时，后面可以跟参数。取消写 bubble next clear。"

    private let paths: AppPaths
    private let environment: [String: String]
    /// app 没在运行时用来打开它。
    private let launch: @Sendable () -> Void
    private let patience: TimeInterval
    /// 只有 MCP 用到。
    private let guide: @Sendable () throws -> AgentGuide

    public init(
        paths: AppPaths, environment: [String: String] = ProcessInfo.processInfo.environment,
        patience: TimeInterval = 20, guide: @escaping @Sendable () throws -> AgentGuide = { throw ReasonError("这里没有写脚本的说明。") },
        launch: @escaping @Sendable () -> Void
    ) {
        self.paths = paths
        self.environment = environment
        self.patience = patience
        self.guide = guide
        self.launch = launch
    }

    /// 是不是在当命令行用。arguments 包括程序自己的名字；系统打开 app 时也可能带别的参数，那些不算。
    public static func handles(_ arguments: [String]) -> Bool {
        guard let program = arguments.first else { return false }
        return (program as NSString).lastPathComponent == name || ["run", "scripts", "mcp"].contains(arguments.dropFirst().first ?? "")
    }

    /// arguments 不含程序自己的名字。返回退出码。
    public func run(
        _ arguments: [String], input: FileHandle = .standardInput, output: FileHandle = .standardOutput, error: FileHandle = .standardError
    ) -> Int32 {
        do {
            var words = Arguments(Array(arguments.dropFirst()))
            let result: ExternalResult
            switch arguments.first {
            case "scripts":
                // 在脚本里时，以启动它的那个 app 的数据目录为准。
                let root = environment["BUBBLE_SOCKET"].map { URL(fileURLWithPath: $0).deletingLastPathComponent() } ?? paths.root
                let names = ScriptLibrary(directory: AppPaths(root: root).scriptsDirectory).list().map(\.fileName)
                result = ExternalResult(output: names.map { $0 + "\n" }.joined())
            case "mcp":
                MCPServer.serve(AgentTools(guide: try guide(), app: pass), input: input, output: output)
                return 0
            case "help", "--help", "-h", nil:
                result = ExternalResult(output: Self.usage)
            case let command?:
                result = try perform(command, &words, input: input)
            }
            try output.write(contentsOf: Data(result.output.utf8))
            try error.write(contentsOf: Data(result.errorOutput.utf8))
            return result.exitCode
        } catch let failure {
            try? error.write(contentsOf: Data("\(failure.localizedDescription)\n".utf8))
            return arguments.first == "run" ? ExternalResult.couldNotRun : 1
        }
    }

    private func perform(_ command: String, _ words: inout Arguments, input: FileHandle) throws -> ExternalResult {
        switch command {
        case "run":
            let readsInput = words.take(flag: "--stdin")
            guard let script = words.takeFirst() else { throw ReasonError("还没写要运行哪个脚本。\n\n\(Self.usage)") }
            let data = readsInput ? try input.readToEnd() ?? Data() : nil
            return try send(.run(script: script, arguments: words.rest, input: data))
        case "send":
            let person = try words.take(option: "--to")
            try words.finishOptions()
            let text = words.rest.isEmpty ? try Self.text(from: input) : words.rest.joined(separator: " ")
            return try send(.send(text: text, to: person))
        case "ask":
            let person = try words.take(option: "--to")
            let timeout = try Self.seconds(words.take(option: "--timeout"))
            let type: ToolRequest.AnswerType = words.take(flag: "--number") ? .number : words.take(flag: "--yesno") ? .yesNo : .text
            try words.finishOptions()
            guard let question = words.takeFirst() else { throw ReasonError("还没写要问什么。") }
            return try send(.ask(question: question, options: words.rest, type: type, to: person, timeout: timeout))
        case "confirm":
            let person = try words.take(option: "--to")
            let timeout = try Self.seconds(words.take(option: "--timeout"))
            try words.finishOptions()
            let question = words.rest.joined(separator: " ")
            guard !question.isEmpty else { throw ReasonError("还没写要问什么。") }
            var result = try send(.ask(question: question, options: [], type: .yesNo, to: person, timeout: timeout))
            // 用在 if 里，所以只看退出码，不打印。
            if result.exitCode == 0, result.output.trimmingCharacters(in: .newlines) != ScriptParameter.yes { result.exitCode = 1 }
            result.output = ""
            return result
        case "ai":
            if words.take(flag: "--forget") { return try send(.forgetChat) }
            let isChat = words.take(flag: "--chat")
            let system = try words.take(option: "--system")
            try words.finishOptions()
            let parts = [words.rest.joined(separator: " "), try Self.text(from: input)].filter { !$0.isEmpty }
            return try send(.ai(prompt: parts.joined(separator: "\n\n"), system: system, isChat: isChat))
        case "remind":
            if words.take(flag: "--list") { return try send(.listReminders) }
            if let number = try words.take(option: "--cancel") {
                guard let id = Int(number.filter { $0 != "#" }) else { throw ReasonError("--cancel 后面要写编号。") }
                return try send(.cancelReminder(id))
            }
            let person = try words.take(option: "--to")
            try words.finishOptions()
            return try send(.remind(text: words.rest.joined(separator: " "), to: person))
        case "commands":
            try words.finishOptions()
            let word = words.rest.joined(separator: " ")
            return try send(.commands(word.isEmpty ? nil : word))
        case "next":
            try words.finishOptions()
            guard let first = words.takeFirst() else { throw ReasonError(Self.nextUsage) }
            // 只认写在时长那个位置上的，后面的都是脚本自己的参数。
            if first == "clear" || first == "cancel" {
                guard words.rest.isEmpty else { throw ReasonError("\(first) 后面不用写别的。要把它当参数，前面先写过多久，例如 bubble next 5m \(first)。") }
                return try send(.cancelNext)
            }
            if let seconds = ScheduleParser.duration(first) { return try send(.next(seconds: seconds, arguments: words.rest)) }
            // “10 分钟”中间空了一格的也认。
            guard let unit = words.takeFirst(), let seconds = ScheduleParser.duration(first + unit) else { throw ReasonError(Self.nextUsage) }
            return try send(.next(seconds: seconds, arguments: words.rest))
        case "mute":
            if words.take(flag: "--list") { return try send(.listQuiet) }
            if words.take(flag: "--check") { return try send(.checkQuiet) }
            try words.finishOptions()
            return try send(.mute(words.rest.joined(separator: " ")))
        case "unmute":
            try words.finishOptions()
            return try send(.unmute(words.rest.joined(separator: " ")))
        default:
            throw ReasonError("没有 \(command) 这个用法。\n\n\(Self.usage)")
        }
    }

    /// 从终端里手动敲的时候标准输入是键盘，不去等它。
    private static func text(from input: FileHandle) throws -> String {
        guard isatty(input.fileDescriptor) == 0 else { return "" }
        return String(decoding: try input.readToEnd() ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func seconds(_ text: String?) throws -> Int? {
        guard let text else { return nil }
        guard let seconds = Int(text) ?? ScheduleParser.duration(text) else { throw ReasonError("--timeout 要写成 30s、10m 这样。") }
        return seconds
    }

    // MARK: 和 app 通信

    /// AI 工具要做的交给 app。对方不等了，这边也断开。
    @Sendable private func pass(_ request: AgentRequest, from client: String?) async throws -> ExternalResult {
        let call = ToolCall()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global().async { continuation.resume(with: Result { try send(.agent(request, client: client), call: call) }) }
            }
        } onCancel: { call.cancel() }
    }

    private func send(_ action: ToolRequest.Action, call: ToolCall = ToolCall()) throws -> ExternalResult {
        let request = ToolRequest(token: environment["BUBBLE_TOKEN"], action: action)
        let path = environment["BUBBLE_SOCKET"] ?? paths.socketFile.path
        if let result = try ToolSocketClient.send(request, to: path, call: call) { return result }
        // 在脚本里连不上，说明 app 已经退出，不用再把它打开。
        guard request.token == nil else { throw ReasonError("BubbleShell 已经退出了。") }
        launch()
        let deadline = Date().addingTimeInterval(patience)
        while Date() < deadline, !call.isCancelled {
            Thread.sleep(forTimeInterval: 0.3)
            if let result = try ToolSocketClient.send(request, to: path, call: call) { return result }
        }
        throw ReasonError("BubbleShell 没有打开，什么都没有做。")
    }
}

/// 从前往后取选项。选项要写在内容前面，-- 之后的都是内容。
private struct Arguments {
    private(set) var rest: [String]

    init(_ words: [String]) { rest = words }

    mutating func takeFirst() -> String? { rest.isEmpty ? nil : rest.removeFirst() }

    mutating func take(flag: String) -> Bool {
        guard let index = position(of: flag) else { return false }
        rest.remove(at: index)
        return true
    }

    mutating func take(option: String) throws -> String? {
        guard let index = position(of: option) else { return nil }
        guard index + 1 < rest.count else { throw ReasonError("\(option) 后面还缺内容。") }
        let value = rest[index + 1]
        rest.removeSubrange(index...(index + 1))
        return value
    }

    /// 取完认识的选项后，前面还剩选项就是写错了，免得把它当成内容发出去。
    mutating func finishOptions() throws {
        if rest.first == "--" {
            rest.removeFirst()
        } else if let first = rest.first, first.hasPrefix("--") {
            throw ReasonError("不认识 \(first)。要把它当内容，请在前面加 --。")
        }
    }

    /// 只在内容开始之前找。带值的选项后面跟着它的值，要跳过去。
    private func position(of word: String) -> Int? {
        var index = 0
        while index < rest.count, rest[index].hasPrefix("--"), rest[index] != "--" {
            if rest[index] == word { return index }
            index += Self.withValue.contains(rest[index]) ? 2 : 1
        }
        return nil
    }

    private static let withValue: Set<String> = ["--to", "--timeout", "--system", "--cancel"]
}
