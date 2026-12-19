import SwiftUI

/// A window's name in large white text on an opaque badge, the agent's or a browser window's site's,
/// shown over the window while a fist gathers the indicators.
struct GatherBadgeView: View {
    let model: VisionAppModel
    let windowKey: String
    let onSize: (CGSize) -> Void

    var body: some View {
        Text(model.windowName(forKey: windowKey))
            .font(.system(size: 80, weight: .bold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 44)
            .padding(.vertical, 24)
            .background(RoundedRectangle(cornerRadius: 32, style: .continuous).fill(Color(white: 0.12)))
            .onGeometryChange(for: CGSize.self) { $0.size } action: { onSize($0) }
    }
}
