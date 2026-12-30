import Foundation

/// 判断来访地址是不是局域网里的。
public enum LANPolicy {
    public static func isAllowed(_ address: [UInt8], allowsLAN: Bool, interfaces: [NetworkInterface]) -> Bool {
        let bytes = unmapped(address)
        if isLoopback(bytes) { return true }
        guard allowsLAN else { return false }
        return isPrivate(bytes) || interfaces.contains { sharesSubnet(bytes, with: $0) }
    }

    /// ::ffff:192.168.1.5 这种写法其实是 IPv4。
    static func unmapped(_ bytes: [UInt8]) -> [UInt8] {
        let prefix = [UInt8](repeating: 0, count: 10) + [0xFF, 0xFF]
        return bytes.count == 16 && Array(bytes[0..<12]) == prefix ? Array(bytes[12...]) : bytes
    }

    static func isLoopback(_ bytes: [UInt8]) -> Bool {
        if bytes.count == 4 { return bytes[0] == 127 }
        return bytes.count == 16 && bytes[0..<15].allSatisfy { $0 == 0 } && bytes[15] == 1
    }

    static func isPrivate(_ bytes: [UInt8]) -> Bool {
        if bytes.count == 4 {
            switch (bytes[0], bytes[1]) {
            case (10, _), (192, 168), (169, 254): return true
            case (172, 16...31): return true
            default: return false
            }
        }
        guard bytes.count == 16 else { return false }
        let isUniqueLocal = bytes[0] & 0xFE == 0xFC
        let isLinkLocal = bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80
        return isUniqueLocal || isLinkLocal
    }

    /// 家里的设备也可能用公网 IPv6 地址互访，这时看是不是和这台 Mac 在同一个网段。
    static func sharesSubnet(_ bytes: [UInt8], with interface: NetworkInterface) -> Bool {
        let own = interface.addressBytes
        let mask = interface.maskBytes
        guard !interface.isLoopback, own.count == bytes.count, mask.count == bytes.count else { return false }
        // 掩码太宽（IPv4 小于 /16，IPv6 小于 /48）多半是 VPN，不算局域网。
        let bits = mask.reduce(0) { $0 + $1.nonzeroBitCount }
        guard bits >= (bytes.count == 4 ? 16 : 48) else { return false }
        return zip(zip(bytes, own), mask).allSatisfy { pair, maskByte in pair.0 & maskByte == pair.1 & maskByte }
    }
}
