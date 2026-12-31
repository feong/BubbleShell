import Foundation

public enum ScriptDocumentError: LocalizedError, Equatable {
    /// 打开以后，文件在别处被改过。
    case changedOnDisk
    case removed
    case unreadable(String)
    case cannotEncode

    public var errorDescription: String? {
        switch self {
        case .changedOnDisk: return "这个文件在别处改过，和打开时不一样了。"
        case .removed: return "这个文件已经不在原来的位置了。"
        case .unreadable(let reason): return reason
        case .cannotEncode: return "有些字用文件原来的编码存不了。"
        }
    }
}

/// 在编辑器里打开的一个脚本。保存时保留原来的编码、换行方式和执行权限，在别处改过时不会悄悄盖掉。
public struct ScriptDocument: Equatable, Sendable {
    private static let maximumBytes = 2_000_000
    private static let byteOrderMark = Data([0xEF, 0xBB, 0xBF])
    private static let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
    ))

    public let url: URL
    /// 最近一次读到或存下的内容，换行统一成 \n。
    public private(set) var savedText: String
    private(set) var savedData: Data
    private let encoding: String.Encoding
    private let hasByteOrderMark: Bool
    private let usesCRLF: Bool

    public init(opening url: URL) throws {
        guard let data = try? Data(contentsOf: url) else {
            throw FileManager.default.fileExists(atPath: url.path)
                ? ScriptDocumentError.unreadable("读不了这个文件，可能没有权限。") : ScriptDocumentError.removed
        }
        guard data.count <= Self.maximumBytes else { throw ScriptDocumentError.unreadable("文件太大，请用别的编辑器打开。") }
        let isUTF16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        guard isUTF16 || !data.contains(0) else { throw ScriptDocumentError.unreadable("这不是文字文件，不能在这里编辑。") }

        hasByteOrderMark = data.starts(with: Self.byteOrderMark)
        let body = hasByteOrderMark ? data.dropFirst(Self.byteOrderMark.count) : data
        let candidates: [String.Encoding] = isUTF16 ? [.utf16] : [.utf8, Self.gb18030]
        guard let (encoding, text) = candidates.lazy.compactMap({ candidate in
            String(data: body, encoding: candidate).map { (candidate, $0) }
        }).first else { throw ScriptDocumentError.unreadable("认不出这个文件的文字编码。") }

        self.url = url
        self.encoding = encoding
        usesCRLF = text.contains("\r\n")
        savedText = text.replacingOccurrences(of: "\r\n", with: "\n")
        savedData = data
    }

    /// 和打开（或上次保存）时比，文件在别处变过没有。删掉了也算。
    public var hasChangedOnDisk: Bool { (try? Data(contentsOf: url)) != savedData }

    /// overwriting 为 true 时，在别处改过也照样盖掉，由用户确认过才传。
    public mutating func save(_ text: String, overwriting: Bool = false) throws {
        // 脚本可能是指向别处的替身，要写进它指的那个文件，不能把链接换掉。
        let target = url.resolvingSymlinksInPath()
        let manager = FileManager.default
        let current = try? Data(contentsOf: target)
        if !overwriting {
            guard current != nil else { throw ScriptDocumentError.removed }
            guard current == savedData else { throw ScriptDocumentError.changedOnDisk }
        }
        let data = try encode(text)
        let permissions = try? manager.attributesOfItem(atPath: target.path)[.posixPermissions]

        if current == nil {
            try data.write(to: target, options: .atomic)
        } else {
            // 先写好旁边的临时文件再换过去，写到一半出错也不会弄坏原来的。
            let temporary = target.deletingLastPathComponent().appendingPathComponent(".保存中-\(UUID().uuidString)")
            defer { try? manager.removeItem(at: temporary) }
            try data.write(to: temporary)
            _ = try manager.replaceItemAt(target, withItemAt: temporary)
        }
        try manager.setAttributes([.posixPermissions: permissions ?? 0o700], ofItemAtPath: target.path)
        savedText = text
        savedData = data
    }

    /// 按原来的编码和换行方式变回文件内容，试运行时也用它。
    public func encode(_ text: String) throws -> Data {
        let body = usesCRLF ? text.replacingOccurrences(of: "\n", with: "\r\n") : text
        guard let data = body.data(using: encoding) else { throw ScriptDocumentError.cannotEncode }
        return hasByteOrderMark ? Self.byteOrderMark + data : data
    }
}
