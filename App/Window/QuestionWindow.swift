import AgentCore
import SwiftUI

/// 脚本在等回答时，浮在最上面的小窗口。没有问题时自动关掉。
@MainActor
final class QuestionWindow: NSObject, NSWindowDelegate {
    static let shared = QuestionWindow()
    fileprivate static let width: CGFloat = 380

    private var panel: NSPanel?
    private var shown: Set<Int> = []
    /// 用户关掉窗口不等于拒绝，问题还在，可以在 iPhone 上回答或从菜单栏再打开。
    private var questions: [Question] = []

    func update(_ questions: [Question]) {
        self.questions = questions
        guard !questions.isEmpty else {
            panel?.orderOut(nil)
            shown = []
            return
        }
        // 来了新问题才弹出来，已经关掉的旧问题不反复打扰。
        if questions.contains(where: { !shown.contains($0.id) }) { show() }
        shown = Set(questions.map(\.id))
    }

    func show() {
        guard !questions.isEmpty else { return }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if !panel.isVisible {
            panel.layoutIfNeeded()
            place(panel)
        }
        panel.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 160),
            styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow], backing: .buffered, defer: true
        )
        panel.title = "BubbleShell 在等你回答"
        panel.identifier = NSUserInterfaceItemIdentifier("questions")
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingController(rootView: QuestionList().environmentObject(AppModel.shared))
        host.sizingOptions = .preferredContentSize
        panel.contentViewController = host
        return panel
    }

    /// 右上角，不挡住正在做的事。
    private func place(_ panel: NSPanel) {
        guard let area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        // 第一次打开时内容可能还没排好，窗口还是窄的，按最后的宽度算，不然会跑到屏幕外面。
        panel.setFrameTopLeftPoint(NSPoint(x: area.maxX - max(panel.frame.width, Self.width) - 16, y: area.maxY - 16))
    }
}

private struct QuestionList: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(model.questions.enumerated()), id: \.element.id) { index, question in
                if index > 0 { Divider() }
                QuestionView(question: question)
            }
        }
        .padding(16)
        .frame(width: QuestionWindow.width)
    }
}

private struct QuestionView: View {
    let question: Question

    @EnvironmentObject private var model: AppModel
    @State private var value = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(question.script).font(.callout).foregroundStyle(.secondary)
            Text(question.kind.question).font(.headline).fixedSize(horizontal: false, vertical: true)
            controls
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            if question.handle != nil {
                Text("也可以在 iPhone 上回答，先答的算数。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            if case .parameter(let parameter) = question.kind { value = parameter.defaultValue ?? "" }
        }
    }

    @ViewBuilder private var controls: some View {
        switch question.kind {
        case .confirm, .confirmTrial:
            HStack {
                Spacer()
                Button("不运行") { decline() }
                Button("运行") { answer(ScriptParameter.yes) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("question.answer")
            }
        case .parameter(let parameter):
            switch parameter.kind {
            case .yesNo:
                HStack {
                    Button("停止运行") { decline() }
                    Spacer()
                    Button("否") { answer(ScriptParameter.no) }
                    Button("是") { answer(ScriptParameter.yes) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("question.answer")
                }
            case .choice(let options):
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(options, id: \.self) { option in
                        Button { answer(option) } label: { Text(option).frame(maxWidth: .infinity) }
                    }
                }
                Button("停止运行") { decline() }.buttonStyle(.link)
            case .text, .number:
                TextField("回答", text: $value).textFieldStyle(.roundedBorder).labelsHidden().onSubmit { answer(value) }
                HStack {
                    Button("停止运行") { decline() }
                    Spacer()
                    Button("好") { answer(value) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("question.answer")
                }
            }
        }
    }

    private func answer(_ text: String) {
        Task {
            do { _ = try await model.core.questions.answer(question.id, text) } catch { problem = error.localizedDescription }
        }
    }

    private func decline() { Task { await model.core.questions.decline(question.id) } }
}
