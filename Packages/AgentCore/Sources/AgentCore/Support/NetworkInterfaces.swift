import Darwin
import Foundation

public struct NetworkInterface: Equatable, Sendable {
    public var name: String
    public var address: String
    public var isLoopback: Bool
    /// 地址和掩码的原始字节，IPv4 是 4 字节，IPv6 是 16 字节。
    public var addressBytes: [UInt8]
    public var maskBytes: [UInt8]
}

public enum NetworkInterfaces {
    /// 当前启用的网络接口。
    public static func current() -> [NetworkInterface] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }

        var result: [NetworkInterface] = []
        var next = head
        while let pointer = next {
            let item = pointer.pointee
            next = item.ifa_next
            let flags = Int32(bitPattern: item.ifa_flags)
            guard flags & IFF_UP != 0, let address = item.ifa_addr, let bytes = Self.bytes(of: address) else { continue }

            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(
                address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST
            ) == 0 else { continue }

            result.append(NetworkInterface(
                name: String(cString: item.ifa_name),
                address: String(cString: buffer),
                isLoopback: flags & IFF_LOOPBACK != 0,
                addressBytes: bytes,
                maskBytes: item.ifa_netmask.flatMap { Self.bytes(of: $0, family: address.pointee.sa_family) } ?? []
            ))
        }
        return result
    }

    /// 掩码的长度字段可能比完整地址短，缺的部分是 0，所以按实际长度读。
    private static func bytes(of address: UnsafeMutablePointer<sockaddr>, family: sa_family_t? = nil) -> [UInt8]? {
        let range: Range<Int>
        switch Int32(family ?? address.pointee.sa_family) {
        case AF_INET: range = 4..<8
        case AF_INET6: range = 8..<24
        default: return nil
        }
        let raw = UnsafeRawBufferPointer(start: address, count: Int(address.pointee.sa_len))
        return range.map { $0 < raw.count ? raw[$0] : 0 }
    }
}
