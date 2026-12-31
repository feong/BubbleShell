import Foundation

/// MCP 的协议部分：一行一条 JSON-RPC 消息。工具在 AgentTools 里。
/// 2026-07-28 起，每条请求自己带着版本号，没有握手；更早的要先 initialize。两种客户端都能接。
public actor MCPServer {
    static let version = "2026-07-28"
    static let olderVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    private enum Key {
        static let version = "io.modelcontextprotocol/protocolVersion"
        static let client = "io.modelcontextprotocol/clientInfo"
        static let capabilities = "io.modelcontextprotocol/clientCapabilities"
        static let server = "io.modelcontextprotocol/serverInfo"
    }

    private enum Code {
        static let parse = -32700, invalidRequest = -32600, unknownMethod = -32601, invalidParams = -32602
        static let unsupportedVersion = -32022
    }

    private let tools: AgentTools
    private let send: @Sendable (Data) -> Void
    /// 用旧握手的客户端只报一次名字。
    private var client: String?
    private var running: [String: Task<Data?, Never>] = [:]
    private var cancelled: Set<String> = []
    private var unsent = 0

    public init(tools: AgentTools, send: @escaping @Sendable (Data) -> Void) {
        self.tools = tools
        self.send = send
    }

    /// 收到一行。回答好了用 send 发出去，运行脚本的要等一会儿，期间还能收别的。
    public func receive(_ line: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: line) else {
            return send(Self.failure(nil, Code.parse, "不是有效的 JSON。"))
        }
        let isBatch = message is [Any]
        let items = message as? [Any] ?? [message]
        guard !items.isEmpty else { return send(Self.failure(nil, Code.invalidRequest, "没有内容。")) }
        let answers = items.compactMap(accept)
        guard !answers.isEmpty else { return }
        unsent += 1
        Task {
            var ready: [Data] = []
            for answer in answers { if let data = await answer.value { ready.append(data) } }
            if !ready.isEmpty { send(isBatch ? Data("[".utf8) + Data(ready.joined(separator: Data(",".utf8))) + Data("]".utf8) : ready[0]) }
            unsent -= 1
        }
    }

    /// 对方走了。停掉还在跑的脚本，能回答的回答完。
    public func finish() async {
        for task in running.values { task.cancel() }
        while unsent > 0 { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    /// 通知和对方的回答不用理，返回 nil。
    private func accept(_ item: Any) -> Task<Data?, Never>? {
        func refuse(_ reason: String) -> Task<Data?, Never> { Task { Self.failure(nil, Code.invalidRequest, reason) } }
        guard let message = item as? [String: Any], message["jsonrpc"] as? String == "2.0" else { return refuse("不是 JSON-RPC 2.0 的消息。") }
        guard let method = message["method"] as? String else {
            return message["result"] != nil || message["error"] != nil ? nil : refuse("没有 method。")
        }
        let params = message["params"] as? [String: Any] ?? [:]
        guard let id = message["id"] else {
            if method == "notifications/cancelled", let key = Self.key(params["requestId"]), let task = running[key] {
                cancelled.insert(key)
                task.cancel()
            }
            return nil
        }
        guard let key = Self.key(id) else { return refuse("id 要是文字或整数。") }
        guard running[key] == nil else { return refuse("已经有编号 \(key) 的请求在处理。") }
        let task = Task { () -> Data? in
            let answer = await respond(to: method, params, id)
            running[key] = nil
            // 对方不要了的，什么都不回。
            return cancelled.remove(key) == nil ? answer : nil
        }
        running[key] = task
        return task
    }

    /// 文字的 "1" 和数字的 1 是两个编号。
    private static func key(_ id: Any?) -> String? {
        if let text = id as? String { return "\"\(text)\"" }
        return (id as? NSNumber).map(\.stringValue)
    }

    // MARK: 请求

    private func respond(to method: String, _ params: [String: Any], _ id: Any) async -> Data {
        let meta = params["_meta"] as? [String: Any] ?? [:]
        let isCurrent = method != "initialize" && meta[Key.version] != nil
        if isCurrent {
            guard meta[Key.version] as? String == Self.version else {
                return Self.failure(id, Code.unsupportedVersion, "Unsupported protocol version", [
                    "supported": [Self.version] + Self.olderVersions, "requested": meta[Key.version] ?? ""
                ])
            }
            guard meta[Key.capabilities] is [String: Any] else { return Self.failure(id, Code.invalidParams, "_meta 里缺少 \(Key.capabilities)。") }
        }

        func success(_ result: [String: Any]) -> Data {
            var result = result
            if isCurrent {
                result["resultType"] = "complete"
                result["_meta"] = [Key.server: tools.serverInfo]
            }
            return Self.encode(["jsonrpc": "2.0", "id": id, "result": result])
        }

        switch method {
        case "initialize":
            client = Self.name(params["clientInfo"])
            let requested = params["protocolVersion"] as? String ?? ""
            return success([
                "protocolVersion": Self.olderVersions.contains(requested) ? requested : Self.olderVersions[0],
                "capabilities": ["tools": [String: Any]()], "serverInfo": tools.serverInfo, "instructions": tools.instructions
            ])
        case "server/discover" where isCurrent:
            return success([
                "supportedVersions": [Self.version] + Self.olderVersions,
                "capabilities": ["tools": [String: Any]()], "instructions": tools.instructions, "ttlMs": 300_000, "cacheScope": "public"
            ])
        case "server/discover":
            return Self.failure(id, Code.invalidParams, "_meta 里缺少 \(Key.version)。")
        case "ping" where !isCurrent:
            return success([:])
        case "tools/list":
            var result: [String: Any] = ["tools": AgentTool.all.map(\.definition)]
            if isCurrent { result.merge(["ttlMs": 300_000, "cacheScope": "public"]) { $1 } }
            return success(result)
        case "tools/call":
            let given = params["arguments"]
            guard let name = params["name"] as? String, let tool = AgentTool.named(name) else {
                return Self.failure(id, Code.invalidParams, "没有叫 \(params["name"] ?? "") 的工具。")
            }
            guard let arguments = given == nil || given is NSNull ? [:] : given as? [String: Any] else {
                return Self.failure(id, Code.invalidParams, "arguments 要是一个 { }。")
            }
            let answer = await tools.call(tool, arguments, from: Self.name(meta[Key.client]) ?? client)
            return success(["content": [["type": "text", "text": answer.text]], "isError": answer.isError])
        default:
            return Self.failure(id, Code.unknownMethod, "不支持 \(method)。")
        }
    }

    /// 对方自己报的名字，只用来显示。
    private static func name(_ info: Any?) -> String? {
        guard let info = info as? [String: Any], let name = info["title"] as? String ?? info["name"] as? String else { return nil }
        let clean = ShellText.stripControlSequences(name).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return clean.isEmpty ? nil : String(clean.prefix(40))
    }

    private static func failure(_ id: Any?, _ code: Int, _ message: String, _ data: [String: Any]? = nil) -> Data {
        var error: [String: Any] = ["code": code, "message": message]
        error["data"] = data
        var answer: [String: Any] = ["jsonrpc": "2.0", "error": error]
        answer["id"] = id
        return encode(answer)
    }

    /// 默认就写在一行里，内容里的换行会变成 \n。
    private static func encode(_ message: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: message, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }
}

extension MCPServer {
    /// 在标准输入输出上一直服务到对方关掉为止。
    public static func serve(_ tools: AgentTools, input: FileHandle, output: FileHandle) {
        // 对方先走了也不要被系统直接结束，要先把正在跑的脚本停掉。
        signal(SIGPIPE, SIG_IGN)
        let writing = NSLock()
        let server = MCPServer(tools: tools) { data in
            writing.lock()
            defer { writing.unlock() }
            try? output.write(contentsOf: data + Data("\n".utf8))
        }
        // 按收到的顺序一条一条交过去。
        let (lines, feed) = AsyncStream<Data>.makeStream()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            for await line in lines { await server.receive(line) }
            await server.finish()
            done.signal()
        }
        var buffer = Data()
        while true {
            // 有多少读多少，不等凑满。
            let chunk = input.availableData
            guard !chunk.isEmpty else { break }
            buffer.append(chunk)
            while let end = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<end])
                buffer = Data(buffer[buffer.index(after: end)...])
                if line.contains(where: { $0 > 0x20 }) { feed.yield(line) }
            }
        }
        feed.finish()
        _ = done.wait(timeout: .now() + 3)
    }
}
