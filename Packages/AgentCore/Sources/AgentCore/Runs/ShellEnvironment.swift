import Foundation

/// 从访达打开的 app 拿到的 PATH 只有系统目录，找不到 Homebrew 之类装的命令。这里去问一次用户的登录 shell。
public actor ShellEnvironment {
    private let runner: ProcessRunning
    private var cached: Task<String, Never>?

    public init(runner: ProcessRunning) { self.runner = runner }

    /// 只问一次，之后用记住的。
    public func path() async -> String {
        if let cached { return await cached.value }
        let runner = self.runner
        let task = Task { await Self.ask(runner) }
        cached = task
        return await task.value
    }

    private static func ask(_ runner: ProcessRunning) async -> String {
        let environment = ProcessInfo.processInfo.environment
        let marker = "BUBBLESHELL_PATH="
        let result = try? await runner.run(ProcessRequest(
            executable: URL(fileURLWithPath: environment["SHELL"] ?? "/bin/zsh"),
            arguments: ["-l", "-c", "printf '\\n\(marker)%s\\n' \"$PATH\""],
            timeout: 5, separatesErrors: true
        ))
        // 登录脚本可能会自己打印些东西，所以认标记，不直接用整个输出。
        let found = result?.output.split(separator: "\n").last { $0.hasPrefix(marker) }?.dropFirst(marker.count)
        var folders = (found.map(String.init) ?? environment["PATH"] ?? "").split(separator: ":").map(String.init)
        for folder in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"] where !folders.contains(folder) {
            folders.append(folder)
        }
        return folders.joined(separator: ":")
    }
}
