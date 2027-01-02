import Foundation

/// 给 AI 看的写脚本说明。正文就是 docs 里的《写脚本》和《画卡片》，加上《接口说明》里运行脚本那一节，打包在 app 里，所以总和这一版对得上。
public struct AgentGuide: Sendable {
    /// 连上 MCP 时先告诉对方的话。
    static let instructions = """
    BubbleShell 是 Mac 上的脚本管理器：脚本可以手动、定时、收到 iMessage 时、被局域网里的设备触发时运行，也可以把结果画成面板上的卡片。用这里的工具写、改、试运行脚本。

    步骤：先用 read_guide 读说明，用 list_scripts 看已经有什么。写好先用 try_script 的 content 试，没问题再 create_script 或 update_script 保存。改以前先 read_script。

    try_script 会在用户的 Mac 上真的执行命令，会删改东西、花钱或影响别人的，先问用户。联系人、消息记录、密钥都看不到，也不要写脚本去读。设置项填什么、定时、收不收 iMessage、谁能用、允不允许外部接口触发，只能由用户自己在 BubbleShell 里点开脚本来设，写完告诉用户要填什么、设什么。画卡片的，请用户点一次“运行”，它就会出现在面板上，试运行的不算。
    """

    /// 没有工具可用的网页聊天，先看这一段。
    private static let introduction = """
    你在帮用户写 BubbleShell 的脚本。BubbleShell 是 Mac 上的脚本管理器：脚本可以手动、定时、收到 iMessage 时、被局域网里的设备触发时运行，也可以把结果画成面板上的卡片。

    一次给一个完整的文件，写明文件名，例如 `备份.sh`。用户会在 BubbleShell 的“脚本”页点右上角的加号新建，把内容贴进去，再点“试运行”。最后告诉用户要在这个脚本的页面里填什么设置、设什么：定时、收不收 iMessage、谁能用、允不允许外部接口触发。画卡片的，存好以后点一次“运行”就会出现在面板上。
    """

    private static let rules = """
    写的时候注意：

    - 第一行写解释器，例如 `#!/bin/bash`。接着的第一行注释是说明，会显示在列表里。需要的参数用 `@param` 声明。
    - 用户以后可能想改的（间隔、数量、文件夹、开关、密钥），用 `@setting` 声明，不要写死，也不要让用户去改代码。能有默认值的都写上 `default=`。密钥声明成 `secret`，不要写在脚本里。
    - 要让用户发 iMessage 来运行的，用 `@command` 声明命令，一行一个，名字不能和别的脚本重复。能做几件事的，每个子命令也写一行，带上作用和好记的别名。
    - 要隔一段时间做一次的，不要在脚本里循环等待。声明一个 `duration` 的设置项，请用户加一条跟着它的定时。隔一会儿看一眼的，没事时用 `bubble next 5m` 推迟下一次。临时盯一会儿、等一件事做完、失败了重试，不用定时，脚本自己用 `bubble next 1m 参数` 约下一次，做完了就不再约。
    - Home Assistant、NAS 这些设备知道什么时候该运行的，不要用定时反复查，让它们来触发，写法见后面的“运行脚本”。告诉用户在脚本的页面上打开“允许外部接口触发”，再把调用的写法给用户。
    - 要给人看的结果打印到标准输出。出错时打印原因，用不是 0 的退出码退出。
    - 不能等键盘输入，要问用户就用 `bubble ask`。
    - 尽量用 macOS 自带的命令，要另外安装的先告诉用户。自带的 bash 是 3.2 版：没有关联数组和 `${变量,,}`，变量后面紧跟中文时写成 `${变量}`。
    - 会删改文件、花钱或发消息给别人的，先告诉用户。
    """

    public let version: String
    /// 贴给网页聊天的。
    public let text: String
    /// 给接上 MCP 的，它有工具，不用教它怎么让用户贴。
    let textForTools: String

    /// 几篇的内容，都是 Markdown。api 是接口说明的全文，只用里面运行脚本那一节。
    public init(version: String, scripts: String, cards: String, api: String) {
        self.version = version
        let title = "# 给 BubbleShell 写脚本（\(version) 版）"
        let rest = [Self.rules, Self.body(scripts), Self.body(cards), Self.body(Self.section("运行脚本", of: api))]
        text = ([title, Self.introduction] + rest).joined(separator: "\n\n") + "\n"
        textForTools = ([title] + rest).joined(separator: "\n\n") + "\n"
    }

    /// 从文件夹里读，里面有 脚本.md、卡片.md 和 接口.md。
    public init(version: String, folder: URL) throws {
        func read(_ name: String) throws -> String { try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) }
        self.init(version: version, scripts: try read("脚本.md"), cards: try read("卡片.md"), api: try read("接口.md"))
    }

    /// 一个二级标题下面的全部内容，标题升一级，和另外两篇对齐。
    private static func section(_ title: String, of markdown: String) -> String {
        var isCode = false
        var lines: [String]?
        for line in markdown.components(separatedBy: "\n") {
            if line.hasPrefix("```") { isCode.toggle() }
            if !isCode, line.hasPrefix("## ") {
                guard lines == nil else { break }
                if line == "## \(title)" { lines = ["# \(title)"] }
            } else if lines != nil {
                lines?.append(!isCode && line.hasPrefix("##") ? String(line.dropFirst()) : line)
            }
        }
        return (lines ?? []).joined(separator: "\n")
    }

    /// 标题降一级，指向别的文件的链接只留文字。代码块里的 # 是注释，不动。
    private static func body(_ markdown: String) -> String {
        var isCode = false
        return markdown.trimmingCharacters(in: .newlines).components(separatedBy: "\n").map { line in
            if line.hasPrefix("```") { isCode.toggle() }
            guard !isCode else { return line }
            let plain = line.replacingOccurrences(of: #"\[([^\]]+)\]\((?!https?:)[^)]+\)"#, with: "$1", options: .regularExpression)
            return plain.hasPrefix("#") ? "#" + plain : plain
        }.joined(separator: "\n")
    }
}
