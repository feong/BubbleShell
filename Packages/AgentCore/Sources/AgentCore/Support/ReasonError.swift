import Foundation

/// 只带一句说明的错误，说明会直接给用户看。
public struct ReasonError: LocalizedError, Equatable {
    public let message: String

    public init(_ message: String) { self.message = message }

    public var errorDescription: String? { message }
}
