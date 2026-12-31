import CoreFoundation
import Foundation

/// 把脚本的输出读成卡片。能认的尽量认，单个组件写错只影响它自己。
public struct CardParser {
    /// 刷新最快 5 秒一次。
    public static let minimumRefresh: TimeInterval = 5
    private static let maximumDepth = 8
    private static let maximumItems = 200
    private static let maximumPoints = 500
    private static let maximumRows = 100

    private var warnings: [String] = []
    private var itemCount = 0

    private init() {}

    /// 输出以 { 开头就当作 JSON，写错了会抛出原因。其他内容原样当作一段文字。
    public static func parse(_ output: String) throws -> Card {
        let text = ShellText.stripControlSequences(output).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ReasonError("脚本没有输出内容。") }
        guard text.hasPrefix("{") else {
            return Card(items: [.text(CardText(text: String(text.prefix(2000)), size: .small, isMonospaced: true))])
        }
        var parser = CardParser()
        return try parser.card(from: object(from: text))
    }

    /// 只有真的是卡片时才返回，普通输出返回 nil。
    public static func cardIfPresent(in output: String) -> Card? {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("{"), let card = try? parse(text), !card.items.isEmpty else { return nil }
        return card
    }

    /// 是不是写好的一张卡片，至少有一个认得的组件。别的 JSON 不算。
    static func recognizes(_ output: String) -> Bool {
        cardIfPresent(in: output)?.items.contains { if case .problem = $0 { return false } else { return true } } ?? false
    }

    private static func object(from text: String) throws -> [String: Any] {
        do {
            guard let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
                throw ReasonError("最外层要是一个 { }。")
            }
            return object
        } catch let error as ReasonError {
            throw error
        } catch {
            let description = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? ""
            guard let range = description.range(of: "line [0-9]+, column [0-9]+", options: .regularExpression) else {
                throw ReasonError("输出的不是有效的 JSON，可能没写完整。")
            }
            let numbers = description[range].split(whereSeparator: { !$0.isNumber })
            throw ReasonError("输出的不是有效的 JSON，第 \(numbers[0]) 行第 \(numbers[1]) 个字附近有错。")
        }
    }

    // MARK: 整张卡片

    private mutating func card(from object: [String: Any]) throws -> Card {
        guard object["items"] != nil || object["type"] != nil || object["title"] != nil else {
            throw ReasonError("JSON 里没有 items，不知道要画什么。")
        }
        var refresh = number(object["refresh"])
        if let seconds = refresh {
            if seconds <= 0 {
                refresh = nil
            } else if seconds < Self.minimumRefresh {
                warnings.append("refresh 最短 \(Int(Self.minimumRefresh)) 秒，已按 \(Int(Self.minimumRefresh)) 秒算。")
                refresh = Self.minimumRefresh
            } else {
                refresh = min(seconds, 86400 * 30)
            }
        } else if object["refresh"] != nil, !(object["refresh"] is NSNull) {
            warnings.append("refresh 要写成秒数，例如 60。")
        }
        // 只有一个组件时可以省掉 items。
        let items = object["type"] != nil ? [item(object, depth: 0)] : self.items(object["items"], depth: 0)
        return Card(
            title: string(object["title"]),
            icon: string(object["icon"]),
            color: color(object["color"]),
            value: object["type"] == nil ? string(object["value"]) : nil,
            width: Int(min(max(number(object["width"]) ?? 1, 1), 3)),
            refresh: refresh,
            items: items,
            warnings: warnings
        )
    }

    // MARK: 组件

    private mutating func items(_ value: Any?, depth: Int) -> [CardItem] {
        guard let value, !(value is NSNull) else { return [] }
        guard let list = value as? [Any] else { return [.problem("items 要写成一个列表 [ ]。")] }
        return list.compactMap { element in
            guard itemCount < Self.maximumItems else {
                if itemCount == Self.maximumItems { warnings.append("组件超过 \(Self.maximumItems) 个，后面的没有画。") }
                itemCount += 1
                return nil
            }
            itemCount += 1
            if let text = string(element) { return .text(CardText(text: text)) }
            guard let object = element as? [String: Any] else { return .problem("组件要写成 { }。") }
            return item(object, depth: depth)
        }
    }

    private mutating func item(_ object: [String: Any], depth: Int) -> CardItem {
        guard let type = string(object["type"])?.lowercased() else { return .problem("有个组件没写 type。") }
        guard depth < Self.maximumDepth else { return .problem("嵌套太深，最多 \(Self.maximumDepth) 层。") }
        let spacing = number(object["spacing"]).map { min(max($0, 0), 60) }
        switch type {
        case "text": return text(object)
        case "stat": return stat(object)
        case "progress": return meter(object, type: type).map(CardItem.progress) ?? missing("value", in: type)
        case "gauge": return meter(object, type: type).map(CardItem.gauge) ?? missing("value", in: type)
        case "chart": return chart(object)
        case "table": return table(object)
        case "icon", "status": return status(object)
        case "divider": return .divider
        case "row": return .row(items(object["items"], depth: depth + 1), spacing: spacing)
        case "column": return .column(items(object["items"], depth: depth + 1), spacing: spacing)
        case "grid":
            let columns = Int(min(max(number(object["columns"]) ?? 2, 1), 6))
            return .grid(items(object["items"], depth: depth + 1), columns: columns, spacing: spacing)
        default: return .problem("没有叫“\(type.prefix(30))”的组件。")
        }
    }

    private func missing(_ key: String, in type: String) -> CardItem { .problem("\(type) 缺少 \(key)。") }

    private mutating func text(_ object: [String: Any]) -> CardItem {
        guard let text = string(object["text"]) else { return missing("text", in: "text") }
        return .text(CardText(
            text: String(text.prefix(5000)),
            size: option(object["size"], key: "size") ?? .body,
            isBold: object["bold"] as? Bool ?? false,
            isMonospaced: object["mono"] as? Bool ?? false,
            color: color(object["color"]),
            alignment: option(object["align"], key: "align") ?? .leading
        ))
    }

    private mutating func stat(_ object: [String: Any]) -> CardItem {
        guard let value = string(object["value"]) else { return missing("value", in: "stat") }
        let unit = string(object["unit"]).map { " " + $0 } ?? ""
        return .stat(CardStat(
            label: string(object["label"]), value: value + unit, note: string(object["note"]), color: color(object["color"])
        ))
    }

    private mutating func meter(_ object: [String: Any], type: String) -> CardMeter? {
        guard let value = number(object["value"]) else { return nil }
        let maximum = number(object["max"]) ?? 1
        guard maximum > 0 else { return nil }
        if object["max"] == nil, value > 1 { warnings.append("\(type) 的 value 要在 0 到 1 之间，或者用 max 写明最大值。") }
        let fraction = min(max(value / maximum, 0), 1)
        return CardMeter(
            fraction: fraction, label: string(object["label"]),
            text: string(object["text"]) ?? "\(Int((fraction * 100).rounded()))%", color: color(object["color"])
        )
    }

    private mutating func chart(_ object: [String: Any]) -> CardItem {
        let style: CardChart.Style = option(object["style"], key: "style") ?? .line
        var series: [CardChart.Series] = []
        if let list = object["series"] as? [Any] {
            for case let element as [String: Any] in list.prefix(8) {
                series.append(.init(name: string(element["name"]), values: numbers(element["values"]), color: color(element["color"])))
            }
        } else {
            series = [.init(name: nil, values: numbers(object["values"]), color: color(object["color"]))]
        }
        series.removeAll { $0.values.isEmpty }
        guard !series.isEmpty else { return missing("values", in: "chart") }
        if style == .pie {
            series = [series[0]]
            guard series[0].values.allSatisfy({ $0 >= 0 }), series[0].values.contains(where: { $0 > 0 }) else {
                return .problem("饼图的数字不能是负数，也不能全是 0。")
            }
        }
        let labels = (object["labels"] as? [Any] ?? []).prefix(Self.maximumPoints).map { string($0) ?? "" }
        let colors = (object["colors"] as? [Any] ?? []).prefix(Self.maximumPoints).map { color($0) }
        return .chart(CardChart(
            style: style, label: string(object["label"]), unit: string(object["unit"]), series: series, labels: labels, colors: colors,
            minimum: number(object["min"]), maximum: number(object["max"]),
            height: number(object["height"]).map { min(max($0, 40), 400) }
        ))
    }

    private func table(_ object: [String: Any]) -> CardItem {
        guard let list = object["rows"] as? [Any] else { return missing("rows", in: "table") }
        func cells(_ value: Any) -> [String] {
            (value as? [Any])?.prefix(8).map { string($0) ?? "" } ?? [string(value) ?? ""]
        }
        return .table(CardTable(
            headers: (object["headers"] as? [Any]).map { cells($0) } ?? [], rows: list.prefix(Self.maximumRows).map(cells)
        ))
    }

    private mutating func status(_ object: [String: Any]) -> CardItem {
        let known: [String: (icon: String, color: CardColor.Name)] = [
            "ok": ("checkmark.circle.fill", .green), "warning": ("exclamationmark.triangle.fill", .orange),
            "error": ("xmark.octagon.fill", .red), "off": ("circle.dashed", .secondary)
        ]
        let state = string(object["status"]).flatMap { name -> (icon: String, color: CardColor.Name)? in
            if known[name.lowercased()] == nil { warnings.append("不认识的 status“\(name.prefix(20))”，可以用 ok、warning、error、off。") }
            return known[name.lowercased()]
        }
        guard let icon = string(object["icon"]) ?? state?.icon else { return missing("icon 或 status", in: "icon") }
        return .status(CardStatus(
            icon: icon, label: string(object["label"]) ?? "", value: string(object["value"]),
            color: color(object["color"]) ?? state.map { .named($0.color) }
        ))
    }

    // MARK: 值

    /// 数字写成了带引号的文字也认。
    private func number(_ value: Any?) -> Double? {
        let result: Double?
        switch value {
        case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID(): result = number.doubleValue
        case let text as String: result = Double(text.trimmingCharacters(in: .whitespaces))
        default: result = nil
        }
        return result.flatMap { $0.isFinite ? $0 : nil }
    }

    /// 该写文字的地方写了数字也认。
    private func string(_ value: Any?) -> String? {
        switch value {
        case let text as String: return text
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "是" : "否" }
            return CardNumber.text(number.doubleValue)
        default: return nil
        }
    }

    private mutating func numbers(_ value: Any?) -> [Double] {
        guard let list = value as? [Any] else { return [] }
        if list.count > Self.maximumPoints { warnings.append("一条线最多 \(Self.maximumPoints) 个点，只画了最后的 \(Self.maximumPoints) 个。") }
        let recent = list.suffix(Self.maximumPoints)
        let numbers = recent.compactMap { number($0) }
        if numbers.count < recent.count { warnings.append("values 里有不是数字的内容，已跳过。") }
        return numbers
    }

    private mutating func option<Option: RawRepresentable & CaseIterable>(
        _ value: Any?, key: String
    ) -> Option? where Option.RawValue == String {
        guard let name = string(value) else { return nil }
        if let option = Option(rawValue: name.lowercased()) { return option }
        let known = Option.allCases.map(\.rawValue).joined(separator: "、")
        warnings.append("\(key) 不能写“\(name.prefix(20))”，可以用 \(known)。")
        return nil
    }

    private mutating func color(_ value: Any?) -> CardColor? {
        if let pair = value as? [String: Any],
           let light = string(pair["light"]).flatMap(CardColor.RGB.init(hex:)),
           let dark = string(pair["dark"]).flatMap(CardColor.RGB.init(hex:)) {
            return .adaptive(light: light, dark: dark)
        }
        guard let name = string(value) else {
            if value != nil, !(value is NSNull) { warnings.append("color 要写颜色名，或者 {\"light\": \"#…\", \"dark\": \"#…\"}。") }
            return nil
        }
        if let known = CardColor.Name(rawValue: name.lowercased()) { return .named(known) }
        if name.hasPrefix("#"), let rgb = CardColor.RGB(hex: name) { return .rgb(rgb) }
        warnings.append("不认识的颜色“\(name.prefix(20))”。")
        return nil
    }
}
