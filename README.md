# BubbleShell

Mac 上的脚本管理器。脚本放进来，就能定时运行、画成面板上的卡片、在界面上改设置，还能用 iPhone 发 iMessage 运行它们、收结果。

原生 SwiftUI app，免费开源，没有第三方依赖。需要 macOS 14 或更新版本，Apple 芯片和 Intel 都可以。

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/panel-dark.webp">
  <img src="docs/images/panel-light.webp" alt="面板：几个脚本画出来的卡片">
</picture></p>

## 能做什么

- **放什么脚本都行**：Shell、Python、Ruby、JavaScript、AppleScript。在 app 里新建、编辑、试运行，每次运行的输出都留着。
- **画成卡片**：脚本打印一段 JSON，面板上就自己出现数字、进度、图表和表格，到点刷新。
- **在界面上改设置**：间隔、文件夹、开关、密钥写成设置项，以后不用再改代码。
- **自动运行**：定时，或者收到 iMessage 时；脚本也能约自己过一会儿再来一次。缺什么会问你，是或否的点个 👍 或 👎 就算回答；不想被打扰时可以先都不发。
- **用 iPhone 遥控**：发一条 iMessage 就能运行脚本，结果发回来。
- **让 AI 来写**：Claude Code、Cursor 这类工具接上内置的 MCP，就能直接写和试运行这里的脚本。

## 安装

