import AgentCore
import Foundation

/// 同一个可执行文件有两种用法：平时是带窗口的 app，被当作 bubble 命令调用时只做一件事就退出。
@main
enum Main {
    @MainActor static func main() {
        guard CommandLineTool.handles(CommandLine.arguments) else {
            BubbleShellApp.main()
            return
        }
        let tool = CommandLineTool(paths: .standard(), guide: { try AppIdentity.guide() }) {
            // 在后台打开 app，不抢走当前窗口。写明是哪一个，免得打开了安装包里的那份。
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-g", Bundle.main.bundlePath]
            try? process.run()
            process.waitUntilExit()
        }
        exit(tool.run(Array(CommandLine.arguments.dropFirst())))
    }
}
