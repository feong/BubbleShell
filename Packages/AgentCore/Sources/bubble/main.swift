import AgentCore
import Foundation

exit(CommandLineTool(paths: .standard(), launch: {}).run(Array(CommandLine.arguments.dropFirst())))
