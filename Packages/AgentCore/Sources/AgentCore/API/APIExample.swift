import Foundation

/// 拷下来就能用的 curl 例子。
public enum APIExample {
    public static func message(base: String, token: String) -> String {
        curl("\(base)/v1/messages", token: token, body: #"{"text": "备份完成"}"#)
    }

    /// 不能省的参数先拿名字占着位置，用的人自己换掉。
    public static func run(_ script: ScriptInfo, base: String, token: String) -> String {
        let count = script.parameters.lastIndex { $0.fallback == nil }.map { $0 + 1 } ?? 0
        let arguments = script.parameters.prefix(count).map { parameter in
            if case .choice(let options) = parameter.kind { return json(parameter.fallback ?? options.first ?? parameter.name) }
            return json(parameter.fallback ?? parameter.name)
        }
        return curl("\(base)/v1/run", token: token, body: "{\"script\": \(json(script.fileName)), \"arguments\": [\(arguments.joined(separator: ", "))]}")
    }

    private static func curl(_ url: String, token: String, body: String) -> String {
        """
        curl -X POST \(url) \\
          -H 'Authorization: Bearer \(token)' \\
          -H 'Content-Type: application/json' \\
          -d \(ShellText.shellQuote(body))
        """
    }

    /// 文件名里有引号也不会把 JSON 弄坏。
    private static func json(_ text: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return (try? encoder.encode(text)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }
}
