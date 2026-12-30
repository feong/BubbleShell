import Foundation

/// 把手机号和邮箱整理成统一写法，用来做白名单比对。
///
/// 手机号必须带国家码。不带国家码的号码不会去猜，直接返回 nil：
/// 白名单决定谁能在这台 Mac 上执行命令，"看起来像"不够。
public enum HandleNormalizer {
    public static func normalize(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["tel:", "mailto:", "imessage:"] where value.lowercased().hasPrefix(prefix) {
            value = String(value.dropFirst(prefix.count))
        }
        guard !value.isEmpty else { return nil }
        return value.contains("@") ? normalizeEmail(value) : normalizePhone(value)
    }

    private static func normalizeEmail(_ value: String) -> String? {
        let email = value.lowercased()
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."),
              !parts[1].hasPrefix("."), !parts[1].hasSuffix("."),
              email.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
        else { return nil }
        return email
    }

    private static func normalizePhone(_ value: String) -> String? {
        var digits = ""
        for character in value {
            switch character {
            case "0"..."9":
                digits.append(character)
            case "+", "＋":
                guard digits.isEmpty else { return nil }
                digits.append("+")
            case " ", "-", "(", ")", ".", "\u{00A0}", "\u{2011}", "\u{202A}", "\u{202C}", "\u{2066}", "\u{2069}":
                continue
            default:
                return nil
            }
        }
        if digits.hasPrefix("00") { digits = "+" + digits.dropFirst(2) }
        guard digits.hasPrefix("+") else { return nil }
        // E.164：国家码加号码共 7 到 15 位，国家码不以 0 开头。
        let number = digits.dropFirst()
        guard (7...15).contains(number.count), number.first != "0" else { return nil }
        return digits
    }
}
