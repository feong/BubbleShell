import Foundation

/// 脚本开头用 @param 声明的一个参数。运行时缺了就问，按声明的顺序传给脚本。
public struct ScriptParameter: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        case text
        case number
        case choice([String])
        case yesNo
    }

    public var id: String { name }
    public var name: String
    public var kind: Kind
    /// 问的话，没写就用参数名。
    public var question: String
    /// 有默认值的不会问。
    public var defaultValue: String?
    /// 可以不填的不会问，没填时传空文字。
    public var isOptional: Bool

    public init(name: String, kind: Kind = .text, question: String? = nil, defaultValue: String? = nil, isOptional: Bool = false) {
        self.name = name
        self.kind = kind
        self.question = question ?? name
        self.defaultValue = defaultValue
        self.isOptional = isOptional
    }

    /// 没给值时用什么。nil 表示必须问。
    public var fallback: String? { defaultValue ?? (isOptional ? "" : nil) }

    public static let yes = "yes"
    public static let no = "no"

    /// 把用户的回答变成传给脚本的值。不合适时抛出原因。
    public func value(from answer: String) throws -> String {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .text:
            return text
        case .number:
            let digits = (text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text).replacingOccurrences(of: ",", with: "")
            guard let number = Double(digits), number.isFinite else { throw ReasonError("要一个数字，例如 7。") }
            return digits
        case .choice(let options):
            if let exact = options.first(where: { $0.caseInsensitiveCompare(text) == .orderedSame }) { return exact }
            let digits = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
            if let number = Int(digits), options.indices.contains(number - 1) { return options[number - 1] }
            throw ReasonError("要从这几个里选：\(options.joined(separator: "、"))。")
        case .yesNo:
            guard let answer = YesNo.read(text) else { throw ReasonError("要回答“是”或“否”。") }
            return answer ? Self.yes : Self.no
        }
    }

    /// 读 @param 后面的内容，例如：folder choice "备份哪个文件夹？" 文稿 照片 桌面 default=文稿
    static func parse(_ line: String) throws -> ScriptParameter {
        let declaration = try Declaration(line)
        var parameter = ScriptParameter(name: declaration.name, question: declaration.question, isOptional: declaration.isOptional)
        switch declaration.type {
        case nil, "text": parameter.kind = .text
        case "number": parameter.kind = .number
        case "choice": parameter.kind = .choice(try declaration.options())
        case "yesno": parameter.kind = .yesNo
        case "duration", "folder", "secret": throw ReasonError("“\(declaration.type ?? "")”只能用在 @setting 上")
        case let type?: throw ReasonError("不认识的类型“\(type)”，可以用 text、number、choice、yesno")
        }
        if let answer = declaration.defaultAnswer {
            do { parameter.defaultValue = try parameter.value(from: answer) } catch {
                throw ReasonError("默认值不对，\(error.localizedDescription)")
            }
        }
        return parameter
    }
}

/// 从回复里认出"是"和"否"。
public enum YesNo {
    private static let yes: Set<String> = ["是", "是的", "好", "好的", "可以", "行", "对", "嗯", "确认", "确定", "同意", "运行", "执行", "y", "yes", "ok", "okay", "sure", "1"]
    private static let no: Set<String> = ["否", "不", "不是", "不要", "不用", "不行", "不可以", "别", "取消", "算了", "n", "no", "cancel", "0", "2"]

    /// 只有 👍 或者只有 👎，不管肤色和点了几个。
    static func thumb(_ text: String) -> Bool? {
        let symbols = Set(text.unicodeScalars.filter { !$0.properties.isEmojiModifier && !$0.properties.isWhitespace && $0.value != 0xFE0F })
        return symbols == ["👍"] ? true : symbols == ["👎"] ? false : nil
    }

    public static func read(_ text: String) -> Bool? {
        if let thumb = thumb(text) { return thumb }
        let ignored = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        let word = (text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text).lowercased().trimmingCharacters(in: ignored)
        if yes.contains(word) { return true }
        if no.contains(word) { return false }
        return nil
    }
}
