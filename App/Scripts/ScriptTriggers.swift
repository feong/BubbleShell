import AgentCore
import SwiftUI

/// 什么时候运行：定时、收到 iMessage 时，还有局域网里的设备触发时。开着的图标有颜色，没开的是灰的。
struct ScriptTriggers: View {
    let script: ScriptInfo
    @Binding var settings: ScriptSettings

    @EnvironmentObject private var model: AppModel

    private var name: String { script.fileName }
    private var booking: Booking? { model.upcoming.bookings[name] }
    /// 有定时，或者脚本自己约好了一次。
    private var hasSchedule: Bool { booking != nil || settings.schedules.contains { !$0.isPaused } }

    /// 没有任何自动运行的方式。
    private var isManual: Bool { !hasSchedule && settings.message == nil && !settings.allowsAPI && !model.settings.isShownOnPanel(name) }

    var body: some View {
        Section {
            TriggerRow(title: "定时", icon: "clock", color: hasSchedule && settings.isEnabled ? .orange : nil) {
                Button("添加…") { model.scriptSheet = .schedule(script: name, nil) }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("script.schedule")
            } content: {
                ForEach(settings.schedules) { ScheduleRow(script: name, schedule: $0) }
                if let booking { BookingRow(script: name, booking: booking) }
                scheduleNotes
            }
            MessageTriggerRow(script: script, settings: $settings)
            APITriggerRow(script: script, settings: $settings)
        } header: {
            HStack {
                Text("触发方式")
                Spacer()
                if isManual { Text("只有点“运行”时才运行").font(.callout).foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder private var scheduleNotes: some View {
        if let old = settings.oldReport {
            Warning(old == .always
                ? "以前每次定时运行的结果都会发到你的 iPhone，现在只在失败时发。想每次都收到，在脚本里写 bubble send。"
                : "以前定时运行的结果不发给你，现在失败时会发一条。不想收到，在“更多选项”里打开免打扰。"
            ) { Button("知道了") { settings.oldReport = nil } }
        }
        if !settings.schedules.isEmpty, !model.settings.general.runsSchedules {
            Text("所有脚本的定时现在都关着，在设置的“通用”里打开。").foregroundStyle(.orange).font(.callout)
        }
    }
}

/// 一种触发方式：图标、名字、右边的开关或按钮，下面是具体的内容。
private struct TriggerRow<Accessory: View, Content: View>: View {
    let title: String
    let icon: String
    /// 没开时是 nil。
    let color: Color?
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(color ?? Color.gray.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(title).fontWeight(.medium)
                    Spacer()
                    accessory()
                }
                .frame(minHeight: 24)
                content()
            }
        }
        .padding(.vertical, 2)
    }
}

/// 收不收 iMessage。认哪些命令写在脚本里，这里都列出来，重复的标明归了谁。
private struct MessageTriggerRow: View {
    let script: ScriptInfo
    @Binding var settings: ScriptSettings

    @EnvironmentObject private var model: AppModel
    @Environment(\.openSettings) private var openSettings
    @State private var showsAll = false

    /// 命令多到这么多条才收起一部分。
    private static let limit = 8

    private var name: String { script.fileName }
    private var isDeclared: Bool { !script.commands.isEmpty || script.takesAnything }
    /// 能执行任意命令的，放出去之前要说清楚。
    private var isDangerous: Bool { LibraryScript.named(name)?.isDangerous ?? false }
    /// 白名单里只有你自己时，不用再选谁能用，打开就是给你用。
    private var onlyOwner: Contact? { model.settings.contacts.count == 1 ? model.settings.owner : nil }

    private var isOn: Bool {
        guard let message = settings.message else { return false }
        return onlyOwner.map { message.allowed.contains($0.id) } ?? true
    }

    private func occupant(_ word: String) -> String? { model.commandTable.occupant(of: word, besides: name) }

    private var shown: ArraySlice<ScriptCommand> {
        showsAll || script.commands.count <= Self.limit ? script.commands[...] : script.commands.prefix(Self.limit)
    }

    var body: some View {
        TriggerRow(title: "收到 iMessage 时", icon: "bubble.left.fill", color: isOn && settings.isEnabled ? .green : nil) {
            Switch(title: "收到 iMessage 时", isOn: Binding(get: { isOn }, set: turn))
                .disabled(!isDeclared && !isOn)
                .accessibilityIdentifier("script.message")
        } content: {
            if let words = settings.message?.oldKeywords, !words.isEmpty {
                // 0.4.0 里靠关键词运行的，说一次为什么现在不运行了。
                Warning("以前消息里有\(words.map { "“\($0)”" }.joined())就会运行它，现在只认命令，不再认关键词。") {
                    Button("知道了") { settings.message?.oldKeywords = [] }
                }
            }
            if isDeclared { commands }
            if shown.count < script.commands.count {
                Button("显示全部 \(script.commands.count) 条命令") { showsAll = true }.buttonStyle(.link)
            }
            conflicts
            if isOn { details }
            if !isDeclared {
                Text("脚本里还没有声明命令。点“编辑”，在开头加一行“# @command 名字”，发这个名字就能运行它。").note()
            }
        }
    }

