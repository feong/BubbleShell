import SwiftUI

/// 点一整行就展开或收起。
/// 系统的 DisclosureGroup 只有箭头那一小块能点；给它的文字再加点按手势，旁白的"点按"会算成两次，等于没点。
struct Disclosure<Label: View, Content: View>: View {
    @Binding var isOpen: Bool
    @ViewBuilder let content: () -> Content
    @ViewBuilder let label: () -> Label

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { isOpen.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                    label()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "已展开" : "已收起")
            if isOpen { content() }
        }
    }
}
