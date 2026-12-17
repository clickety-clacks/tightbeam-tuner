import Observation
import SwiftUI

/// Observable frame-synced state bridging RealityKit `SceneEvents.Update` into the head-anchored
/// `PeripheralIndicatorsHUD` SwiftUI attachment.
@MainActor
@Observable
final class PeripheralHUDState {
    var items: [PeripheralIndicatorItem] = []

    init(items: [PeripheralIndicatorItem] = []) {
        self.items = items
    }
}

/// Head-anchored HUD rendering smooth, continuous off-screen peripheral bubbles for open chat
/// windows outside the user's central FOV.
/// Tapping any bubble smoothly swings the turntable to bring that agent's chat front and center.
struct PeripheralIndicatorsHUD: View {
    let state: PeripheralHUDState
    let onSelectAgent: (String) -> Void

    private static let horizontalEdgeMargin: CGFloat = 116
    private static let verticalEdgeMargin: CGFloat = 58

    var body: some View {
        GeometryReader { proxy in
            let usableHalfWidth = max(1, proxy.size.width * 0.5 - Self.horizontalEdgeMargin)
            let usableHalfHeight = max(1, proxy.size.height * 0.5 - Self.verticalEdgeMargin)
            let centerX = proxy.size.width * 0.5
            let centerY = proxy.size.height * 0.5

            ZStack {
                ForEach(state.items) { item in
                    let point = CGPoint(
                        x: centerX + item.normalizedPosition.x * usableHalfWidth,
                        y: centerY + item.normalizedPosition.y * usableHalfHeight
                    )

                    PeripheralIndicatorBubble(item: item) {
                        onSelectAgent(item.agentID)
                    }
                    .opacity(Double(item.opacity))
                    .scaleEffect(0.88 + 0.12 * Double(item.slideProgress))
                    .position(point)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.clear)
    }
}

/// One peripheral directional indicator pill showing the agent window's name, direction chevron,
/// and matching animated yellow/green Metal flame halo when active.
struct PeripheralIndicatorBubble: View {
    let item: PeripheralIndicatorItem
    let onTap: () -> Void

    private var accentColor: Color {
        switch item.flameState {
        case .working:
            Color(red: 1.0, green: 0.78, blue: 0.22)
        case .answered:
            Color(red: 0.24, green: 0.94, blue: 0.54)
        case .none:
            Color.white.opacity(0.85)
        }
    }

    private var strokeColor: Color {
        switch item.flameState {
        case .working:
            Color(red: 1.0, green: 0.80, blue: 0.26).opacity(0.75)
        case .answered:
            Color(red: 0.24, green: 0.94, blue: 0.54).opacity(0.75)
        case .none:
            Color.white.opacity(0.28)
        }
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                if item.edgeSide == .left {
                    directionGlyph
                }

                Text(item.displayName)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 168, alignment: .leading)

                if item.edgeSide != .left {
                    directionGlyph
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background {
                Capsule(style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        Capsule(style: .continuous)
                            .fill(Color.black.opacity(0.38))
                    }
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(strokeColor, lineWidth: 1.25)
                    }
            }
            .flameHaloPill(state: item.flameState, haloWidth: 18)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.displayName), off-screen \(item.edgeSide.rawValue)")
        .accessibilityHint("Rotates workspace to center this agent chat window")
    }

    @ViewBuilder
    private var directionGlyph: some View {
        let symbolName = item.isBehindUser ? "chevron.right.2" : "chevron.right"
        Image(systemName: symbolName)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(accentColor)
            .rotationEffect(.radians(item.arrowAngleRadians))
            .frame(width: 18, height: 18)
    }
}