    /// 没有子命令的那条，做的就是脚本说明里写的。只有这种时上面已经写着了，不再重复。
    private func purpose(of command: ScriptCommand) -> String {
        guard command.subcommand == nil else { return command.summary }
        return script.commands.contains { $0.subcommand != nil } ? script.summary : ""
    }

    private var commands: some View {
        CommandColumns {
            ForEach(shown) { command in
                CommandName(command: command, arguments: script.arguments(of: command), isTaken: occupant(command.word) != nil)
                Text(purpose(of: command)).foregroundStyle(.secondary)
                Aliases(command: command) { command.subcommand == nil && occupant($0) != nil }
            }
            if script.takesAnything {
                Text("其他所有消息").strikethrough(model.commandTable.fallbackOccupant(besides: name) != nil)
                Text("没对上命令的都交给它").foregroundStyle(.secondary)
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .opacity(isOn ? 1 : 0.6)
        .textSelection(.enabled)
    }

    /// 被别的脚本先用了的命令。
    @ViewBuilder private var conflicts: some View {
        ForEach(script.words.filter { occupant($0) != nil }, id: \.self) { word in
            Conflict(what: "“\(word)”", occupant: occupant(word) ?? "")
        }
        if script.takesAnything, let occupant = model.commandTable.fallbackOccupant(besides: name) {
            Conflict(what: "其他所有消息", occupant: occupant)
        }
    }

    @ViewBuilder private var details: some View {
        if onlyOwner == nil { people }
        if isDangerous {
            Label("能用它的人，等于能完全控制这台 Mac。", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).font(.callout)
        }
        if !model.settings.messaging.isReceiving {
            HStack(spacing: 4) {
                Text("现在没有打开收 iMessage。").foregroundStyle(.orange)
                Button("去打开", action: openMessaging).buttonStyle(.link)
            }
            .font(.callout)
        }
    }

    private var people: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("谁能用")
            if model.settings.contacts.isEmpty {
                Button("添加联系人…", action: openMessaging)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.settings.contacts) { Toggle($0.name, isOn: isAllowed($0)).toggleStyle(.checkbox) }
                }
            }
        }
    }

    private func openMessaging() {
        model.settingsTab = .messaging
        openSettings()
    }

    private func turn(_ isOn: Bool) {
        guard isOn else {
            settings.message = nil
            return
        }
        // 人多的时候，能执行任意命令的要你自己勾给谁用。
        let owner = isDangerous ? onlyOwner : model.settings.owner
        settings.message = MessageTrigger(allowed: Set([owner?.id].compactMap { $0 }))
    }

    private func isAllowed(_ contact: Contact) -> Binding<Bool> {
        Binding(
            get: { settings.message?.allowed.contains(contact.id) ?? false },
            set: { isOn in
                if isOn { settings.message?.allowed.insert(contact.id) } else { settings.message?.allowed.remove(contact.id) }
            }
        )
    }
}

/// 局域网里的设备能不能用接口运行它。例子拷走就能用。
private struct APITriggerRow: View {
    let script: ScriptInfo
    @Binding var settings: ScriptSettings

    @EnvironmentObject private var model: AppModel
    @Environment(\.openSettings) private var openSettings

    private func example(token: String) -> String { APIExample.run(script, base: model.apiBase, token: token) }

    var body: some View {
        TriggerRow(title: "允许外部接口触发", icon: "network", color: settings.allowsAPI && settings.isEnabled ? .blue : nil) {
            Switch(title: "允许外部接口触发", isOn: $settings.allowsAPI).accessibilityIdentifier("script.api")
        } content: {
            if settings.allowsAPI { details } else {
                Text("局域网里的 Home Assistant、NAS、手机发一个 HTTP 请求就能运行它。").note()
            }
        }
    }

