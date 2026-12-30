// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "AgentCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AgentCore", targets: ["AgentCore"])
    ],
    targets: [
        .target(name: "AgentCore", resources: [.copy("Examples")]),
        // 和 app 自带的 bubble 命令是同一份代码，测试时用它从真的脚本里调用。
        .executableTarget(name: "bubble", dependencies: ["AgentCore"]),
        .testTarget(name: "AgentCoreTests", dependencies: ["AgentCore", "bubble"])
    ]
)
