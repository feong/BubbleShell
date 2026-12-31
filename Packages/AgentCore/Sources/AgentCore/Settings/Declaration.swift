import Foundation

/// @param 和 @setting 后面的内容，两种写法一样：名字 类型 问题 选项 default=… optional
struct Declaration {
    var name: String
    /// 小写的类型，没写就是 nil。
    var type: String?
    /// 问题和选项。
    private var plain: [String] = []
    var defaultAnswer: String?
    var isOptional = false

    /// 选项最多列多少个。
    private static let maximumOptions = 50

    init(_ line: String) throws {
        guard var words = ShellText.splitArguments(line) else { throw ReasonError("引号没有配对") }
        guard let name = words.first, !name.isEmpty else { throw ReasonError("没写名字") }
        self.name = name
        words.removeFirst()
        // 第二个词带中文或空格时，是省了类型直接写的问题。
        if let word = words.first?.lowercased(), !Self.isQuestion(word) {
            type = word
            words.removeFirst()
        }
        for word in words {
            if word == "optional" {
                isOptional = true
            } else if word.hasPrefix("default=") {
                defaultAnswer = String(word.dropFirst("default=".count))
            } else {
                plain.append(word)
            }
        }
    }

    private static func isQuestion(_ word: String) -> Bool {
        word.hasPrefix("default=") || word == "optional" || word.contains { !$0.isASCII || $0.isWhitespace }
    }

    /// 问的话，没写就用名字。只有 choice 后面跟着选项，其他类型的问题里有空格也没关系。
    var question: String {
        let text = type == "choice" ? plain.first ?? "" : plain.joined(separator: " ")
        return text.isEmpty ? name : text
    }

    func options() throws -> [String] {
        let options = Array(plain.dropFirst().prefix(Self.maximumOptions))
        guard options.count > 1 else { throw ReasonError("choice 要在问题后面写至少两个选项") }
        return options
    }
}
