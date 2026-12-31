# 让 AI 写脚本

Claude Code、Cursor 这类支持 [MCP](https://modelcontextprotocol.io) 的 AI 工具，可以直接读写和试运行 BubbleShell 里的脚本。你说要什么，它写好、试过、放进来，你在 app 里打开定时或者放到面板上就行。

## 接上

1. 打开 设置 > MCP，打开"让 AI 工具读写和试运行脚本"。
2. 拷贝那一页上的配置：
   - **Claude Code**：在终端里运行拷贝的那一行，一次就行。
   - **其他工具**：把拷贝的 JSON 贴进它的 MCP 配置文件。

```bash
claude mcp add --scope user bubbleshell -- /Applications/BubbleShell.app/Contents/MacOS/BubbleShell mcp
```

```json
{
  "mcpServers": {
    "bubbleshell": {
      "command": "/Applications/BubbleShell.app/Contents/MacOS/BubbleShell",
      "args": ["mcp"]
    }
  }
}
```

不用另外安装什么，也不开网络端口：AI 工具启动的就是 BubbleShell 自己的可执行文件，在标准输入输出上说话，只有这台 Mac 上的程序能用。用到时 BubbleShell 没开着，会自动在后台打开。

更新 BubbleShell 以后不用重新配置。每次连上，AI 拿到的工具和说明都是当前版本的。只有把 app 挪到别的位置，才要重新拷贝。

## 它能做什么

| 工具 | 做什么 |
| --- | --- |
| `read_guide` | 读写脚本的完整说明，就是[写脚本](脚本.md)和[画卡片](卡片.md)这两篇 |
| `list_scripts` | 列出脚本：说明、参数、现在会怎么自动运行 |
| `read_script` | 读一个脚本的内容 |
| `create_script` | 新建一个脚本，已经有同名的会失败 |
| `update_script` | 修改一个脚本 |
| `try_script` | 试运行，返回输出、错误信息和退出码。没保存的内容也能试 |
| `recent_runs` | 看一个脚本最近几次的运行结果 |
| `check_card` | 检查卡片的 JSON 有没有写错 |

它不能删除和改名，也不能改定时、触发方式、谁能用、放不放在面板上。这些要你自己在脚本的页面里设。

## 它看不到什么

- 联系人、对话、大模型和接口的密钥。你自己写在脚本里的称呼，它读脚本时看得到。
- 由消息触发的运行，只告诉它时间和成不成功，参数和输出不给。
- 脚本文件夹以外的文件。只认文件名，不接受路径。

要注意的是，这些限制管的是上面这些工具。**试运行会以你的身份真的执行脚本里的命令**，脚本能读到的它就能读到，和你自己在终端里运行一样；给过 BubbleShell 完全磁盘访问权限的话，脚本也有。所以它要试运行时，先看一眼内容再同意。多数 AI 工具默认每次都会问你，不要对 `try_script` 选"总是允许"。

想在 BubbleShell 这边也把一道关，在脚本的页面里打开"自动运行前先问我"，AI 每次试运行它都会先在 Mac 上弹窗问你。

## 试运行时哪些是真的

命令都是真的：删文件、改设置、联网、问大模型。只有这几样会影响别人或者以后的事不真的做，改成告诉 AI 本来要做什么：

- `bubble send`：不发，写明要发给谁、发什么。
- `bubble ask`、`bubble confirm`：不弹窗，用 AI 准备好的回答；没准备的，当作没等到回答。
- `bubble remind`、`bubble mute`、`bubble unmute`：不设提醒，不开关免打扰。

试运行时 `BUBBLE_RUN` 是 `trial`，历史里标着"AI 试运行"。

## 改乱了怎么办

AI 每次新建和修改，都会记在这个脚本的历史里，写明是哪个工具改的。点开那一条，点"在编辑器里换回来"，看过再保存。每个脚本留最近 50 次修改之前的内容，和历史一起到期。

你在编辑器或别处改过、AI 不知道的时候，它的修改会被拒绝，要重新读过再改。

已经设了定时、消息或面板的脚本，AI 改完马上生效，下次就按新的运行。

## 用网页聊天写

不支持 MCP 的网页聊天，在 设置 > MCP 里点"拷贝完整说明"，贴给它，再说你要什么。它给的脚本要自己贴进来。说明上写着版本，更新 BubbleShell 以后要重新拷贝。
