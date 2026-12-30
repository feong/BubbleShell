import Foundation

public enum ScriptLanguage: String, CaseIterable, Sendable {
    case shell, python, ruby, javaScript, appleScript, plain

    /// 先看开头的 #!，再看扩展名。
    public init(fileName: String, firstLine: String) {
        if firstLine.hasPrefix("#!") {
            let known: [(String, ScriptLanguage)] = [
                ("python", .python), ("ruby", .ruby), ("node", .javaScript), ("JavaScript", .javaScript), ("osascript", .appleScript), ("sh", .shell)
            ]
            if let match = known.first(where: { firstLine.contains($0.0) }) {
                self = match.1
                return
            }
        }
        switch (fileName as NSString).pathExtension.lowercased() {
        case "sh", "bash", "zsh", "command": self = .shell
        case "py": self = .python
        case "rb": self = .ruby
        case "js", "mjs": self = .javaScript
        case "applescript": self = .appleScript
        default: self = .plain
        }
    }

    public var title: String {
        switch self {
        case .shell: return "Shell"
        case .python: return "Python"
        case .ruby: return "Ruby"
        case .javaScript: return "JavaScript"
        case .appleScript: return "AppleScript"
        case .plain: return "纯文本"
        }
    }

    /// 选中几行按 ⌘/ 时，加在每行前面的注释符号。
    public var commentMarker: String {
        switch self {
        case .javaScript: return "//"
        case .appleScript: return "--"
        default: return "#"
        }
    }

    fileprivate var comment: String? {
        switch self {
        // Shell 里 # 要在开头或空白后面才是注释，${#x} 和 $# 不是。
        case .shell: return #"(?:(?<=\s)|(?<=^)|(?<=;))#[^\n]*"#
        case .python, .ruby: return #"#[^\n]*"#
        case .javaScript: return #"//[^\n]*|/\*[\s\S]*?(?:\*/|\z)"#
        case .appleScript: return #"--[^\n]*|\(\*[\s\S]*?(?:\*\)|\z)"#
        case .plain: return nil
        }
    }

    fileprivate var string: String? {
        let double = #""(?:\\[\s\S]|[^"\\])*(?:"|\z)"#
        switch self {
        case .shell: return double + #"|'[^']*(?:'|\z)"#
        case .python: return #""{3}[\s\S]*?(?:"{3}|\z)|'{3}[\s\S]*?(?:'{3}|\z)|"(?:\\.|[^"\\\n])*"?|'(?:\\.|[^'\\\n])*'?"#
        case .ruby: return double + #"|'(?:\\[\s\S]|[^'\\])*(?:'|\z)"#
        case .javaScript: return #""(?:\\.|[^"\\\n])*"?|'(?:\\.|[^'\\\n])*'?|`(?:\\[\s\S]|[^`\\])*(?:`|\z)"#
        case .appleScript: return double
        case .plain: return nil
        }
    }

    fileprivate var variable: String? {
        switch self {
        case .shell: return #"\$(?:\{[^}\n]*\}|[A-Za-z_][A-Za-z0-9_]*|[0-9@*#?$!-])"#
        case .ruby: return #"(?:@@?|\$)[A-Za-z_][A-Za-z0-9_]*"#
        default: return nil
        }
    }

    fileprivate var keywords: String {
        switch self {
        case .shell:
            return "if then else elif fi for while until do done case esac in function return exit local export readonly declare set unset shift source trap eval exec echo printf read cd break continue"
        case .python:
            return "False None True and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or pass raise return try while with yield print match case"
        case .ruby:
            return "BEGIN END alias and begin break case class def defined? do else elsif end ensure false for if in module next nil not or redo rescue retry return self super then true undef unless until when while yield puts require"
        case .javaScript:
            return "async await break case catch class const continue debugger default delete do else export extends false finally for function if import in instanceof let new null of return static super switch this throw true try typeof undefined var void while with yield"
        case .appleScript:
            return "tell end to of on run return set get if then else repeat with from in as my its it not and or true false try error application activate do shell script display dialog delay count every whose exit considering ignoring property global local"
        case .plain:
            return ""
        }
    }
}

/// 给代码分颜色。只看单个词和字符串，不做语法分析，够看清楚就行。
public struct SyntaxHighlighter: Sendable {
    public enum Kind: String, CaseIterable, Sendable { case comment, string, variable, number, keyword }

    public struct Token: Equatable, Sendable {
        public var kind: Kind
        public var range: NSRange
    }

    private let expression: NSRegularExpression?

    public init(_ language: ScriptLanguage) {
        guard language != .plain else {
            expression = nil
            return
        }
        // 从左到右，谁先出现就是谁，所以字符串里的 # 不会被当成注释。
        var parts: [String] = []
        if let comment = language.comment { parts.append("(?<comment>\(comment))") }
        if let string = language.string { parts.append("(?<string>\(string))") }
        if let variable = language.variable { parts.append("(?<variable>\(variable))") }
        parts.append(#"(?<number>(?<![\w.])(?:0[xX][0-9A-Fa-f]+|[0-9]+(?:\.[0-9]+)?)(?!\w))"#)
        let words = language.keywords.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
        parts.append(#"(?<keyword>(?<![\w$.-])(?:\#(words.joined(separator: "|")))(?![\w-]))"#)
        expression = try? NSRegularExpression(pattern: parts.joined(separator: "|"), options: [.anchorsMatchLines])
    }

    public func tokens(in text: String) -> [Token] {
        guard let expression else { return [] }
        let kinds = Kind.allCases
        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard match.range.length > 0 else { return nil }
            let kind = kinds.first { expression.pattern.contains("?<\($0.rawValue)>") && match.range(withName: $0.rawValue).location != NSNotFound }
            return kind.map { Token(kind: $0, range: match.range) }
        }
    }
}
