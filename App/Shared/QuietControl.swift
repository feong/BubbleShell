import AgentCore
import SwiftUI

/// 免打扰的一行：关着时选多久，开着时显示到什么时候，可以恢复。script 为 nil 时管全部。
struct QuietControl: View {
    let script: String?
    var title = "免打扰"

    @EnvironmentObject private var model: AppModel

    private var period: QuietPeriod? {
        guard let script else { return model.quiet.all }
        return model.quiet.scripts[script]
    }

    var body: some View {
        LabeledContent {
            if let period {
                HStack {
                    Text(period.count > 0 ? "\(period.ending)，\(period.count) 条没发" : period.ending)
                    Button("恢复") { model.unmute(script) }
                }
            } else {
                Menu("打开") { QuietChoices(script: script) }
                    .fixedSize()
                    .disabled(model.settings.owner == nil)
            }
        } label: {
            Text(title)
            if let note { Text(note) }
        }
        .accessibilityIdentifier(script == nil ? "quiet.all" : "quiet.script")
    }

    private var note: String? {
        if model.settings.owner == nil { return "还没有添加你自己的 iMessage 地址，本来就不会发。" }
        guard script != nil, title == "免打扰" else { return nil }
        if period == nil, let all = model.quiet.all { return "现在全部都在免打扰，\(all.ending)。" }
        return "它主动发给我的消息先不发，恢复时汇总成一条。"
    }
}

/// 免打扰多久。
struct QuietChoices: View {
    let script: String?

    @EnvironmentObject private var model: AppModel

    var body: some View {
        Button("1 小时") { model.mute(script, until: Date().addingTimeInterval(3600)) }
        Button("2 小时") { model.mute(script, until: Date().addingTimeInterval(7200)) }
        if let morning = ScheduleParser.moment("8:00")?.date {
            Button("到早上 8:00") { model.mute(script, until: morning) }
        }
        Divider()
        Button("到我恢复为止") { model.mute(script, until: nil) }
    }
}
