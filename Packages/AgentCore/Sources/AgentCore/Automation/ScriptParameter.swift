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

    /// 选项最多列多少个。
    static let maximumOptions = 50

    /// 读 @param 后面的内容，例如：folder choice "备份哪个文件夹？" 文稿 照片 桌面 default=文稿
    static func parse(_ line: String) throws -> ScriptParameter {
        guard var words = ShellText.splitArguments(line) else { throw ReasonError("引号没有配对") }
        guard let name = words.first, !name.isEmpty else { throw ReasonError("没写参数名") }
        words.removeFirst()

        var parameter = ScriptParameter(name: name)
        var isChoice = false
        // 第二个词带中文或空格时，是省了类型直接写的问题。
        if let type = words.first?.lowercased(), !isQuestion(type) {
            switch type {
            case "text": parameter.kind = .text
            case "number": parameter.kind = .number
            case "choice": isChoice = true
            case "yesno": parameter.kind = .yesNo
            default: throw ReasonError("不认识的类型“\(type)”，可以用 text、number、choice、yesno")
            }
            words.removeFirst()
        }

        var plain: [String] = []
        var defaultAnswer: String?
        for word in words {
            if word == "optional" {
                parameter.isOptional = true
            } else if word.hasPrefix("default=") {
                defaultAnswer = String(word.dropFirst("default=".count))
            } else {
                plain.append(word)
            }
        }
        // 只有 choice 后面跟着选项，其他类型的问题里有空格也没关系。
        let question = isChoice ? plain.first ?? "" : plain.joined(separator: " ")
        if !question.isEmpty { parameter.question = question }
        if isChoice {
            let options = Array(plain.dropFirst().prefix(maximumOptions))
            guard options.count > 1 else { throw ReasonError("choice 要在问题后面写至少两个选项") }
            parameter.kind = .choice(options)
        }
        if let defaultAnswer {
            do { parameter.defaultValue = try parameter.value(from: defaultAnswer) } catch {
                throw ReasonError("默认值不对，\(error.localizedDescription)")
            }
        }
        return parameter
    }
}

private extension ScriptParameter {
    static func isQuestion(_ word: String) -> Bool {
        word.hasPrefix("default=") || word == "optional" || word.contains { !$0.isASCII || $0.isWhitespace }
    }
}

/// 从回复里认出"是"和"否"。
public enum YesNo {
    private static let yes: Set<String> = ["是", "是的", "好", "好的", "可以", "行", "对", "嗯", "确认", "确定", "同意", "运行", "执行", "y", "yes", "ok", "okay", "sure", "1"]
    private static let no: Set<String> = ["否", "不", "不是", "不要", "不用", "不行", "不可以", "别", "取消", "算了", "n", "no", "cancel", "0", "2"]

    public static func read(_ text: String) -> Bool? {
        let ignored = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        let word = (text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text).lowercased().trimmingCharacters(in: ignored)
        if yes.contains(word) { return true }
        if no.contains(word) { return false }
        return nil
    }
}