1. 到 [Releases](https://github.com/feong/BubbleShell/releases) 页下载最新的 `BubbleShell.dmg`，双击打开，把 BubbleShell 拖到旁边的"应用程序"上。
2. 从"应用程序"里打开它。**第一次会被系统拦下**，点"完成"，不要点"移到废纸篓"。
3. 到 系统设置 > 隐私与安全性，在页面下方找到 BubbleShell，点"仍要打开"，输入密码。以后就能正常打开了。

被拦下是因为它没有苹果的签名和公证，不是文件坏了。安装包由 GitHub 的机器用这个仓库的代码编译，过程公开，也可以[自己编译](docs/安装.md#自己编译)。

不用 iMessage 的话，到这里就装好了，不需要给任何权限。更新时下载新版再拖一次，设置、脚本和历史都会保留，见[安装说明](docs/安装.md#更新)。

## 照着做

### 画一张卡片

在"脚本"页的加号旁边点箭头，选"新建画卡片的脚本"。脚本只管把数据打印成 JSON，用什么语言写都行，运行一次就自己出现在面板上：

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/usage-cards-dark.webp">
  <img src="docs/images/usage-cards-light.webp" alt="左边是脚本打印的 JSON，右边是画出来的卡片">
</picture></p>

能画的有这些，格式见[画卡片](docs/卡片.md)：

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/usage-parts-dark.webp">
  <img src="docs/images/usage-parts-light.webp" alt="九种组件：文字、大数字、进度条、仪表盘、折线图、柱状图、饼图、表格、图标和状态">
</picture></p>

### 每隔一段时间提醒我喝水

点"脚本"右上角的加号，新建一个脚本：

```bash
#!/bin/bash
# 隔一段时间提醒我喝水
# @setting EVERY duration 隔多久提醒？ default=60m
# @setting TEXT text 提醒说什么？ default=该喝水了
bubble send "$TEXT"
```

保存以后在"触发方式"的"定时"那里点"添加"，选"每隔一段时间"，跟着"隔多久提醒？"。以后想改成 90 分钟，在页面上改个数字就行。这个脚本是自带的，加号旁边的箭头里就有。

`bubble send` 会用 Mac 上的"信息"发到你的 iPhone，先在 设置 > iMessage 里把你的地址加进白名单。

`@setting` 就是设置项。写几行声明，页面上就多出对应的控件，脚本里按名字用：

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/usage-settings-dark.webp">
  <img src="docs/images/usage-settings-light.webp" alt="左边是脚本里的声明，右边是页面上的设置，一一对应">
</picture></p>

真的填起来是这样，怎么触发、命令和历史也都在这一页：

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/script-dark.webp">
  <img src="docs/images/script-light.webp" alt="脚本页：左边是列表，右边是触发方式和设置">
</picture></p>

### 用 iPhone 遥控

1. 在 Mac 的"信息"里登录另一个 Apple 账号，不要和 iPhone 用同一个。
2. 在 BubbleShell 的 设置 > iMessage 里打开"收 iMessage"，跟着引导给两项权限。
3. 把你 iPhone 的 iMessage 地址加进白名单。
4. 用 iPhone 给 Mac 的账号发"帮助"，它会列出能用的命令：状态、进程、提醒、免打扰等。

自己的脚本也行：开头加一行 `# @command 备份`，再在它的页面上打开"收到 iMessage 时"，发"备份"就能运行。子命令和别名也写在这里，见[写脚本](docs/脚本.md#子命令和别名)。来往的消息、点在上面的表情和运行过的脚本都在"对话"里：

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/chat-dark.webp">
  <img src="docs/images/chat-light.webp" alt="对话页：左边是人，右边是来往的消息和运行过的脚本">
</picture></p>

### 让 AI 写脚本

在 设置 > MCP 里打开开关，把那一行贴进终端，Claude Code 就接上了：

```bash
claude mcp add --scope user bubbleshell -- /Applications/BubbleShell.app/Contents/MacOS/BubbleShell mcp
```

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/mcp-dark.webp">
  <img src="docs/images/mcp-light.webp" width="560" alt="设置里的 MCP 一页：开关和要拷贝的那一行">
</picture></p>

然后直接说要什么，例如"写一个脚本，把每天的天气画成卡片"。它会写好、试运行、放进列表，每次改动都能换回来。Cursor 等其他工具见[让 AI 写脚本](docs/MCP.md)。

## 脚本里能用的命令

| 命令 | 做什么 |
| --- | --- |
| `bubble send "备份完成"` | 发 iMessage 给自己，或者白名单里的人 |
| `bubble ask "备份哪个？" 文稿 照片` | 提问，在 Mac 或 iPhone 上回答，回答打印出来 |
| `bubble ai "总结一下" < 日志.txt` | 问大模型，用你自己填的服务 |
| `bubble remind 10m 关火` | 到时候发一条提醒 |
| `bubble next 5m` | 过 5 分钟再运行自己一次：临时盯一会儿、失败了重试；定时没事时用它少跑几次 |
| `bubble mute 2小时` | 免打扰，结束时汇总成一条 |

反过来，系统的"快捷指令"、终端和别的程序也能运行这里的脚本，局域网里的设备（Home Assistant、NAS 等）可以通过[接口](docs/接口.md)给你发消息，也可以运行你允许的脚本。

## 文档

- [写脚本](docs/脚本.md)：参数、设置项、iMessage 命令、定时、`bubble` 命令、环境变量
- [画卡片](docs/卡片.md)：JSON 格式和全部组件
- [让 AI 写脚本](docs/MCP.md)：接上 Claude Code 等工具
- [和快捷指令一起用](docs/快捷指令.md)
- [安装说明](docs/安装.md)：给权限、更新、自己编译
- [局域网接口](docs/接口.md)：发消息、运行脚本、给每个客户端一个令牌、Home Assistant 的写法
- [原理和限制](docs/原理和限制.md)
- [更新记录](CHANGELOG.md)

## 安全

脚本以你的身份运行，能做你能做的任何事，只放你信得过的脚本。打开收 iMessage 之前，请先读[安全说明](SECURITY.md)。要点：

- 只认白名单里的 iMessage 地址，每个脚本单独选给谁用。陌生人、短信、群聊一律不处理。
- 脚本、开关和谁能用都只能在 Mac 上改。能执行任意命令的那个自带脚本默认关着。
- 收 iMessage、MCP 和局域网接口都默认关闭。哪些脚本能从接口运行，也要一个一个打开。脚本的密钥只存在钥匙串里。

## 许可证

[MIT](LICENSE)
