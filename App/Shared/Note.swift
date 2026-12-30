import SwiftUI

extension View {
    /// 一组设置下面的说明：靠左的小号灰字。macOS 14 和 15 默认会靠右，还用正文的字号。
    func note() -> some View {
        font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
