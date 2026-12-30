import AppKit
import Foundation
import IOKit.ps

public protocol SystemInspecting: Sendable {
    func summary() async -> String
    func runningApps() async -> String
    func addresses() async -> String
}

/// 查询 Mac 当前状态，全部用系统接口读取，不需要额外权限。
public struct SystemInspector: SystemInspecting {
    public init() {}

    public func summary() async -> String {
        let info = ProcessInfo.processInfo
        var lines: [String] = []
        lines.append("🖥 \(Host.current().localizedName ?? info.hostName)")
        let version = info.operatingSystemVersion
        lines.append("系统：macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)")
        lines.append("已开机：\(Self.duration(info.systemUptime))")

        var loads = [Double](repeating: 0, count: 3)
        if getloadavg(&loads, 3) == 3 {
            let text = loads.map { String(format: "%.2f", $0) }.joined(separator: " / ")
            lines.append("负载：\(text)（\(info.activeProcessorCount) 核）")
        }
        if let memory = Self.memory() {
            lines.append("内存：已用 \(Self.bytes(memory.used)) / \(Self.bytes(memory.total))")
        }
        if let disk = Self.disk() {
            lines.append("磁盘：剩余 \(Self.bytes(disk.free)) / \(Self.bytes(disk.total))")
        }
        lines.append("电源：\(Self.battery() ?? "接电源，没有电池")")
        lines.append("温度状态：\(Self.thermal(info.thermalState))")
        return lines.joined(separator: "\n")
    }

    public func runningApps() async -> String {
        let names = await MainActor.run {
            NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular }
                .map { ($0.isActive ? "▶︎ " : "· ") + ($0.localizedName ?? $0.bundleIdentifier ?? "未知") }
        }
        return names.isEmpty ? "没有打开的 app。" : names.sorted().joined(separator: "\n")
    }

    public func addresses() async -> String {
        let list = NetworkInterfaces.current()
            .filter { !$0.isLoopback && !$0.address.hasPrefix("fe80") }
            .map { "\($0.name)：\($0.address)" }
        return list.isEmpty ? "没有连上网络。" : list.joined(separator: "\n")
    }

    // MARK: 读取

    private static func memory() -> (used: Int64, total: Int64)? {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        // 和"活动监视器"的"已使用内存"口径接近：app 内存 + 联动内存 + 被压缩。
        let appPages = Int64(stats.internal_page_count) - Int64(stats.purgeable_count)
        let pages = appPages + Int64(stats.wire_count) + Int64(stats.compressor_page_count)
        return (pages * Int64(getpagesize()), Int64(ProcessInfo.processInfo.physicalMemory))
    }

    private static func disk() -> (free: Int64, total: Int64)? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        guard let values = try? home.resourceValues(forKeys: keys),
              let free = values.volumeAvailableCapacityForImportantUsage,
              let total = values.volumeTotalCapacity
        else { return nil }
        return (free, Int64(total))
    }

    private static func battery() -> String? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for source in sources {
            guard let info = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = info[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = info[kIOPSMaxCapacityKey] as? Int, maximum > 0
            else { continue }
            let percent = current * 100 / maximum
            let onPower = info[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            let charging = info[kIOPSIsChargingKey] as? Bool ?? false
            let state = charging ? "正在充电" : (onPower ? "接电源" : "用电池")
            return "\(percent)%，\(state)"
        }
        return nil
    }

    private static func thermal(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "正常"
        case .fair: return "略高"
        case .serious: return "偏高，系统在降速"
        case .critical: return "过高"
        @unknown default: return "未知"
        }
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds) / 60
        let (days, hours) = (minutes / 1440, minutes % 1440 / 60)
        if days > 0 { return "\(days) 天 \(hours) 小时" }
        if hours > 0 { return "\(hours) 小时 \(minutes % 60) 分钟" }
        return "\(minutes) 分钟"
    }

    private static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
}
