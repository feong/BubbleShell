import Foundation

extension KeyedDecodingContainer {
    /// 设置文件里没有的项用默认值，这样以后加新设置时旧文件照样能读。
    func value<Value: Decodable>(_ key: Key, or fallback: Value) throws -> Value {
        try decodeIfPresent(Value.self, forKey: key) ?? fallback
    }
}
