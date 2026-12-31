import AgentCore
import SwiftUI

/// 左边栏的几页。
enum Page: String, CaseIterable, Identifiable, Hashable {
    case panel, chat, scripts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .panel: return "面板"
        case .chat: return "对话"
        case .scripts: return "脚本"
        }
    }

    var icon: String {
        switch self {
        case .panel: return "square.grid.2x2"
        case .chat: return "bubble.left.and.bubble.right"
        case .scripts: return "scroll"
        }
    }
}

struct MainWindow: View {
    static let id = "main"

    /// SwiftUI 的主窗口。关掉后它还在，只是不显示。
    @MainActor static var current: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(id) ?? false }
    }

    @MainActor static func show() {
        current?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @EnvironmentObject private var model: AppModel

    private var page: Page { model.page ?? .panel }

    var body: some View {
        NavigationSplitView {
            List(selection: $model.page) {
                ForEach(Page.allCases) { page in
                    Label(page.title, systemImage: page.icon).tag(page)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if !model.quiet.isOff { QuietBanner() }
                    SidebarStatus()
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
        } detail: {
            Group {
                switch page {
                case .panel: PanelPage()
                case .chat: ChatPage()
                case .scripts: ScriptsPage()
                }
            }
            .navigationTitle(page.title)
        }
        .frame(minWidth: 820, minHeight: 500)
        .sheet(item: $model.scriptSheet) { ScriptSheetView(sheet: $0).environmentObject(model) }
        // 同一个视图上只能挂一个 sheet，引导挂在另一个视图上。
        .background {
            Color.clear.sheet(isPresented: $model.isGuideShown) {
                AccessGuide(style: model.permissionStyle)
                    .environmentObject(model)
                    .interactiveDismissDisabled()
            }
        }
        .alert("出了点问题", isPresented: isPresented(\.alertMessage)) {
            Button("好") {}
        } message: {
            Text(model.alertMessage ?? "")
        }
        .confirmationDialog(
            "把“\(model.scriptToDelete?.fileName ?? "")”移到废纸篓？", isPresented: isPresented(\.scriptToDelete), presenting: model.scriptToDelete
        ) { script in
            Button("移到废纸篓", role: .destructive) { Task { await model.trashScript(script) } }
        } message: { _ in
            Text("它的设置、密钥、定时和触发方式会一起删掉，运行历史还在。")
        }
    }

    private func isPresented<Value>(_ path: ReferenceWritableKeyPath<AppModel, Value?>) -> Binding<Bool> {
        Binding(get: { model[keyPath: path] != nil }, set: { if !$0 { model[keyPath: path] = nil } })
    }
}

/// 免打扰时显示在左下角，点一下就恢复。
private struct QuietBanner: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "moon.fill").foregroundStyle(.indigo)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            Button("恢复") { model.unmute(nil) }
                .controlSize(.small)
                .accessibilityIdentifier("quiet.end")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .overlay(alignment: .top) { Divider() }
        .help(model.quiet.description)
    }

    private var title: String { model.quiet.all == nil ? "\(model.quiet.scripts.count) 个脚本免打扰" : "免打扰" }

    private var detail: String? {
        if let all = model.quiet.all { return all.ending }
        return model.quiet.scripts.count == 1 ? model.quiet.scripts.first?.value.ending : nil
    }
}

/// 左下角：能不能收 iMessage，旁边是设置。
private struct SidebarStatus: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let health = model.messagingHealth
        HStack(spacing: 8) {
            Button {
                model.settingsTab = health.state == .bad && !model.settings.contacts.isEmpty ? .access : .messaging
                openSettings()
            } label: {
                HStack(spacing: 6) {
                    Circle().fill(color(health.state)).frame(width: 8, height: 8)
                    Text(health.text).font(.callout).lineLimit(2).multilineTextAlignment(.leading)
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("sidebar.status")
            Spacer(minLength: 0)
            SettingsLink { Image(systemName: "gearshape") }
                .buttonStyle(.borderless)
                .help("设置")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .overlay(alignment: .top) { Divider() }
    }

    private func color(_ state: AppModel.Health) -> Color {
        switch state {
        case .good: return .green
        case .bad: return .orange
        case .off: return .secondary
        }
    }
}

func copyToClipboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

/// 点一下就拷贝，图标变成对勾一会儿。
struct CopyButton: View {
    let text: String

    @State private var isCopied = false

    var body: some View {
        Button {
            copyToClipboard(text)
            isCopied = true
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                isCopied = false
            }
        } label: {
            Image(systemName: isCopied ? "checkmark" : "doc.on.doc").frame(width: 16)
        }
        .buttonStyle(.borderless)
        .help("拷贝")
        .accessibilityLabel("拷贝")
    }
}
