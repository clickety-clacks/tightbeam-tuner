import Observation
import SwiftUI

/// What one indicator shows. Its position and opacity live on its RealityKit entity.
@MainActor
@Observable
final class PeripheralIndicatorModel {
    var side: PeripheralEdgeSide
    /// The drawn flag's size in points, without its flame; zero until it is first laid out.
    @ObservationIgnored var flagSize: CGSize = .zero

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

/// What a pinch on an indicator is doing. Locations are in points from the flag's center, in
/// the flag's own view (+Y down, +Z toward the user), with the flag's size.
enum IndicatorPinchEvent: Equatable, Sendable {
    case changed(location: SIMD3<Float>, flagSize: CGSize)
    case ended(location: SIMD3<Float>, flagSize: CGSize)
    /// The system ended the pinch without it opening.
    case cancelled
}

/// A pointer flag at the edge of view naming an off-screen chat window, with the window's own
/// flame. Its point aims toward the window. A short pinch on it swings that window front and
/// center; a long pinch picks the window up (see `IndicatorPinchHold`).
struct PeripheralIndicatorBubble: View {
    let model: VisionAppModel
    let agentID: String
    let indicator: PeripheralIndicatorModel
    let onTap: () -> Void
    let onPinch: (IndicatorPinchEvent) -> Void

    static let pointLength: CGFloat = 22
    nonisolated static let haloWidth: CGFloat = 18

    @GestureState private var isPinching = false
    @State private var pinchEnded = false
    @State private var flagSize: CGSize = .zero

    private var flameState: ChatFlameState { model.flameState(for: agentID) }

    var accentColor: Color {
        Self.accentColor(for: flameState)
    }

    static func accentColor(for flameState: ChatFlameState) -> Color {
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

    private func fromCenter(_ point: Point3D) -> SIMD3<Float> {
        SIMD3(
            Float(point.x - flagSize.width / 2),
            Float(point.y - flagSize.height / 2),
            Float(point.z)
        )
    }

    private var pinch: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isPinching) { _, pinching, _ in pinching = true }
            .onChanged { value in
                pinchEnded = false
                onPinch(.changed(location: fromCenter(value.location3D), flagSize: flagSize))
            }
            .onEnded { value in
                pinchEnded = true
                onPinch(.ended(location: fromCenter(value.location3D), flagSize: flagSize))
            }
    }

    var body: some View {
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
            .onGeometryChange(for: CGSize.self) { $0.size } action: {
                flagSize = $0
                indicator.flagSize = $0
            }
            .contentShape(flag)
            .contentShape(.hoverEffect, flag)
            .hoverEffect()
            .gesture(pinch)
            .onChange(of: isPinching) { _, pinching in
                // The pinch ended without `onEnded`: the system took it away.
                if !pinching && !pinchEnded { onPinch(.cancelled) }
            }
            .flameHaloPointerFlag(
                state: flameState,
                pointsLeft: pointsLeft,
                pointLength: Self.pointLength,
                haloWidth: Self.haloWidth
            )
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onTap() }
            .accessibilityLabel("\(model.displayName(for: agentID)), off-screen \(indicator.side.rawValue)")
            .accessibilityHint("Rotates workspace to center this agent chat window")
    }
}
