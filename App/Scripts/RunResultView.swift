import AgentCore
import SwiftUI

/// 一次运行的结果。是卡片就画出来。
struct RunResultView: View {
    let report: RunCenter.Report

    @State private var showsText = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                OutcomeIcon(outcome: report.outcome)
                Text(report.outcome.title).foregroundStyle(.secondary)
                Spacer()
                if case .success? = report.card {
                    Picker("", selection: $showsText) {
                        Text("卡片").tag(false)
                        Text("原文").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                CopyButton(text: report.text)
            }
            switch report.card {
            case .success(let card)? where !showsText:
                CardPreview(card: card, name: report.script)
            case .failure(let problem)?:
                Label(problem.message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                OutputText(text: report.text)
            default:
                OutputText(text: report.text.isEmpty ? "没有输出。" : report.text)
            }
        }
    }
}

/// 卡片在面板上会是什么样子，下面列出能画但写得不对的地方。
struct CardPreview: View {
    let card: Card
    let name: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: name, card: card)
                CardContent(card: card)
            }
            .padding(14)
            .frame(maxWidth: card.width > 1 ? 560 : 300)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.separator) }
            ForEach(card.warnings, id: \.self) { warning in
                Label(warning, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

struct OutputText: View {
    let text: String
    var maximumHeight: CGFloat = 260

    var body: some View {
        ScrollView {
            Text(text)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .frame(maxHeight: maximumHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }
}