    @ViewBuilder private var details: some View {
        if LibraryScript.named(script.fileName)?.isDangerous ?? false {
            Label("拿到接口令牌的设备，等于能完全控制这台 Mac。", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).font(.callout)
        }
        if !model.settings.api.isEnabled {
            settingsLink("现在没有打开接口。", button: "去打开")
        } else if let client = model.exampleClient {
            ExampleClientPicker().frame(maxWidth: 300)
            HStack(alignment: .top) {
                Text(example(token: "••••••")).font(.callout.monospaced()).textSelection(.enabled)
                    .accessibilityIdentifier("script.api.example")
                Spacer(minLength: 8)
                CopyButton(text: example(token: client.token)).accessibilityIdentifier("script.api.copy")
            }
            Text("点右边拷贝，里面是“\(client.name)”真的令牌。arguments 里写交给脚本的参数。").note()
        } else if model.apiClients != nil {
            settingsLink("接口还没有客户端，谁都不能调用。", button: "去添加")
        }
    }

    private func settingsLink(_ text: String, button: String) -> some View {
        HStack(spacing: 4) {
            Text(text).foregroundStyle(.orange)
            Button(button) {
                model.settingsTab = .api
                openSettings()
            }
            .buttonStyle(.link)
        }
        .font(.callout)
    }
}

/// 命令列表的三栏：写法、做什么、别名，每三个一行。
/// 不用 Grid：中间一栏要换行时，它先按宽的算高度，再按窄的摆，最下面一行会被切掉。
private struct CommandColumns: Layout {
    private let gap: CGFloat = 18
    private let lineGap: CGFloat = 9

    private struct Line {
        var views: [LayoutSubview]
        var widths: [CGFloat]
        var baseline: CGFloat = 0
        var height: CGFloat = 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = idealWidths(subviews)
        let full = ideal.reduce(0, +) + gap * 2
        let width = proposal.width.map { min(max($0, 0), full) } ?? full
        let arranged = lines(subviews, ideal: ideal, width: width)
        return CGSize(width: width, height: arranged.map(\.height).reduce(0, +) + lineGap * CGFloat(max(arranged.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var top = bounds.minY
        for line in lines(subviews, ideal: idealWidths(subviews), width: bounds.width) {
            var left = bounds.minX
            for (view, width) in zip(line.views, line.widths) {
                let size = ProposedViewSize(width: width, height: nil)
                view.place(at: CGPoint(x: left, y: top + line.baseline - view.dimensions(in: size)[.firstTextBaseline]), proposal: size)
                left += width + gap
            }
            top += line.height + lineGap
        }
    }

    private func idealWidths(_ subviews: Subviews) -> [CGFloat] {
        (0..<3).map { column in
            stride(from: column, to: subviews.count, by: 3).map { subviews[$0].sizeThatFits(.unspecified).width.rounded(.up) }.max() ?? 0
        }
    }

    /// 写法最多占四成，别名不换行，剩下的给中间的说明。
    private func lines(_ subviews: Subviews, ideal: [CGFloat], width: CGFloat) -> [Line] {
        let name = min(ideal[0], max(width * 0.4, 60))
        let widths = [name, min(ideal[1], max(width - name - ideal[2] - gap * 2, 60)), ideal[2]]
        return stride(from: 0, to: subviews.count - 2, by: 3).map { start in
            var line = Line(views: Array(subviews[start..<start + 3]), widths: widths)
            let sizes = zip(line.views, widths).map { $0.dimensions(in: ProposedViewSize(width: $1, height: nil)) }
            line.baseline = sizes.map { $0[.firstTextBaseline] }.max() ?? 0
            line.height = line.baseline + (sizes.map { $0.height - $0[.firstTextBaseline] }.max() ?? 0)
            return line
        }
    }
}

/// 命令的写法，参数用灰字跟在后面。
private struct CommandName: View {
    let command: ScriptCommand
    let arguments: String
    let isTaken: Bool

    var body: some View {
        // 合成一段文字，窄的时候一起换行。
        Text(command.name).font(.body.monospaced()).strikethrough(isTaken) + Text(tail).foregroundStyle(.secondary)
    }

    /// 必须写的去掉尖括号，可以不写的留着方括号。
    private var tail: String { arguments.isEmpty ? "" : "  " + arguments.filter { !"<>".contains($0) } }
}

private struct Aliases: View {
    let command: ScriptCommand
    let isTaken: (String) -> Bool

    var body: some View {
        HStack(spacing: 6) {
            if !command.aliases.isEmpty { Text("别名").foregroundStyle(.secondary).font(.callout) }
            ForEach(command.aliases, id: \.self) { alias in
                Text(alias)
                    .font(.callout)
                    .strikethrough(isTaken(alias))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
            }
        }
        .fixedSize()
    }
}

/// 命令归了别的脚本。
private struct Conflict: View {
    let what: String
    /// 先用了它的那个脚本。
    let occupant: String

    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Label("\(what)归“\(occupant)”，它先用了，这里不响应。", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            Button("去看看") { model.showScript(occupant) }.buttonStyle(.link)
        }
        .font(.callout)
    }
}
