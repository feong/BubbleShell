# 参与开发

- 逻辑都在 `Packages/AgentCore`，界面在 `App`，用 SwiftUI。新功能请把逻辑写进 AgentCore，并附上测试。
- 跑测试：`swift test --package-path Packages/AgentCore`
- 编译 app：`./scripts/build.sh`
- 启动检查：`./scripts/smoke-test.sh`
- 每次推送和 PR 都会在 GitHub 的 macOS 机器上自动跑以上三步，成品在那次运行的 Artifacts 里。

几条约定：

- 不引入第三方依赖。
- 外来的文字不拼进 shell 命令或 AppleScript。
- 不满足白名单的消息不回复。
- 不使用需要关闭系统完整性保护（SIP）的做法。
