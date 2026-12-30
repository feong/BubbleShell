import Foundation

/// 面板上的一张卡片，由脚本输出的 JSON 描述，app 负责画。格式的说明在 docs/面板.md。
public struct Card: Equatable, Sendable {
    public var title: String?
    /// SF Symbols 里的图标名。
    public var icon: String?
    public var color: CardColor?
    /// 标题右边的一小段文字。
    public var value: String?
    /// 占几列，1 到 3。
    public var width: Int
    /// 过多少秒再运行一次，nil 表示不自动刷新。
    public var refresh: TimeInterval?
    public var items: [CardItem]
    /// 写得不对但不影响显示的地方，给写脚本的人看。
    public var warnings: [String]

    public init(
        title: String? = nil, icon: String? = nil, color: CardColor? = nil, value: String? = nil, width: Int = 1,
        refresh: TimeInterval? = nil, items: [CardItem] = [], warnings: [String] = []
    ) {
        self.title = title
        self.icon = icon
        self.color = color
        self.value = value
        self.width = width
        self.refresh = refresh
        self.items = items
        self.warnings = warnings
    }
}

public indirect enum CardItem: Equatable, Sendable {
    case text(CardText)
    case stat(CardStat)
    case progress(CardMeter)
    case gauge(CardMeter)
    case chart(CardChart)
    case table(CardTable)
    case status(CardStatus)
    case divider
    case row([CardItem], spacing: Double?)
    case column([CardItem], spacing: Double?)
    case grid([CardItem], columns: Int, spacing: Double?)
    /// 画不出来的组件，原位显示原因，不影响其他组件。
    case problem(String)
}

public struct CardText: Equatable, Sendable {
    public enum Size: String, CaseIterable, Sendable { case small, body, large, title }
    public enum Alignment: String, CaseIterable, Sendable { case leading, center, trailing }

    public var text: String
    public var size: Size = .body
    public var isBold = false
    public var isMonospaced = false
    public var color: CardColor?
    public var alignment: Alignment = .leading
}

/// 一个大数字。
public struct CardStat: Equatable, Sendable {
    public var label: String?
    public var value: String
    public var note: String?
    public var color: CardColor?
}

/// 进度条和仪表盘。
public struct CardMeter: Equatable, Sendable {
    /// 0 到 1。
    public var fraction: Double
    public var label: String?
    public var text: String
    public var color: CardColor?
}

public struct CardChart: Equatable, Sendable {
    public enum Style: String, CaseIterable, Sendable { case line, bar, pie }

    public struct Series: Equatable, Sendable {
        public var name: String?
        public var values: [Double]
        public var color: CardColor?
    }

    public var style: Style
    public var label: String?
    public var unit: String?
    public var series: [Series]
    /// 每个点的名称，可以没有。
    public var labels: [String]
    /// 饼图每一块的颜色，可以没有。
    public var colors: [CardColor?]
    public var minimum: Double?
    public var maximum: Double?
    public var height: Double?
}

public struct CardTable: Equatable, Sendable {
    public var headers: [String]
    public var rows: [[String]]
}

/// 图标加一句话，表示一项的状态。
public struct CardStatus: Equatable, Sendable {
    public var icon: String
    public var label: String
    public var value: String?
    public var color: CardColor?
}

public enum CardColor: Equatable, Sendable {
    public enum Name: String, CaseIterable, Sendable {
        case red, orange, yellow, green, mint, teal, cyan, blue, indigo, purple, pink, brown, gray
        case primary, secondary, accent
    }

    public struct RGB: Equatable, Sendable {
        public var red: Double
        public var green: Double
        public var blue: Double

        /// #RGB 或 #RRGGBB。
        public init?(hex: String) {
            var digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
            if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
            guard digits.count == 6, digits.allSatisfy(\.isHexDigit), let number = Int(digits, radix: 16) else { return nil }
            red = Double(number >> 16 & 0xFF) / 255
            green = Double(number >> 8 & 0xFF) / 255
            blue = Double(number & 0xFF) / 255
        }
    }

    case named(Name)
    case rgb(RGB)
    /// 浅色和深色模式各用一种。
    case adaptive(light: RGB, dark: RGB)
}

// MARK: 文字版

extension Card {
    /// 把卡片写成几行字。从 iPhone 运行画卡片的脚本时，回复的就是它。
    public var plainText: String {
        var lines: [String] = []
        let heading = [title, value].compactMap { $0 }.joined(separator: " ")
        if !heading.isEmpty { lines.append(heading) }
        lines += items.flatMap(Self.lines)
        return lines.isEmpty ? "卡片是空的。" : lines.joined(separator: "\n")
    }

    private static func lines(_ item: CardItem) -> [String] {
        func pair(_ label: String?, _ value: String) -> String {
            guard let label, !label.isEmpty else { return value }
            return "\(label)：\(value)"
        }
        switch item {
        case .text(let text): return [text.text]
        case .stat(let stat): return [pair(stat.label, stat.value) + (stat.note.map { "（\($0)）" } ?? "")]
        case .progress(let meter), .gauge(let meter): return [pair(meter.label, meter.text)]
        case .status(let status): return [status.value.map { pair(status.label, $0) } ?? status.label]
        case .table(let table): return ([table.headers] + table.rows).filter { !$0.isEmpty }.map { $0.joined(separator: "  ") }
        case .chart(let chart): return lines(chart)
        case .row(let items, _), .column(let items, _), .grid(let items, _, _): return items.flatMap(lines)
        case .divider: return []
        case .problem(let reason): return [reason]
        }
    }

    private static func lines(_ chart: CardChart) -> [String] {
        let unit = chart.unit ?? ""
        if chart.style != .line, let series = chart.series.first, chart.series.count == 1, series.values.count == chart.labels.count {
            return [chart.label].compactMap { $0 } + zip(chart.labels, series.values).map { "\($0)：\(CardNumber.text($1))\(unit)" }
        }
        return chart.series.compactMap { series in
            guard let last = series.values.last, let low = series.values.min(), let high = series.values.max() else { return nil }
            let name = [chart.label, series.name].compactMap { $0 }.joined(separator: " ")
            let range = "最近 \(CardNumber.text(last))\(unit)，最低 \(CardNumber.text(low))\(unit)，最高 \(CardNumber.text(high))\(unit)"
            return name.isEmpty ? range : "\(name)：\(range)"
        }
    }
}

public enum CardNumber {
    /// 整数不带小数点，其他的最多留两位。
    public static func text(_ number: Double) -> String {
        if number == number.rounded(), abs(number) < 1e15 { return String(Int64(number)) }
        var text = String(format: "%.2f", number)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}
