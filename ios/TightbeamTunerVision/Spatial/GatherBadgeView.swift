import SwiftUI

/// The agent's name in large white text on an opaque badge, shown over its window while a fist
/// gathers the indicators.
struct GatherBadgeView: View {
    let model: VisionAppModel
    let agentID: String

    var body: some View {
        Text(model.displayName(for: agentID))
            .font(.system(size: 80, weight: .bold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 44)
            .padding(.vertical, 24)
            .background(RoundedRectangle(cornerRadius: 32, style: .continuous).fill(Color(white: 0.12)))
    }
}
