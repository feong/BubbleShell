import Foundation

public enum ReplySplitter {
    /// 按长度切一段，尽量在换行处断开。返回这一段和剩下的。
    public static func split(_ text: String, limit: Int) -> (head: String, rest: String?) {
        guard limit > 0, text.count > limit else { return (text, nil) }
        let hardEnd = text.index(text.startIndex, offsetBy: limit)
        var end = hardEnd
        // 换行离得太远就不迁就它，免得只发出很短的一段。
        if let newline = text[..<hardEnd].lastIndex(of: "\n"),
           text.distance(from: text.startIndex, to: newline) > limit / 2 {
            end = newline
        }
        let head = String(text[..<end])
        let rest = String(text[end...]).trimmingCharacters(in: .newlines)
        return (head, rest.isEmpty ? nil : rest)
    }
}
