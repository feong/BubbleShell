import Foundation

/// 把 AI 工具接到 BubbleShell 上要用的配置。
public struct AgentSetup: Equatable, Sendable {
    static let name = "bubbleshell"

    /// app 里可执行文件的完整路径。
    public let program: String

    public init(program: String) { self.program = program }

    /// 在终端里运行一次，Claude Code 就记住了，在哪个文件夹里都能用。
    public var claudeCommand: String { "claude mcp add --scope user \(Self.name) -- \(ShellText.shellQuote(program)) mcp" }

    /// 多数 AI 工具都认的写法。
    public var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let command = (try? encoder.encode(program)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return """
        {
          "mcpServers": {
            "\(Self.name)": {
              "command": \(command),
              "args": ["mcp"]
            }
          }
        }
        """
    }
}
