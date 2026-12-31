import AgentCore
import Foundation

extension RunRecord {
    /// "0.3 秒""3 分 12 秒"。还没跑完的没有。
    var durationText: String? {
        guard let duration else { return nil }
        let seconds = Int(duration.rounded())
        switch duration {
        case ..<10: return String(format: "%.1f 秒", duration)
        case ..<60: return "\(seconds) 秒"
        case ..<3600: return "\(seconds / 60) 分 \(seconds % 60) 秒"
        default: return "\(seconds / 3600) 小时 \(seconds % 3600 / 60) 分"
        }
    }
}
