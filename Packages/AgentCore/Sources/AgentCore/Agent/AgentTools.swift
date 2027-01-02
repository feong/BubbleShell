import Foundation

/// AI 工具能用的一样东西。
struct AgentTool {
    enum Kind: String { case list, guide, read, create, update, tryOut, runs, card }

    var kind: Kind
    var name: String
    var title: String
    var description: String
    /// 参数：名字、说明、是不是必须。
    var inputs: [Input] = []
    var isReadOnly = false
    /// 可能删掉或改掉原有的东西。
    var isDestructive = false
    /// 会碰到 BubbleShell 以外的东西。
    var isOpenWorld = false

    struct Input {
        var name: String
        var schema: [String: Any]
        var isRequired = true

        static func text(_ name: String, _ description: String, isRequired: Bool = true) -> Input {
            Input(name: name, schema: ["type": "string", "description": description], isRequired: isRequired)
        }

        static func texts(_ name: String, _ description: String) -> Input {
            Input(name: name, schema: ["type": "array", "items": ["type": "string"], "description": description], isRequired: false)
        }

        /// 名字和值一对一对的。
        static func pairs(_ name: String, _ description: String) -> Input {
            Input(name: name, schema: ["type": "object", "additionalProperties": ["type": "string"], "description": description], isRequired: false)
        }

        static func flag(_ name: String, _ description: String) -> Input {
            Input(name: name, schema: ["type": "boolean", "description": description], isRequired: false)
        }

        static func number(_ name: String, _ range: ClosedRange<Int>, _ description: String) -> Input {
            Input(name: name, schema: [
                "type": "integer", "minimum": range.lowerBound, "maximum": range.upperBound, "description": description
            ], isRequired: false)
        }
    }

    static func named(_ name: String) -> AgentTool? { all.first { $0.name == name } }

    var definition: [String: Any] {
        var schema: [String: Any] = [
            "type": "object", "properties": Dictionary(uniqueKeysWithValues: inputs.map { ($0.name, $0.schema) }), "additionalProperties": false
        ]
        let required = inputs.filter(\.isRequired).map(\.name)
        if !required.isEmpty { schema["required"] = required }
        return [
            "name": name, "title": title, "description": description, "inputSchema": schema,
            "annotations": [
                "title": title, "readOnlyHint": isReadOnly, "destructiveHint": isDestructive, "idempotentHint": isReadOnly, "openWorldHint": isOpenWorld
            ] as [String: Any]
        ]
    }

    static let maximumRuns = 20
    static let maximumTimeout = 600

    private static let script = Input.text("name", "脚本的文件名，例如 备份.sh")

