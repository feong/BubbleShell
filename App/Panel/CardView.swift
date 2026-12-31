import AgentCore
import Charts
import SwiftUI

/// 画出卡片的内容。标题和边框由外面加，这样面板和编辑器的预览能共用。
/// 图表画起来费事，用的时候加 .equatable()，内容没变就不重画。
struct CardContent: View, Equatable {
    let card: Card

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(card.items.enumerated()), id: \.offset) { _, item in
                CardItemView(item: item, tint: card.color?.color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 卡片的标题行。
struct CardHeader: View {
    let title: String
    let card: Card?

    var body: some View {
        HStack(spacing: 6) {
            if let icon = card?.icon {
                Image(systemName: icon).foregroundStyle(card?.color?.color ?? .accentColor)
            }
            Text(card?.title ?? title).font(.headline).lineLimit(1)
            Spacer(minLength: 8)
            if let value = card?.value { Text(value).foregroundStyle(.secondary).lineLimit(1) }
        }
    }
}

private struct CardItemView: View {
    let item: CardItem
    let tint: Color?

    var body: some View {
        switch item {
        case .text(let text): textView(text)
        case .stat(let stat): statView(stat)
        case .progress(let meter): progressView(meter)
        case .gauge(let meter): GaugeView(meter: meter, tint: meter.color?.color ?? tint ?? .accentColor)
        case .chart(let chart): CardChartView(chart: chart, tint: tint)
        case .table(let table): tableView(table)
        case .status(let status): statusView(status)
        case .divider: Divider()
        case .row(let items, let spacing):
            HStack(alignment: .center, spacing: spacing ?? 16) { children(items) }
        case .column(let items, let spacing):
            VStack(alignment: .leading, spacing: spacing ?? 8) { children(items) }
        case .grid(let items, let columns, let spacing):
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: spacing ?? 12, alignment: .topLeading), count: columns),
                alignment: .leading, spacing: spacing ?? 12
            ) { children(items) }
        case .problem(let reason):
            Label(reason, systemImage: "questionmark.square.dashed").font(.callout).foregroundStyle(.orange)
        }
    }

    private func children(_ items: [CardItem]) -> some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in CardItemView(item: item, tint: tint) }
    }

    private func textView(_ text: CardText) -> some View {
        let font: Font = switch text.size {
        case .small: .callout
        case .body: .body
        case .large: .title3
        case .title: .title.weight(.semibold)
        }
        let alignment: Alignment = switch text.alignment {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
        return Text(text.text)
            .font(text.isMonospaced ? font.monospaced() : font)
            .bold(text.isBold)
            .foregroundStyle(text.color?.color ?? .primary)
            .multilineTextAlignment(text.alignment == .leading ? .leading : text.alignment == .center ? .center : .trailing)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: alignment)
    }

    private func statView(_ stat: CardStat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let label = stat.label { Text(label).font(.callout).foregroundStyle(.secondary) }
            Text(stat.value)
                .font(.title.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(stat.color?.color ?? .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if let note = stat.note { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func progressView(_ meter: CardMeter) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if let label = meter.label { Text(label) }
                Spacer()
                Text(meter.text).foregroundStyle(.secondary).monospacedDigit()
            }
            .font(.callout)
            ProgressView(value: meter.fraction)
                .progressViewStyle(.linear)
                .tint(meter.color?.color ?? tint ?? .accentColor)
        }
        .accessibilityElement(children: .combine)
    }

    private func tableView(_ table: CardTable) -> some View {
        let columns = max(table.headers.count, table.rows.map(\.count).max() ?? 0)
        return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
            if !table.headers.isEmpty { row(table.headers, columns).font(.caption).foregroundStyle(.secondary) }
            ForEach(Array(table.rows.enumerated()), id: \.offset) { index, cells in
                if index > 0 || !table.headers.isEmpty { Divider() }
                row(cells, columns)
            }
        }
        .font(.callout)
    }

    /// 第一列靠左占满，其余的靠右。
    private func row(_ cells: [String], _ columns: Int) -> some View {
        GridRow {
            ForEach(0..<columns, id: \.self) { column in
                Text(column < cells.count ? cells[column] : "")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .monospacedDigit()
                    .frame(maxWidth: column == 0 ? .infinity : nil, alignment: .leading)
                    .gridColumnAlignment(column == 0 ? .leading : .trailing)
            }
        }
    }

    private func statusView(_ status: CardStatus) -> some View {
        HStack(spacing: 8) {
            Image(systemName: status.icon).foregroundStyle(status.color?.color ?? tint ?? .accentColor)
            Text(status.label).lineLimit(1)
            Spacer(minLength: 4)
            if let value = status.value { Text(value).foregroundStyle(.secondary).lineLimit(1) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// 一段圆弧，中间写数字。
private struct GaugeView: View {
    let meter: CardMeter
    let tint: Color

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                arc(1).stroke(Color.secondary.opacity(0.2), style: line)
                arc(meter.fraction).stroke(tint, style: line)
                Text(meter.text).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5).padding(12)
            }
            .frame(width: 84, height: 84)
            if let label = meter.label { Text(label).font(.callout).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }

    private var line: StrokeStyle { StrokeStyle(lineWidth: 9, lineCap: .round) }

    private func arc(_ fraction: Double) -> some Shape {
        Circle().trim(from: 0, to: max(0.0001, fraction * 0.75)).rotation(.degrees(135))
    }
}

private struct CardChartView: View {
    private struct Point: Identifiable {
        let id: Int
        let series: String
        let position: Int
        let value: Double
    }

    private static let palette: [Color] = [.blue, .orange, .green, .purple, .pink, .teal, .yellow, .gray]

    let chart: CardChart
    let tint: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let label = chart.label { Text(label).font(.callout).foregroundStyle(.secondary) }
            if chart.style == .pie { pie } else { plot }
        }
    }

    private var hasNames: Bool { chart.series.count > 1 || chart.series.contains { $0.name != nil } }

    private func name(_ index: Int) -> String { chart.series[index].name ?? "\(index + 1)" }

    private func color(_ index: Int) -> Color {
        chart.series[index].color?.color ?? (index == 0 ? tint : nil) ?? Self.palette[index % Self.palette.count]
    }

    private var points: [Point] {
        var result: [Point] = []
        for (index, series) in chart.series.enumerated() {
            for (position, value) in series.values.enumerated() {
                result.append(Point(id: result.count, series: name(index), position: position, value: value))
            }
        }
        return result
    }

    private func label(_ position: Int) -> String {
        chart.labels.indices.contains(position) ? chart.labels[position] : ""
    }

    /// 折线图不强求从 0 开始，柱状图从 0 开始才不会误导。
    private var domain: ClosedRange<Double> {
        let values = chart.series.flatMap(\.values)
        var low = chart.minimum ?? values.min() ?? 0
        var high = chart.maximum ?? values.max() ?? 1
        if chart.minimum == nil {
            if chart.style == .bar { low = min(0, low) } else { low -= (high - low) * 0.1 }
        }
        if chart.maximum == nil { high += (high - low) * 0.05 }
        return low < high ? low...high : low...(low + 1)
    }

    private var plot: some View {
        Chart(points) { point in
            if chart.style == .bar {
                BarMark(x: .value("位置", "\(point.position)"), y: .value("数值", point.value))
                    .foregroundStyle(by: .value("名称", point.series))
                    .position(by: .value("名称", point.series))
                    .cornerRadius(3)
            } else {
                LineMark(x: .value("位置", point.position), y: .value("数值", point.value))
                    .foregroundStyle(by: .value("名称", point.series))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 2))
            }
        }
        .chartForegroundStyleScale(domain: chart.series.indices.map(name), range: chart.series.indices.map(color))
        .chartLegend(hasNames ? .visible : .hidden)
        .chartYScale(domain: domain)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let number = value.as(Double.self) { Text(CardNumber.text(number) + (chart.unit ?? "")) }
                }
            }
        }
        .chartXAxis {
            if chart.labels.contains(where: { !$0.isEmpty }) {
                if chart.style == .bar {
                    AxisMarks { value in
                        if let text = value.as(String.self), let position = Int(text) { AxisValueLabel { Text(label(position)) } }
                    }
                } else {
                    AxisMarks(values: .automatic(desiredCount: 4)) { value in
                        if let position = value.as(Int.self) { AxisValueLabel { Text(label(position)) } }
                    }
                }
            }
        }
        .frame(height: chart.height ?? 110)
    }

    private var pie: some View {
        let values = chart.series.first?.values ?? []
        let total = values.reduce(0, +)
        let colors = values.indices.map { index -> Color in
            (chart.colors.indices.contains(index) ? chart.colors[index]?.color : nil) ?? Self.palette[index % Self.palette.count]
        }
        let donut = Chart(Array(values.enumerated()), id: \.offset) { index, value in
            SectorMark(angle: .value("数值", value), innerRadius: .ratio(0.6), angularInset: 1)
                .foregroundStyle(colors[index])
        }
        .frame(width: chart.height ?? 96, height: chart.height ?? 96)
        let legend = VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                HStack(spacing: 6) {
                    Circle().fill(colors[index]).frame(width: 8, height: 8)
                    Text(label(index)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(chart.unit.map { CardNumber.text(value) + $0 } ?? "\(Int((value / total * 100).rounded()))%")
                        .foregroundStyle(.secondary).monospacedDigit().fixedSize()
                }
            }
        }
        .font(.callout)
        // 旁边放不下就放到下面。
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { donut; legend }
            VStack(spacing: 10) { donut; legend }
        }
    }
}

extension CardColor {
    var color: Color {
        switch self {
        case .rgb(let value): return Color(nsColor: value.color)
        case .adaptive(let light, let dark):
            return Color(nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark.color : light.color
            })
        case .named(let name):
            switch name {
            case .red: return .red
            case .orange: return .orange
            case .yellow: return .yellow
            case .green: return .green
            case .mint: return .mint
            case .teal: return .teal
            case .cyan: return .cyan
            case .blue: return .blue
            case .indigo: return .indigo
            case .purple: return .purple
            case .pink: return .pink
            case .brown: return .brown
            case .gray: return .gray
            case .primary: return .primary
            case .secondary: return .secondary
            case .accent: return .accentColor
            }
        }
    }
}

private extension CardColor.RGB {
    var color: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
}
