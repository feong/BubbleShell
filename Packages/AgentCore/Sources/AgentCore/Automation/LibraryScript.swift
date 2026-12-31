import Foundation

/// 随 app 带的脚本。放进脚本列表以后就和自己写的一样，能看、能改、能关、能删。
public struct LibraryScript: Identifiable, Equatable, Sendable {
    public enum Group: String, CaseIterable, Identifiable, Sendable {
        case messages, panel, others

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .messages: return "iMessage 指令"
            case .panel: return "面板卡片"
            case .others: return "其他"
            }
        }
    }

    public var id: String { fileName }
    public let fileName: String
    public let group: Group
    /// 放进来时怎么由消息触发，只对 iMessage 指令有用。
    public let trigger: MessageTrigger.Kind
    public let words: [String]
    /// 能用它就等于完全控制这台 Mac，放进来时是关着的，也不给任何人用。
    public let isDangerous: Bool
    /// 放进来时带一条关着的定时，间隔跟着这个设置项。
    private let follows: String?

    public var name: String { (fileName as NSString).deletingPathExtension }

    private init(
        _ fileName: String, _ group: Group, trigger: MessageTrigger.Kind = .command, words: [String] = [], isDangerous: Bool = false,
        follows: String? = nil
    ) {
        self.fileName = fileName
        self.group = group
        self.trigger = trigger
        self.words = words
        self.isDangerous = isDangerous
        self.follows = follows
    }

    public static let chat = LibraryScript("聊天.sh", .messages, trigger: .anything)

    public static let all = [
        LibraryScript("状态.sh", .messages, words: ["状态", "status"]),
        LibraryScript("进程.sh", .messages, words: ["进程", "ps"]),
        LibraryScript("提醒.sh", .messages, words: ["提醒", "remind"]),
        LibraryScript("免打扰.sh", .messages, words: ["免打扰", "mute"]),
        LibraryScript("恢复.sh", .messages, words: ["恢复", "unmute"]),
        chat,
        LibraryScript("帮助.sh", .messages, words: ["帮助", "help"]),
        LibraryScript("命令.sh", .messages, words: ["命令", "sh"], isDangerous: true),
        LibraryScript("磁盘.sh", .panel),
        LibraryScript("CPU.sh", .panel),
        LibraryScript("内存.sh", .panel),
        LibraryScript("网站状态.js", .panel),
        LibraryScript("组件一览.sh", .panel),
        LibraryScript("喝水提醒.sh", .others, follows: "EVERY"),
        LibraryScript("磁盘提醒.sh", .others),
        LibraryScript("定期备份.sh", .others, follows: "EVERY"),
        LibraryScript("备份文件夹.sh", .others),
        LibraryScript("总结剪贴板.sh", .others),
        LibraryScript("运行快捷指令.sh", .others),
        LibraryScript("截屏到桌面.sh", .others)
    ]

    public static func all(in group: Group) -> [LibraryScript] { all.filter { $0.group == group } }

    public static func named(_ fileName: String) -> LibraryScript? { all.first { $0.fileName == fileName } }

    public func content() throws -> String {
        guard let url = Bundle.module.resourceURL?.appendingPathComponent("Examples/\(fileName)"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { throw ReasonError("app 里少了“\(fileName)”，请重新下载 BubbleShell。") }
        return text
    }

    /// 刚放进来时的设置。owner 是你自己，只有你能用；没有联系人时谁都不能用。
    public func settings(owner: Contact?) -> ScriptSettings {
        var settings = ScriptSettings()
        if let follows {
            // 间隔马上会按设置项改过来，见 followSettings。
            settings.schedules = [ScriptSchedule(spec: .every(seconds: 3600), isPaused: true, follows: follows)]
        }
        guard group == .messages else { return settings }
        settings.isEnabled = !isDangerous
        settings.message = MessageTrigger(kind: trigger, words: words, allowed: isDangerous ? [] : Set([owner?.id].compactMap { $0 }))
        return settings
    }

    /// 新建"画卡片的脚本"时的开头。
    public static let cardTemplate = """
    #!/bin/bash
    # 写一句说明
    # 输出一段 JSON，BubbleShell 就把它画成卡片。能用的组件看自带的“组件一览”。
    count=$(ls ~/Desktop | wc -l | tr -d ' ')

    cat <<JSON
    {
      "title": "桌面", "icon": "macwindow", "refresh": 60,
      "items": [
        {"type": "stat", "label": "文件", "value": "$count", "note": "个"}
      ]
    }
    JSON

    """
}