    /// 顺序固定，客户端才好缓存。
    static let all: [AgentTool] = [
        AgentTool(
            kind: .list, name: "list_scripts", title: "列出脚本",
            description: "列出 BubbleShell 里的脚本：文件名、说明、参数、设置项填了没有，以及现在会怎么自动运行（定时、收到消息、外部接口、面板）。", isReadOnly: true
        ),
        AgentTool(
            kind: .guide, name: "read_guide", title: "读写脚本的说明",
            description: "怎么给 BubbleShell 写脚本的完整说明：说明、参数和设置项怎么声明、脚本里的 bubble 命令、环境变量、画卡片的 JSON 格式，还有局域网里的设备（例如 Home Assistant）怎么用 HTTP 运行脚本。写或改脚本之前先读一遍。",
            isReadOnly: true
        ),
        AgentTool(
            kind: .read, name: "read_script", title: "读一个脚本",
            description: "读一个脚本的完整内容和版本号。改之前必须先读，update_script 要用到版本号。", inputs: [script], isReadOnly: true
        ),
        AgentTool(
            kind: .create, name: "create_script", title: "新建脚本",
            description: """
            新建一个脚本，已经有同名的会失败。开头第一行注释就是它的说明，@param 声明参数，@setting 声明设置项，@command 声明 iMessage 命令。\
            新建的脚本不会自己运行；定时、收不收 iMessage、谁能用、允不允许外部接口触发，都要请用户在 BubbleShell 里设，你改不了。
            """,
            inputs: [
                .text("name", "文件名，带扩展名，例如 备份.sh、天气.py。不能是路径"),
                .text("content", "完整内容，第一行写 #!/bin/bash 这样的解释器")
            ]
        ),
        AgentTool(
            kind: .update, name: "update_script", title: "修改脚本",
            description: """
            用新的完整内容换掉一个脚本，说明和参数也在内容里改。别处改过的话会失败，要重新读了再改。\
            已经设了定时、消息、外部接口或面板的脚本，改完马上生效，所以先用 try_script 的 content 试过再改。改之前的内容会留在 BubbleShell 的历史里，用户可以换回来。
            """,
            inputs: [
                script, .text("content", "改好的完整内容"), .text("version", "read_script 给的版本号")
            ], isDestructive: true
        ),
        AgentTool(
            kind: .tryOut, name: "try_script", title: "试运行脚本",
            description: """
            在这台 Mac 上真的运行一次脚本，返回输出、错误信息和退出码；输出是卡片的话顺便检查格式。\
            脚本里的命令都会真的执行：删文件、改设置、联网、问大模型都是真的，会造成改动的先问过用户。\
            只有 bubble 的发消息、提问、设提醒、开关免打扰不会真的做，结果里会写明本来要做什么。\
            设置项用的是用户填的值，密钥默认不给。给了 content 就运行它，不保存，也不影响原来的脚本。
            """,
            inputs: [
                script,
                .text("content", "要试的内容。不写就运行已经保存的", isRequired: false),
                .texts("arguments", "按顺序传给脚本的参数"),
                .texts("answers", "脚本用 bubble ask、bubble confirm 提问时，依次用这些回答。不够时脚本会当作没等到回答"),
                .text("input", "交给脚本标准输入的内容", isRequired: false),
                .pairs("settings", "只给这一次用的设置项，例如 {\"KEEP\": \"3\"}。用户还没填的，用它给一个试用的值"),
                .flag("use_secrets", "true 时把用户填的密钥也交给脚本，每次都会在 Mac 上弹窗问用户。不写的话，密钥是空的"),
                .number("timeout_seconds", 1...maximumTimeout, "最多运行多少秒，不写就用这个脚本在 BubbleShell 里的设置")
            ], isDestructive: true, isOpenWorld: true
        ),
        AgentTool(
            kind: .runs, name: "recent_runs", title: "看最近的运行结果",
            description: "看一个脚本最近几次运行的时间、怎么运行的、成不成功和输出。由消息触发的只有时间和成不成功，内容不给。",
            inputs: [script, .number("limit", 1...maximumRuns, "看几次，默认 5")], isReadOnly: true
        ),
        AgentTool(
            kind: .card, name: "check_card", title: "检查卡片",
            description: "检查一段卡片的 JSON 能不能画出来，列出写错的地方。只检查，不运行什么。", inputs: [.text("card", "卡片的 JSON")], isReadOnly: true
        )
    ]
}

/// 工具的调用。检查卡片和读说明在这里就能做，其他的交给正在运行的 app。
public struct AgentTools: Sendable {
    struct Answer: Equatable {
        var text: String
        var isError = false
    }

    private static let maximumContent = 500_000

    private let guide: AgentGuide
    /// 第二个参数是对方的名字。
    private let app: @Sendable (AgentRequest, String?) async throws -> ExternalResult

    public init(guide: AgentGuide, app: @escaping @Sendable (AgentRequest, String?) async throws -> ExternalResult) {
        self.guide = guide
        self.app = app
    }

    var serverInfo: [String: Any] { ["name": "bubbleshell", "title": "BubbleShell", "version": guide.version] }
    var instructions: String { AgentGuide.instructions }

    /// 做不到的把原因告诉对方，让它自己改了再来。
    func call(_ tool: AgentTool, _ arguments: [String: Any], from client: String?) async -> Answer {
        do {
            let inputs = try Inputs(arguments, for: tool)
            let request: AgentRequest
            switch tool.kind {
            case .guide: return Answer(text: guide.textForTools)
            case .card: return Answer(text: Self.review(card: try inputs.text("card")))
            case .list: request = .list
            case .read: request = .read(try inputs.text("name"))
            case .create: request = .create(name: try inputs.text("name"), content: try content(inputs))
            case .update: request = .update(name: try inputs.text("name"), content: try content(inputs), version: try inputs.text("version"))
            case .tryOut:
                request = .tryOut(AgentTrial(
                    script: try inputs.text("name"), arguments: try inputs.texts("arguments"),
                    content: inputs.has("content") ? try content(inputs) : nil, answers: try inputs.texts("answers"),
                    input: inputs.has("input") ? try inputs.text("input") : nil,
                    timeoutSeconds: try inputs.number("timeout_seconds", 1...AgentTool.maximumTimeout),
                    settings: try inputs.pairs("settings"), usesSecrets: try inputs.flag("use_secrets")
                ))
            case .runs: request = .runs(of: try inputs.text("name"), limit: try inputs.number("limit", 1...AgentTool.maximumRuns) ?? 5)
            }
            let result = try await app(request, client)
            guard result.exitCode == 0 else { return Answer(text: result.errorOutput.trimmingCharacters(in: .newlines), isError: true) }
            return Answer(text: result.output)
        } catch {
            return Answer(text: error.localizedDescription, isError: true)
        }
    }

