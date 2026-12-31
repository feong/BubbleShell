import AgentCore
import Foundation

// 只在测试时用。说明直接读仓库里的 docs，app 里的是编译时打包进去的。
let docs = URL(fileURLWithPath: #filePath).appendingPathComponent("../../../../../docs").standardizedFileURL
let tool = CommandLineTool(paths: .standard(), guide: { try AgentGuide(version: "测试", folder: docs) }, launch: {})
exit(tool.run(Array(CommandLine.arguments.dropFirst())))
