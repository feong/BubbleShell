import Foundation

/// 新版 macOS 常常不写 message.text，正文只在 attributedBody 里，
/// 格式是老式的 typedstream。这里只取出第一段字符串，也就是正文。
///
/// 系统自带的 NSUnarchiver 能解这种格式，但它遇到坏数据会直接让程序崩溃，
/// 而这里的数据来自别人发的消息，所以自己解析，越界就返回 nil。
public enum AttributedBodyDecoder {
    private static let classMarker = Array("NSString".utf8)

    public static func text(from data: Data) -> String? {
        let bytes = [UInt8](data)
        guard let markerEnd = endOfFirst(classMarker, in: bytes) else { return nil }

        // 类名后面是几个类型字节，然后是 '+'（0x2B），再后面是长度和 UTF-8 正文。
        let searchEnd = min(markerEnd + 24, bytes.count)
        guard markerEnd < searchEnd,
              let plus = bytes[markerEnd..<searchEnd].firstIndex(of: 0x2B)
        else { return nil }

        var index = plus + 1
        guard let length = readLength(bytes, &index),
              length > 0, length <= bytes.count - index
        else { return nil }
        return String(bytes: bytes[index..<(index + length)], encoding: .utf8)
    }

    /// 小于 0x80 的单字节就是长度；0x81 后面跟 2 字节，0x82 后面跟 4 字节，都是小端。
    private static func readLength(_ bytes: [UInt8], _ index: inout Int) -> Int? {
        guard index < bytes.count else { return nil }
        let tag = bytes[index]
        index += 1
        let width: Int
        switch tag {
        case 0x00..<0x80: return Int(tag)
        case 0x81: width = 2
        case 0x82: width = 4
        default: return nil
        }
        guard width <= bytes.count - index else { return nil }
        var value = 0
        for offset in 0..<width { value |= Int(bytes[index + offset]) << (8 * offset) }
        index += width
        return value
    }

    private static func endOfFirst(_ pattern: [UInt8], in bytes: [UInt8]) -> Int? {
        guard bytes.count >= pattern.count else { return nil }
        for start in 0...(bytes.count - pattern.count) where bytes[start] == pattern[0] {
            if bytes[start..<(start + pattern.count)].elementsEqual(pattern) { return start + pattern.count }
        }
        return nil
    }
}

public enum MessageText {
    /// 去掉附件占位符，修剪首尾空白。
    public static func clean(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\u{FFFC}", with: "")
            .replacingOccurrences(of: "\u{FFFD}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
