# BubbleShell

Mac 上的脚本管理器。写好的脚本放进来，定时运行、画成面板上的卡片、看每次运行的历史；还能让脚本收发 iMessage，用 iPhone 遥控这台 Mac。

原生 app，用 SwiftUI 写成。需要 macOS 14 或更新版本，没有第三方依赖。

![面板：几个脚本画出来的卡片](docs/images/panel.png)

## 能做什么

- **管理脚本**：Shell、Python、Ruby、JavaScript、AppleScript 都行。在 app 里新建、编辑、试运行，有语法高亮，边写边看结果。
- **画成卡片**：脚本输出一段 JSON，就能画出大数字、进度条、仪表盘、折线图、柱状图、饼图、表格和状态，自动刷新。
- **自动运行**：定时，或者收到 iMessage 时。运行前可以先问你，缺参数会提问。
- **免打扰**：从 iPhone 发"免打扰 2小时"，脚本就先不主动找你，恢复时只发一条汇总。你发的指令照常回复。
- **看对话**：和每个人来往的消息都列出来，像"信息"那样左右两边的气泡，中间是运行过的脚本，点开能看输出。
- **看历史**：每个脚本什么时候运行过、怎么触发的、输出了什么。
- **让 AI 来写**：Claude Code、Cursor 这类工具接上内置的 MCP，就能直接写、改、试运行这里的脚本。
- **脚本里能用的命令**：`bubble send` 发 iMessage，`bubble ask` 提问并等回答，`bubble ai` 问大模型。用什么语言写的脚本都能用。
- **配合系统的"快捷指令"**：快捷指令能运行这里的脚本并拿到输出，更多触发条件交给它。
- **局域网接口**：其他设备和应用可以通过 HTTP 接口给你发 iMessage。

![脚本页：左边是列表，右边是运行、触发方式和历史](docs/images/script.png)

![编辑器：左边写，右边看试运行的结果](docs/images/editor.png)

![对话页：左边是人，右边是来往的消息和运行过的脚本](docs/images/chat.png)

## 下载安装

1. 到 [Releases](https://github.com/feong/BubbleShell/releases) 页下载最新的 `BubbleShell.dmg`，双击打开，把 BubbleShell 拖到旁边的"应用程序"上。
2. 从"应用程序"里打开它。第一次会被系统拦下，点"完成"。
3. 到 系统设置 > 隐私与安全性，在页面下方找到 BubbleShell，点"仍要打开"，输入密码确认。以后就能正常打开了。

被拦下，是因为这个 app 没有苹果的签名和公证，系统认不出是谁做的，不是文件坏了。它由 GitHub 的机器用这个仓库的代码编译，过程公开；不放心的话可以[自己编译](#自己编译)。

不用 iMessage 的话，到这里就装好了，不需要给任何权限。给权限的步骤见 [安装说明](docs/安装.md#给权限)。

**更新**：下载新版，再拖一次，选"替换"。设置、脚本和历史都会保留。给过的权限要重新给一次，因为没有固定的签名，系统会把每个新版本当成另一个 app。打开新版后，app 里的"授权引导"会带着做。

## 自己编译

需要一台装了 Xcode 16 或更新版本的 Mac，没有别的依赖，也不需要开发者账号：

```bash
git clone https://github.com/feong/BubbleShell.git
cd BubbleShell
./scripts/build.sh
open dist/BubbleShell.app
```

自己编译的不会被系统拦下。也可以用 Xcode 打开 `BubbleShell.xcodeproj` 直接运行。更多见 [安装说明](docs/安装.md#自己编译)。

## 开始使用

**先看面板。** 打开 app，点几张自带的卡片：磁盘、CPU、内存。想自己画，点加号 > 新建画卡片的脚本。

**再放一个自己的脚本。** 点"脚本"，再点加号。打开"添加定时"，就会按时运行。

**用 iPhone 遥控。**

1. 在 Mac 的"信息"里登录另一个 Apple 账号，不要和 iPhone 用同一个。
2. 在 BubbleShell 的 设置 > iMessage 里打开"收 iMessage"，跟着引导给两项权限。
3. 把你 iPhone 的 iMessage 地址加进白名单。
4. 用 iPhone 给 Mac 的账号发"帮助"。

自带的指令有状态、进程、提醒、免打扰、恢复、帮助、聊天和命令，它们都是普通脚本，可以看、改、停用。给自己的脚本加上"收到 iMessage 时运行"，就多了一个指令。

## 文档

- [写脚本](docs/脚本.md)：参数、触发方式、`bubble` 命令、环境变量
- [画卡片](docs/卡片.md)：JSON 格式和全部组件
- [让 AI 写脚本](docs/MCP.md)：接上 Claude Code 等工具
- [和快捷指令一起用](docs/快捷指令.md)
- [安装说明](docs/安装.md)
- [局域网接口](docs/接口.md)
- [原理和限制](docs/原理和限制.md)
- [安全说明](SECURITY.md)

## 安全

脚本以你的身份运行，能做你能做的任何事，只放你信得过的脚本。打开收 iMessage 之前，请先读 [安全说明](SECURITY.md)。要点：

- 只认白名单里的 iMessage 地址，必须完全一致。陌生人、短信、群聊一律不处理也不回应。
- 每个脚本单独选给谁用。能执行任意命令的那个自带脚本默认停用，也没有给任何人。
- 脚本、触发方式和权限只能在 Mac 上改，不能从 iPhone 上改。
- 消息内容和参数都当作数据传给脚本，不会拼进命令行。
- 局域网接口默认关闭，只能发消息，不能运行脚本。
- 给 AI 工具用的 MCP 默认关闭，不经过网络，碰不到联系人、消息和密钥。

## 目录

```
App/                  界面（SwiftUI）
Packages/AgentCore/   全部逻辑和测试，Examples 里是自带的脚本
Config/               Info.plist 和权限声明
scripts/              编译和检查用的脚本
docs/                 文档
```

## 许可证

[MIT](LICENSE)
