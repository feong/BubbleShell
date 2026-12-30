import SwiftUI

private struct CardWidthKey: LayoutValueKey {
    static let defaultValue = 1
}

extension View {
    /// 在面板上占几列。
    func cardWidth(_ columns: Int) -> some View { layoutValue(key: CardWidthKey.self, value: columns) }
}

/// 按窗口宽度分成几列，从左到右一行行排，同一行的卡片一样高。
struct PanelLayout: Layout {
    var minimumWidth: CGFloat = 250
    var spacing: CGFloat = 14

    private struct Row {
        var items: [(index: Int, x: CGFloat, width: CGFloat)] = []
        var height: CGFloat = 0
    }

    private func rows(_ width: CGFloat, _ subviews: Subviews) -> [Row] {
        let count = max(1, Int((width + spacing) / (minimumWidth + spacing)))
        let column = (width - spacing * CGFloat(count - 1)) / CGFloat(count)
        var rows = [Row()]
        var used = 0
        for (index, subview) in subviews.enumerated() {
            let span = min(max(1, subview[CardWidthKey.self]), count)
            if used + span > count {
                rows.append(Row())
                used = 0
            }
            let itemWidth = column * CGFloat(span) + spacing * CGFloat(span - 1)
            let height = subview.sizeThatFits(ProposedViewSize(width: itemWidth, height: nil)).height
            rows[rows.count - 1].items.append((index, (column + spacing) * CGFloat(used), itemWidth))
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, height)
            used += span
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? minimumWidth
        let rows = rows(width, subviews)
        return CGSize(width: width, height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(rows.count - 1))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(bounds.width, subviews) {
            for item in row.items {
                subviews[item.index].place(
                    at: CGPoint(x: bounds.minX + item.x, y: y), proposal: ProposedViewSize(width: item.width, height: row.height)
                )
            }
            y += row.height + spacing
        }
    }
}
