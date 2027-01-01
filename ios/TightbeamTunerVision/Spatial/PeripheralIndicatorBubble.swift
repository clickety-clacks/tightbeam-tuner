import Observation
import SwiftUI
import simd

/// What one indicator shows. Its position and opacity live on its RealityKit entity.
@MainActor
@Observable
final class PeripheralIndicatorModel {
    /// Which side of the fist it gathers on.
    @ObservationIgnored var side: PeripheralEdgeSide
    /// The way its point goes, as seen: +X right and +Y up, of length 1.
    private(set) var direction: SIMD2<Float>
    /// The drawn indicator's size in points, with room all round for its point and without its
    /// flame; zero until it is first laid out.
    @ObservationIgnored var viewSize: CGSize = .zero
    /// The room an indicator takes without its flame: its body, and its point beside it.
    var flagSize: CGSize {
        guard viewSize.width > 0 else { return .zero }
        return CGSize(width: viewSize.width - IndicatorPoint.length, height: viewSize.height - 2 * IndicatorPoint.length)
    }
    /// What the indicator covers without its flame, its point included, in points from its center with
    /// +Y down.
    var outline: CGRect? {
        guard viewSize.width > 0 else { return nil }
        let half = SIMD2(Float(viewSize.width), Float(viewSize.height)) / 2 - Float(IndicatorPoint.length)
        let tip = IndicatorPoint(toward: direction, body: RoundedBox(half: half, radius: min(half.x, half.y))).tip
        let low = simd_min(-half, tip), high = simd_max(half, tip)
        return CGRect(x: CGFloat(low.x), y: CGFloat(low.y), width: CGFloat(high.x - low.x), height: CGFloat(high.y - low.y))
    }
    /// The smallest turn of the point worth drawing again, in radians.
    private static let smallestTurn: Float = 0.25 * .pi / 180

    init(side: PeripheralEdgeSide, direction: SIMD2<Float>? = nil) {
        self.side = side
        self.direction = direction ?? SIMD2(side == .left ? -1 : 1, 0)
    }

    func point(toward direction: SIMD2<Float>) {
        guard simd_distance(direction, self.direction) > Self.smallestTurn else { return }
        self.direction = direction
    }
}

/// A "sign here" pointer flag: a body with round ends and a triangular point toward the window, at
/// any angle. As `progress` goes to 1 the point draws in and the body grows to fill the shape, until
/// it is a window's rounded rectangle.
struct PointerFlagShape: PointedOutline {
    var direction: SIMD2<Float>
    var progress: CGFloat = 0
    var scale: CGFloat = 1
    /// The window's corner radius at `progress` 1.
    var cornerRadius: CGFloat = 0

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let body = rect.insetBy(dx: pointLength, dy: pointLength)
        guard body.width > 0, body.height > 0 else { return Path() }
        let half = min(body.width, body.height) / 2
        let radius = min(half + (cornerRadius - half) * min(max(progress, 0), 1), half)
        return pointed(
            Path(roundedRect: body, cornerRadius: radius, style: .circular), filling: body,
            like: RoundedBox(half: SIMD2(Float(body.width), Float(body.height)) / 2, radius: Float(radius))
        )
    }
}

/// What a pinch on an indicator is doing. Locations are in points from the flag's center, in
/// the flag's own view (+Y down, +Z toward the user), with the size of that view, which has room
/// all round the flag for its point.
struct IndicatorPinchEvent: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case hand(HandSide?)
        case other
    }

    enum Phase: Equatable, Sendable {
        case began(location: SIMD3<Float>, flagSize: CGSize)
        case changed(location: SIMD3<Float>, flagSize: CGSize)
        case ended(location: SIMD3<Float>)
        /// The system ended the pinch without it opening.
        case cancelled
    }

    let id: UUID
    let source: Source
    let phase: Phase
}

/// A pointer flag at the edge of view naming an off-screen chat window, with the window's own
/// flame. Its point aims toward the window, at any angle, while the name stays upright. A short pinch on it swings that window front and
/// center; a long pinch picks the window up (see `IndicatorPinchHold`).
struct PeripheralIndicatorBubble: View {
    let model: VisionAppModel
    let agentID: String
    let indicator: PeripheralIndicatorModel
    let onTap: () -> Void
    let onPinch: (IndicatorPinchEvent) -> Void

    nonisolated static let haloWidth: CGFloat = 18

    private var flameState: ChatFlameState { model.flameState(for: agentID) }

#if DEBUG
    @Environment(\.colorScheme) private var colorScheme

    /// The color the decision-request dot is drawn in, for a UI test.
    private var uiTestDot: String? {
        model.repliedFeed.state.decisionPill(for: agentID).map { colorScheme == .dark ? $0.color.dark : $0.color.light }
    }
#endif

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

    var body: some View {
        let flag = PointerFlagShape(direction: indicator.direction)
        HStack(spacing: 8) {
            if let pill = model.repliedFeed.state.decisionPill(for: agentID) {
                DecisionPillDot(pill: pill)
            }
            Text(model.displayName(for: agentID))
        }
            .font(.system(size: 17, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: 190)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.vertical, 9)
            .padding(.horizontal, 14)
            .padding(IndicatorPoint.length)
            .background {
                flag.fill(Color.black.opacity(0.62))
                flag.stroke(accentColor.opacity(flameState == .none ? 0.3 : 0.75), lineWidth: 1.25)
            }
            .indicatorPinch(on: flag, indicator: indicator, onPinch: onPinch)
            .flameHaloPointerFlag(
                state: flameState,
                direction: indicator.direction,
                haloWidth: Self.haloWidth
            )
            .indicatorAccessibility(
                name: model.displayName(for: agentID),
                direction: indicator.direction,
                hint: "Rotates workspace to center this agent chat window",
                onTap: onTap
            )
#if DEBUG
            .onChange(of: uiTestDot, initial: true) { _, dot in UITestControls.indicatorDots[agentID] = dot }
            .onDisappear { UITestControls.indicatorDots[agentID] = nil }
#endif
    }
}
