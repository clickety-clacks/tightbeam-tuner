import Observation
import SwiftUI

/// What one indicator shows. Its position and opacity live on its RealityKit entity.
@MainActor
@Observable
final class PeripheralIndicatorModel {
    var side: PeripheralEdgeSide

    init(side: PeripheralEdgeSide) {
        self.side = side
    }
}

/// A pill at the edge of view naming an off-screen chat window, with the window's own flame.
/// Tapping it swings that window front and center.
struct PeripheralIndicatorBubble: View {
    let model: VisionAppModel
    let agentID: String
    let indicator: PeripheralIndicatorModel
    let onTap: () -> Void

    private var flameState: ChatFlameState { model.flameState(for: agentID) }

    private var accentColor: Color {
        switch flameState {
        case .working: Color(red: 1.0, green: 0.78, blue: 0.22)
        case .answered: Color(red: 0.24, green: 0.94, blue: 0.54)
        case .none: .white
        }
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                if indicator.side == .left { arrow }
                Text(model.displayName(for: agentID))
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 190)
                    .fixedSize(horizontal: true, vertical: false)
                if indicator.side != .left { arrow }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background {
                Capsule(style: .continuous)
                    .fill(Color.black.opacity(0.62))
                    .strokeBorder(accentColor.opacity(flameState == .none ? 0.3 : 0.75), lineWidth: 1.25)
            }
            .contentShape(.hoverEffect, Capsule())
            .hoverEffect()
        }
        .buttonStyle(.plain)
        .flameHaloPill(state: flameState, haloWidth: 18)
        .accessibilityLabel("\(model.displayName(for: agentID)), off-screen \(indicator.side.rawValue)")
        .accessibilityHint("Rotates workspace to center this agent chat window")
    }

    private var arrow: some View {
        Image(systemName: arrowSymbol)
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(accentColor)
    }

    private var arrowSymbol: String {
        switch indicator.side {
        case .left: "chevron.left"
        case .right: "chevron.right"
        case .top: "chevron.up"
        case .bottom: "chevron.down"
        }
    }
}
