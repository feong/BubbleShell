# 参与开发

- 逻辑都在 `Packages/AgentCore`，界面在 `App`，用 SwiftUI。新功能请把逻辑写进 AgentCore，并附上测试。
- 跑测试：`swift test --package-path Packages/AgentCore`
- 编译 app：`./scripts/build.sh`
- 启动检查：`./scripts/smoke-test.sh`
- 自带的脚本放在 `Packages/AgentCore/Sources/AgentCore/Examples`，在 `LibraryScript.swift` 里登记。测试会把每一个都真的运行一遍。
- 每次推送和 PR 都会在 GitHub 的 macOS 机器上自动跑以上三步，成品在那次运行的 Artifacts 里。Apple 芯片和 Intel 各启动一次，并往测试机器的消息库里写几条假消息，检查能不能收到、该拦的有没有拦住。这一步（`scripts/receive-test.sh`）会改消息库，不要在自己的 Mac 上跑。
- 改了界面后，在 Actions 页手动运行"更新界面截图"，截图会放到 `screenshots` 分支。
- 发布新版本：改 Xcode 工程里的 `MARKETING_VERSION` 和 `CHANGELOG.md`，推到 main，等"编译和测试"变绿，再到 Actions 页运行"发布新版本"。它把检查通过的那份成品放到 Releases，并从公开地址再下载一次核对。

几条约定：

- 不引入第三方依赖。
- 外来的文字不拼进 shell 命令或 AppleScript。
- 脚本、触发方式和权限只能在 Mac 上改，不加从 iPhone 或接口修改它们的功能。
- 不满足白名单的消息不回复。
- 不使用需要关闭系统完整性保护（SIP）的做法。