    private func content(_ inputs: Inputs) throws -> String {
        let content = try inputs.text("content")
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ReasonError("content 是空的。") }
        guard content.utf8.count <= Self.maximumContent else { throw ReasonError("内容太长，最多 \(Self.maximumContent / 1000) KB。") }
        guard !content.contains("\0") else { throw ReasonError("content 里有不是文字的内容。") }
        return content.replacingOccurrences(of: "\r\n", with: "\n")
    }

    /// 卡片画出来是什么样，哪里写错了。
    static func review(card text: String) -> String {
        do {
            let card = try CardParser.parse(text)
            guard text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") else { return "不是 { 开头，会当成一段普通文字显示，不是卡片。" }
            let problems = card.problems
            let refresh = card.refresh.map { "，每 \(CardNumber.text($0)) 秒刷新" } ?? ""
            let heading = problems.isEmpty ? "卡片能画出来\(refresh)。" : "卡片能画出来\(refresh)，但有写错的地方：\n" + problems.map { "- \($0)" }.joined(separator: "\n")
            return heading + "\n文字版：\n" + card.plainText
        } catch {
            return "画不出卡片：\(error.localizedDescription)"
        }
    }
}

/// 对方给的参数，类型不对就说清楚哪个不对。
private struct Inputs {
    private let values: [String: Any]

    init(_ values: [String: Any], for tool: AgentTool) throws {
        self.values = values.filter { !($0.value is NSNull) }
        for name in self.values.keys.sorted() where !tool.inputs.contains(where: { $0.name == name }) {
            throw ReasonError("\(tool.name) 没有 \(name) 这个参数。")
        }
        for input in tool.inputs where input.isRequired && self.values[input.name] == nil { throw ReasonError("缺少参数 \(input.name)。") }
    }

    func has(_ name: String) -> Bool { values[name] != nil }

    func text(_ name: String) throws -> String {
        guard let text = values[name] as? String else { throw ReasonError("\(name) 要写成文字。") }
        return text
    }

    /// 数字也收，照样子变成文字。
    func texts(_ name: String) throws -> [String] {
        guard let value = values[name] else { return [] }
        guard let list = value as? [Any] else { throw ReasonError("\(name) 要写成一个列表。") }
        return try list.map { item in
            if let text = item as? String { return text }
            guard let number = item as? NSNumber, !Self.isBoolean(number) else { throw ReasonError("\(name) 里的每一项都要写成文字。") }
            return number.stringValue
        }
    }

    func pairs(_ name: String) throws -> [String: String]? {
        guard let value = values[name] else { return nil }
        guard let pairs = value as? [String: Any] else { throw ReasonError("\(name) 要写成一个对象，例如 {\"KEEP\": \"3\"}。") }
        return try pairs.mapValues { item in
            if let text = item as? String { return text }
            guard let number = item as? NSNumber else { throw ReasonError("\(name) 里的每一项都要写成文字。") }
            return Self.isBoolean(number) ? (number.boolValue ? ScriptSetting.yes : ScriptSetting.no) : number.stringValue
        }
    }

    func flag(_ name: String) throws -> Bool? {
        guard let value = values[name] else { return nil }
        guard let number = value as? NSNumber, Self.isBoolean(number) else { throw ReasonError("\(name) 要写 true 或 false。") }
        return number.boolValue
    }

    func number(_ name: String, _ range: ClosedRange<Int>) throws -> Int? {
        guard let value = values[name] else { return nil }
        guard let number = value as? NSNumber, !Self.isBoolean(number), let whole = Int(exactly: number.doubleValue), range.contains(whole) else {
            throw ReasonError("\(name) 要是 \(range.lowerBound) 到 \(range.upperBound) 的整数。")
        }
        return whole
    }

    private static func isBoolean(_ number: NSNumber) -> Bool { CFGetTypeID(number) == CFBooleanGetTypeID() }
}

extension Card {
    /// 写错的地方，包括画不出来的组件。
    var problems: [String] {
        func find(_ item: CardItem) -> [String] {
            switch item {
            case .problem(let reason): return [reason]
            case .row(let items, _), .column(let items, _), .grid(let items, _, _): return items.flatMap(find)
            default: return []
            }
        }
        return warnings + items.flatMap(find)
    }
}
