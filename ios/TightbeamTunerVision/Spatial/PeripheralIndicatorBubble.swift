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

/// A "sign here" pointer flag: rounded at one end, with a triangular point at the other.
struct PointerFlagShape: Shape {
    var pointsLeft: Bool
    /// How far the triangular point reaches from its tip to where the flag reaches full height.
    var pointLength: CGFloat

    func path(in rect: CGRect) -> Path {
        let radius = rect.height / 2
        let point = min(pointLength, max(rect.width - radius, 0))
        var path = Path()
        if pointsLeft {
            let roundCenter = max(rect.maxX - radius, rect.minX + point)
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.minX + point, y: rect.minY))
            path.addLine(to: CGPoint(x: roundCenter, y: rect.minY))
            path.addArc(
                center: CGPoint(x: roundCenter, y: rect.midY), radius: radius,
                startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false
            )
            path.addLine(to: CGPoint(x: rect.minX + point, y: rect.maxY))
        } else {
            let roundCenter = min(rect.minX + radius, rect.maxX - point)
            path.move(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX - point, y: rect.maxY))
            path.addLine(to: CGPoint(x: roundCenter, y: rect.maxY))
            path.addArc(
                center: CGPoint(x: roundCenter, y: rect.midY), radius: radius,
                startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false
            )
            path.addLine(to: CGPoint(x: rect.maxX - point, y: rect.minY))
        }
        path.closeSubpath()
        return path
    }
}

/// A pointer flag at the edge of view naming an off-screen chat window, with the window's own
/// flame. Its point aims toward the window. Tapping it swings that window front and center.
struct PeripheralIndicatorBubble: View {
    let model: VisionAppModel
    let agentID: String
    let indicator: PeripheralIndicatorModel
    let onTap: () -> Void

    private static let pointLength: CGFloat = 22
    private static let haloWidth: CGFloat = 18

    private var flameState: ChatFlameState { model.flameState(for: agentID) }

    private var accentColor: Color {
        switch flameState {
        case .working: Color(red: 1.0, green: 0.78, blue: 0.22)
        case .answered: Color(red: 0.24, green: 0.94, blue: 0.54)
        case .none: .white
        }
    }

    private var pointsLeft: Bool { indicator.side == .left }

    private var flag: PointerFlagShape {
        PointerFlagShape(pointsLeft: pointsLeft, pointLength: Self.pointLength)
    }

    var body: some View {
        Button(action: onTap) {
            Text(model.displayName(for: agentID))
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 190)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.vertical, 9)
                // The point side leaves room for the point; the rounded side follows its curve.
                .padding(pointsLeft ? .trailing : .leading, 14)
                .padding(pointsLeft ? .leading : .trailing, Self.pointLength + 4)
                .background {
                    flag.fill(Color.black.opacity(0.62))
                    flag.stroke(accentColor.opacity(flameState == .none ? 0.3 : 0.75), lineWidth: 1.25)
                }
                .contentShape(.hoverEffect, flag)
                .hoverEffect()
        }
        .buttonStyle(.plain)
        .flameHaloPointerFlag(
            state: flameState,
            pointsLeft: pointsLeft,
            pointLength: Self.pointLength,
            haloWidth: Self.haloWidth
        )
        .accessibilityLabel("\(model.displayName(for: agentID)), off-screen \(indicator.side.rawValue)")
        .accessibilityHint("Rotates workspace to center this agent chat window")
    }
}
