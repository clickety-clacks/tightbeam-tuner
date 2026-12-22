import CoreGraphics
import Foundation
import simd

/// Tells a short pinch on an off-screen indicator from a long one. A short pinch is a tap, which
/// swings the indicator's window in front of the user. Holding the pinch for `holdDuration`
/// picks the window up: the indicator becomes the window, which travels with the hand until the
/// pinch opens and is then placed there.
struct IndicatorPinchHold: Sendable {
    /// How long a pinch is held before it picks the window up.
    static let holdDuration: TimeInterval = 0.5

    enum Phase: Equatable, Sendable {
        case idle
        case awaitingHand
        case pressing(since: TimeInterval)
        case carrying
        /// The hand moved before the window was picked up: the pinch drags the edge of the Safe Area
        /// the indicator stands on, and neither taps nor picks the window up.
        case draggingEdge
    }

    enum Outcome: Equatable, Sendable {
        case none
        /// A short pinch: what tapping an indicator does.
        case tap
        /// The pinch has been held long enough: the window starts coming out of the indicator.
        case carryBegan
        /// The pinch opened while carrying: put the window where it is.
        case place
        /// The system ended the pinch without it opening: put everything back.
        case cancel
        /// The pinch opened while dragging the edge of the Safe Area: keep it where it is.
        case setEdge
        /// The edge drag ended without the pinch opening: put the edge back.
        case cancelEdge
    }

    let id: UUID
    private(set) var source: IndicatorPinchEvent.Source
    var hasTrackedHand = false
    private(set) var phase: Phase

    init(id: UUID, since time: TimeInterval, source: IndicatorPinchEvent.Source = .other) {
        self.id = id
        self.source = source
        phase = .pressing(since: time)
    }

    mutating func identifyHand(from event: IndicatorPinchEvent.Source) {
        guard case .hand(nil) = source, case .hand(let side?) = event else { return }
        source = .hand(side)
    }

    mutating func awaitHand() { phase = .awaitingHand }

    /// The hand moved far enough before the window was picked up. Only a pinch still pressing, held
    /// for less than `holdDuration`, can start dragging the edge.
    mutating func beginEdgeDrag(at time: TimeInterval) -> Bool {
        guard case .pressing(let since) = phase, time - since < Self.holdDuration else { return false }
        phase = .draggingEdge
        return true
    }

    mutating func confirmHand(at time: TimeInterval) {
        if phase == .awaitingHand { phase = .pressing(since: time) }
    }

    /// Called every frame, so a still hand picks the window up on time.
    mutating func update(at time: TimeInterval) -> Outcome {
        guard case .pressing(let since) = phase, time - since >= Self.holdDuration else { return .none }
        phase = .carrying
        return .carryBegan
    }

    mutating func release() -> Outcome {
        defer { phase = .idle }
        switch phase {
        case .idle, .awaitingHand: return .none
        case .carrying: return .place
        case .pressing: return .tap
        case .draggingEdge: return .setEdge
        }
    }

    mutating func cancel() -> Outcome {
        defer { phase = .idle }
        switch phase {
        case .carrying: return .cancel
        case .draggingEdge: return .cancelEdge
        default: return .none
        }
    }
}

/// Dragging one edge of the Safe Area by the indicator on it: up and down for the top and bottom,
/// left and right for the sides. The hand is measured from where the drag began, in the head the
/// indicators rode on at that moment, so the edge and its indicators moving with the hand never move
/// what it is measured against.
struct SafeAreaEdgeDrag: Sendable {
    let agentID: String
    /// Chosen when the drag begins and kept to its end, even if the indicator moves round a corner.
    let edge: ViewSafeArea.Edge
    private let head: simd_float4x4
    private let start: SIMD2<Float>
    private let startDegrees: Double
    /// Where the edge is now, in degrees, within its range in Settings.
    private(set) var degrees: Double

    /// `hand` is where the pinch was when the drag began and `head` the indicators' head then, both in
    /// world space. `degrees` is where the edge was.
    init(agentID: String, edge: ViewSafeArea.Edge, head: simd_float4x4, hand: SIMD3<Float>, degrees: Double) {
        self.agentID = agentID
        self.edge = edge
        self.head = head
        start = Self.angles(of: hand, in: head)
        startDegrees = degrees
        self.degrees = degrees
    }

    /// Follows the hand at `hand`, in world space: the edge moves out as far as the hand moves out
    /// from the middle of the view along it.
    mutating func move(to hand: SIMD3<Float>) {
        let moved = (Self.angles(of: hand, in: head) - start) * (180 / .pi)
        let outward: Float = switch edge {
        case .top: moved.y
        case .bottom: -moved.y
        case .left: -moved.x
        case .right: moved.x
        }
        degrees = min(max(startDegrees + Double(outward), edge.range.lowerBound), edge.range.upperBound)
    }

