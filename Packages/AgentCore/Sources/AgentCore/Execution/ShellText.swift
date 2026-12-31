import Foundation

public enum ShellText {
    /// iPhone 键盘的"智能标点"会改掉引号和连字符，命令会因此出错。这里换回来。
    public static func undoSmartPunctuation(_ text: String) -> String {
        var result = text
        let replacements: [(String, String)] = [
            ("\u{201C}", "\""), ("\u{201D}", "\""), ("\u{201E}", "\""),
            ("\u{2018}", "'"), ("\u{2019}", "'"), ("\u{201A}", "'"),
            ("\u{2014}", "--"), ("\u{2013}", "-"),
            ("\u{2026}", "..."),
            ("\u{00A0}", " "), ("\u{3000}", " ")
        ]
        for (from, to) in replacements { result = result.replacingOccurrences(of: from, with: to) }
        return result
    }

    /// 去掉终端的颜色和光标控制符。
    public static func stripControlSequences(_ text: String) -> String {
        var result = text.replacingOccurrences(
            of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression
        )
        result = result.replacingOccurrences(of: "\r\n", with: "\n")
        return String(String.UnicodeScalarView(result.unicodeScalars.filter { scalar in
            scalar == "\n" || scalar == "\t" || scalar.value >= 0x20 && scalar.value != 0x7F
        }))
    }

    /// 含空格或引号的参数加上引号，splitArguments 能原样切回来。
    public static func quote(_ argument: String) -> String {
        let special: Set<Character> = ["\"", "'", "\\"]
        guard argument.isEmpty || argument.contains(where: { $0.isWhitespace || special.contains($0) }) else { return argument }
        let escaped = argument.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    /// 贴进终端以后，正好还是这一个参数，里面有空格、$ 和引号都不怕。
    public static func shellQuote(_ argument: String) -> String {
        let isPlain = !argument.isEmpty && argument.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar) || "/._-+=:,@%".unicodeScalars.contains(scalar)
        }
        return isPlain ? argument : "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 按空格切参数，支持单双引号和反斜杠。引号没有配对时返回 nil。
    public static func splitArguments(_ text: String) -> [String]? {
        var arguments: [String] = []
        var current = ""
        var hasCurrent = false
        var quote: Character?
        var escaped = false
        for character in text {
            if escaped {
                current.append(character)
                escaped = false
            } else if character == "\\" && quote != "'" {
                escaped = true
                hasCurrent = true
            } else if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                hasCurrent = true
            } else if character.isWhitespace {
                if hasCurrent { arguments.append(current) }
                current = ""
                hasCurrent = false
            } else {
                current.append(character)
                hasCurrent = true
            }
        }
        guard quote == nil, !escaped else { return nil }
        if hasCurrent { arguments.append(current) }
        return arguments
    }
}
