# BubbleShell

用 iPhone 上的 iMessage 遥控 Mac 的原生 app。

Mac 上的"信息"登录一个单独的 iMessage 账号，你用自己的 iPhone 给它发消息，它就在 Mac 上执行并把结果发回来。局域网里的其他应用也可以通过它的接口发 iMessage。

## 能做什么

- **查询**：系统状态、占 CPU 的进程、打开的 app、网络地址
- **命令**：执行任意 shell 命令
- **脚本**：运行你放在脚本目录里的脚本，可以带参数
- **定时任务**：某个时间、每隔多久、每天、cron，到点执行指令或发提醒
- **大模型**：直接聊天。支持 OpenAI 兼容接口（包括本地的 Ollama、LM Studio）和 Anthropic 接口
- **局域网接口**：带令牌的 HTTP 接口，加一个给不能自定义请求头的应用用的 webhook

需要 macOS 14 或更新版本，编译需要 Xcode 16 或更新版本。没有第三方依赖。

## 开始使用

1. 编译或下载 app，放进"应用程序"。做法见 [安装说明](docs/安装.md)。
2. 在 Mac 的"信息"里登录另一个 Apple 账号，不要和 iPhone 用同一个。
3. 打开 BubbleShell，按"概览"页的提示给两项权限：完全磁盘访问（收消息）和自动化（发消息）。
4. 在"联系人"页加上你 iPhone 用的 iMessage 地址。
5. 用 iPhone 给 Mac 的账号发 `/help`。

## 指令

| 指令 | 作用 |
| --- | --- |
| `/status` | 状态总览 |
| `/top`、`/apps`、`/ip` | 进程、打开的 app、网络地址 |
| `/sh df -h` | 执行命令。这项权限默认关闭，要在"联系人"页单独打开 |
| `/scripts`、`/run 备份 参数` | 列出脚本、运行脚本 |
| `/jobs`、`/kill 3` | 正在运行的命令、停掉一个 |
| `/at 18:30 开会` | 到点提醒一次。也可以写 `明天 9:00` 或 `2027-01-02 09:00` |
| `/in 10m 关火` | 过一会儿提醒 |
| `/every 1h /status` | 每隔一段时间执行 |
| `/daily 9:00 /run 日报` | 每天执行 |
| `/cron 0 9 * * 1-5 /run 日报` | 按 cron 执行 |
| `/tasks`、`/pause 2`、`/resume 2`、`/del 2` | 管理定时任务 |
| `/ai 问题`、`/new` | 问大模型、开始新对话。打开大模型后，不带斜杠直接发也行 |
| `/more` | 接着看没发完的内容 |

主要指令也有中文写法，例如 `/状态`、`/命令`、`/运行`、`/任务`。

## 从局域网发 iMessage

```bash
curl -X POST http://192.168.1.10:8765/v1/messages \
  -H 'Authorization: Bearer 你的令牌' \
  -H 'Content-Type: application/json' \
  -d '{"to": "+8613800138000", "text": "备份完成"}'
```

完整说明见 [接口说明](docs/接口.md)。

## 安全

这个 app 会按收到的消息在你的 Mac 上执行命令，请先读 [安全说明](SECURITY.md)。要点：

- 只认白名单里的 iMessage 地址，必须完全一致。陌生人、短信、群聊一律不执行也不回应。
- 执行任意命令默认关闭，按人单独打开。
- 接口默认关闭，打开后要令牌，只接受局域网请求，默认只能发给白名单里的人。

## 工作原理和限制

苹果没有提供收发 iMessage 的公开接口。这个 app 的做法和限制见 [原理和限制](docs/原理和限制.md)。

## 目录

```
App/                  菜单栏 app 和设置窗口（SwiftUI）
Packages/AgentCore/   全部逻辑和单元测试
Config/               Info.plist 和权限声明
scripts/              编译脚本和启动检查
examples/scripts/     示例脚本
docs/                 文档
```

## 许可证

还没有选定。选定之前没有授予使用、修改和分发的许可。