    /// The Safe Area as set in Settings with this edge where the hand has it.
    func applied(to area: ViewSafeArea) -> ViewSafeArea {
        var area = area
        area[edge] = Float(degrees) * .pi / 180
        return area
    }

    private static func angles(of point: SIMD3<Float>, in head: simd_float4x4) -> SIMD2<Float> {
        let local = head.inverse * SIMD4(point, 1)
        return HeadSpace.angles(of: SIMD3(local.x, local.y, local.z))
    }
}

/// The morph from an indicator's pointer flag into its window, on a spring. At `0` it looks
/// exactly like the indicator: the same flag, the same size, in the same place and facing the
/// same way. At `1` it is the full window. In between the outline, size, place and turn all move
/// together, and the window's chat fades in inside the outline while the flag's fill and name
/// fade out, so something always fills the outline and nothing pops.
struct IndicatorWindowMorph: Equatable, Sendable {
    /// Natural frequency in radians per second, critically damped so it never overshoots: about
    /// 0.35 s to be most of the way there.
    static let stiffness: Float = 14

    private(set) var progress: Float = 0
    private var velocity: Float = 0
    var target: Float = 1

    var isSettled: Bool { abs(progress - target) < 0.001 && abs(velocity) < 0.01 }

    mutating func step(deltaTime: Float) {
        var remaining = max(deltaTime, 0)
        while remaining > 0 {
            let dt = min(remaining, 1 / 240)
            remaining -= dt
            velocity += (Self.stiffness * Self.stiffness * (target - progress) - 2 * Self.stiffness * velocity) * dt
            progress += velocity * dt
        }
        if isSettled || (target == 1 && progress > 1) || (target == 0 && progress < 0) {
            progress = target
            velocity = 0
        }
    }

    /// How much of the window's chat shows inside the outline.
    static func contentOpacity(_ progress: Float) -> Float {
        smoothstep(0.15, 0.6, progress)
    }

    /// How much of the flag's dark fill, edge and name show over the window.
    static func flagOpacity(_ progress: Float) -> Float {
        1 - smoothstep(0.45, 0.9, progress)
    }

    /// The window's halo, title and controls come in last, as the window reaches full size.
    static func chromeOpacity(_ progress: Float) -> Float {
        smoothstep(0.8, 1, progress)
    }

    /// The window entity's scale: the flag's width at `0`, the window's own at `1`.
    static func scale(_ progress: Float, flagWidth: Float, windowWidth: Float) -> Float {
        let start = windowWidth > 0 ? flagWidth / windowWidth : 1
        return start + (1 - start) * clamp(progress)
    }

    /// The outline's size in the window's own points. Because the whole window is scaled down to
    /// the flag's width at `0`, the outline there is as wide as the window and as tall as the flag
    /// at that scale; it grows to the window's height.
    static func outlineSize(_ progress: Float, flag: CGSize, window: CGSize) -> CGSize {
        let startHeight = flag.width > 0 ? flag.height * window.width / flag.width : window.height
        return CGSize(width: window.width, height: startHeight + (window.height - startHeight) * CGFloat(clamp(progress)))
    }

    /// Where the window is: on the indicator at `0`, on the hand at `1`.
    static func position(_ progress: Float, from indicator: SIMD3<Float>, to hand: SIMD3<Float>) -> SIMD3<Float> {
        indicator + (hand - indicator) * clamp(progress)
    }

    private static func clamp(_ value: Float) -> Float { min(max(value, 0), 1) }

    private static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = clamp((x - edge0) / (edge1 - edge0))
        return t * t * (3 - 2 * t)
    }
}

enum IndicatorCarryMath {
    /// Attachment points in a meter.
    static let pointsPerMeter: Float = 1360

    /// Where the hand has carried the window to: the pinch's movement in the indicator's own view
    /// (points, +Y down, +Z toward the user) taken into the space through the indicator's pose.
    static func carriedPoint(
        indicatorWorld: simd_float4x4,
        indicatorScale: Float,
        translation: SIMD3<Float>
    ) -> SIMD3<Float> {
        let local = SIMD3(translation.x, -translation.y, translation.z) * indicatorScale / pointsPerMeter
        let rotation = simd_float3x3(
            simd_normalize(SIMD3(indicatorWorld.columns.0.x, indicatorWorld.columns.0.y, indicatorWorld.columns.0.z)),
            simd_normalize(SIMD3(indicatorWorld.columns.1.x, indicatorWorld.columns.1.y, indicatorWorld.columns.1.z)),
            simd_normalize(SIMD3(indicatorWorld.columns.2.x, indicatorWorld.columns.2.y, indicatorWorld.columns.2.z))
        )
        let origin = SIMD3(indicatorWorld.columns.3.x, indicatorWorld.columns.3.y, indicatorWorld.columns.3.z)
        return origin + rotation * local
    }
}
