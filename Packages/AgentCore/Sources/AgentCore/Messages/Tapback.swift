import Foundation

/// 在一条消息上点表情的一次动作：点上、换一个，或者取消。"信息"的数据库里每次记一行。
public struct Tapback: Equatable, Sendable {
    /// 数据库里的编号：2000 起是点上，3000 起是取消同一种，1000 是把贴纸放到消息上。
    public var type: Int
    /// 自选的表情，只有 2006 和 3006 才有。
    public var emoji: String?
    public var isMine: Bool
    /// 对方的地址。
    public var sender: String?

    public init(type: Int, emoji: String? = nil, isMine: Bool, sender: String? = nil) {
        self.type = type
        self.emoji = emoji
        self.isMine = isMine
        self.sender = sender
    }

    /// 用来在 SQL 里挑出它们。其他编号是投票、小程序之类的，与这里无关。
    static let types = [1000] + Array(2000...2007) + Array(3000...3007)

    fileprivate var isRemoval: Bool { type >= 3000 }
    fileprivate var isPlacedSticker: Bool { type == 1000 }

    /// 显示成什么。nil 是贴纸，它是一张图片，不是文字。
    fileprivate var symbol: String? {
        switch type % 1000 {
        case 0: return isPlacedSticker ? nil : "❤️"
        case 1: return "👍"
        case 2: return "👎"
        case 3: return "😂"
        case 4: return "‼️"
        case 5: return "❓"
        case 6: return emoji
        default: return nil
        }
    }

    fileprivate func cancels(_ other: Tapback) -> Bool {
        isRemoval && type - 1000 == other.type && (emoji == nil || emoji == other.emoji)
    }
}

/// 现在贴在一条消息上的一个表情。
public struct Reaction: Codable, Hashable, Sendable {
    /// nil 是贴纸。
    public var emoji: String?
    /// 在这台 Mac 登录的账号点的，不是对方点的。
    public var isMine: Bool

    public init(emoji: String?, isMine: Bool) {
        self.emoji = emoji
        self.isMine = isMine
    }

    /// 按先后走一遍，得出现在还在的。每个人在一条消息上只有一个表情，后点的换掉先点的；放上去的贴纸另算。
    static func current(after tapbacks: [Tapback]) -> [Reaction] {
        var kept: [Tapback] = []
        for tapback in tapbacks {
            let isSame = { (other: Tapback) in other.isMine == tapback.isMine && other.isPlacedSticker == tapback.isPlacedSticker }
            if tapback.isRemoval {
                kept.removeAll { isSame($0) && tapback.cancels($0) }
            } else {
                kept.removeAll(where: isSame)
                kept.append(tapback)
            }
        }
        return kept.map { Reaction(emoji: $0.symbol, isMine: $0.isMine) }
    }
}

/// "信息"里存着的一条文字消息，用来找出历史里的那条是哪一条。
public struct StoredMessage: Equatable, Sendable {
    public var guid: String
    public var text: String
    public var isMine: Bool
    public var date: Date

    public init(guid: String, text: String, isMine: Bool, date: Date) {
        self.guid = guid
        self.text = text
        self.isMine = isMine
        self.date = date
    }
}
