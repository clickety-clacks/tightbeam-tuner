import Foundation
import simd

/// A flat panel in the scene: the agent list, or one chat window.
struct SpatialPanel: Equatable, Sendable {
    /// Panel-to-world transform. The panel faces its own +Z.
    var transform: simd_float4x4
    /// Extents of the panel around its own origin, in meters.
    var lower: SIMD2<Float>
    var upper: SIMD2<Float>

    var center: SIMD3<Float> {
        SIMD3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
    }
}

/// One open chat window, as the indicator layout needs to see it.
struct PeripheralWindowInput: Equatable, Sendable {
    let agentID: String
    let panel: SpatialPanel
}

enum PeripheralEdgeSide: String, Equatable, Hashable, Sendable {
    case left
    case right
    case top
    case bottom
}

/// A region of the view in head space, in radians. Azimuth grows to the right, elevation upward.
struct AngularRect: Equatable, Sendable {
    var azimuth: ClosedRange<Float>
    var elevation: ClosedRange<Float>

    init(azimuth: ClosedRange<Float>, elevation: ClosedRange<Float>) {
        self.azimuth = azimuth
        self.elevation = elevation
    }

    init(center: SIMD2<Float>, halfSize: SIMD2<Float>) {
        azimuth = (center.x - halfSize.x)...(center.x + halfSize.x)
        elevation = (center.y - halfSize.y)...(center.y + halfSize.y)
    }

    /// The region a panel covers, or nil when any of it is beside or behind the head.
    init?(panel: SpatialPanel, headTransform: simd_float4x4) {
        let headFromPanel = headTransform.inverse * panel.transform
        var low = SIMD2<Float>(repeating: .infinity)
        var high = SIMD2<Float>(repeating: -.infinity)
        for x in [panel.lower.x, panel.upper.x] {
            for y in [panel.lower.y, panel.upper.y] {
                let corner = headFromPanel * SIMD4(x, y, 0, 1)
                guard corner.z < -0.01 else { return nil }
                let direction = HeadSpace.angles(of: SIMD3(corner.x, corner.y, corner.z))
                low = simd_min(low, direction)
                high = simd_max(high, direction)
            }
        }
        self.init(azimuth: low.x...high.x, elevation: low.y...high.y)
    }

    func overlapArea(with other: AngularRect) -> Float {
        let width = min(azimuth.upperBound, other.azimuth.upperBound)
            - max(azimuth.lowerBound, other.azimuth.lowerBound)
        let height = min(elevation.upperBound, other.elevation.upperBound)
            - max(elevation.lowerBound, other.elevation.lowerBound)
        return max(width, 0) * max(height, 0)
    }
}

enum HeadSpace {
    /// Azimuth (`0` ahead, positive right, `±pi` behind) and elevation (positive up) in radians.
    static func angles(of point: SIMD3<Float>) -> SIMD2<Float> {
        SIMD2(atan2(point.x, -point.z), atan2(point.y, hypot(point.x, point.z)))
    }

    static func point(at angles: SIMD2<Float>, distance: Float) -> SIMD3<Float> {
        SIMD3(
            distance * cos(angles.y) * sin(angles.x),
            distance * sin(angles.y),
            -distance * cos(angles.y) * cos(angles.x)
        )
    }
}

/// Where one indicator belongs this frame.
struct PeripheralIndicatorTarget: Equatable, Sendable {
    let agentID: String
    let side: PeripheralEdgeSide
    /// Head-space azimuth and elevation of the indicator's center.
    let angles: SIMD2<Float>
    /// `0` while the window is in view, `1` once all of it has left the view.
    let opacity: Float
}

/// Places an indicator at the edge of the field of view for each chat window outside it, clear of
/// the agent list and of the chat windows that are in view.
enum PeripheralIndicatorLayout {
    /// Half of the headset's field of view.
    static let viewHalfAngles = SIMD2<Float>(45, 30) * (.pi / 180)
    /// Where indicator centers sit: as far out as a whole indicator still fits in the view.
    static let edgeAngles = SIMD2<Float>(38, 25) * (.pi / 180)
    /// How far up or down the left and right edges indicators spread. Farther, and they would
    /// drop out of the corners of the view.
    static let sideReach: Float = 20 * .pi / 180
    /// Half the angular size of an indicator with a long name, including its flame.
    static let indicatorHalfAngles = SIMD2<Float>(6, 2) * (.pi / 180)
    /// How far past straight behind a window must swing before its indicator changes sides.
    static let sideSwitchMargin: Float = 8 * .pi / 180

    static func layout(
        windows: [PeripheralWindowInput],
        agentList: SpatialPanel?,
        headTransform: simd_float4x4,
        previous: [String: PeripheralIndicatorTarget] = [:]
    ) -> [PeripheralIndicatorTarget] {
        var occupied: [AngularRect] = []
        if let agentList, let rect = AngularRect(panel: agentList, headTransform: headTransform) {
            occupied.append(rect)
        }
        occupied += windows.compactMap { AngularRect(panel: $0.panel, headTransform: headTransform) }

        var wanted: [(agentID: String, side: PeripheralEdgeSide, along: Float, opacity: Float)] = []
        for window in windows {
            let local = headTransform.inverse * SIMD4(window.panel.center, 1)
            let center = SIMD3(local.x, local.y, local.z)
            let angles = HeadSpace.angles(of: center)
            let extent = window.panel.upper - window.panel.lower
            let distance = max(simd_length(center), 0.01)
            let halfSize = SIMD2(atan(extent.x / 2 / distance), atan(extent.y / 2 / distance))
            // 0 when the window's center is at the edge of the view, 1 when its near side is.
            let outside = (simd_abs(angles) - viewHalfAngles) / halfSize
            let opacity = smoothstep(max(outside.x, outside.y))
            guard opacity > 0 else { continue }

            let side = side(angles: angles, outside: outside, previous: previous[window.agentID]?.side)
            let along = side == .left || side == .right
                ? min(max(angles.y, -sideReach), sideReach)
                : min(max(angles.x, -edgeAngles.x), edgeAngles.x)
            wanted.append((window.agentID, side, along, opacity))
        }
        wanted.sort { ($0.along, $0.agentID) < ($1.along, $1.agentID) }

        return wanted.map { item in
            let angles = freePosition(
                side: item.side,
                along: item.along,
                previous: previous[item.agentID].flatMap { $0.side == item.side ? $0.angles : nil },
                occupied: occupied
            )
            occupied.append(AngularRect(center: angles, halfSize: indicatorHalfAngles))
            return PeripheralIndicatorTarget(
                agentID: item.agentID, side: item.side, angles: angles, opacity: item.opacity
            )
        }
    }

    static func smoothstep(_ value: Float) -> Float {
        let t = min(max(value, 0), 1)
        return t * t * (3 - 2 * t)
    }

    private static func side(
        angles: SIMD2<Float>,
        outside: SIMD2<Float>,
        previous: PeripheralEdgeSide?
    ) -> PeripheralEdgeSide {
        guard outside.x >= outside.y else { return angles.y >= 0 ? .top : .bottom }
        // Straight behind, left and right are equally near: keep the side until clearly past it.
        if let previous, previous == .left || previous == .right,
           abs(angles.x) > .pi - sideSwitchMargin {
            return previous
        }
        return angles.x >= 0 ? .right : .left
    }

    /// The free spot on an edge nearest to where the indicator would like to be. When a side edge
    /// is full, further indicators stand next to it, one column in.
    private static func freePosition(
        side: PeripheralEdgeSide,
        along wanted: Float,
        previous: SIMD2<Float>?,
        occupied: [AngularRect]
    ) -> SIMD2<Float> {
        let step: Float = 0.5 * .pi / 180
        let vertical = side == .left || side == .right
        let limit = vertical ? sideReach : edgeAngles.x
        let count = Int((2 * limit / step).rounded())

        func angles(_ along: Float, column: Int) -> SIMD2<Float> {
            let x = edgeAngles.x - Float(column) * indicatorHalfAngles.x * 2.1
            return switch side {
            case .left: SIMD2(-x, along)
            case .right: SIMD2(x, along)
            case .top: SIMD2(along, edgeAngles.y)
            case .bottom: SIMD2(along, -edgeAngles.y)
            }
        }

        var best = angles(wanted, column: 0)
        var bestCost = Float.infinity
        for column in 0..<(vertical ? 3 : 1) {
            for candidate in [wanted] + (0...count).map({ -limit + Float($0) * step }) {
                let position = angles(candidate, column: column)
                let rect = AngularRect(center: position, halfSize: indicatorHalfAngles)
                let overlap = occupied.reduce(Float(0)) { $0 + $1.overlapArea(with: rect) }
                // Overlap outweighs any distance. A slight pull toward the current spot stops an
                // indicator from hopping between two equally good gaps.
                var cost = overlap * 10_000 + abs(candidate - wanted) + Float(column)
                if let previous { cost += simd_distance(position, previous) * 0.25 }
                if cost < bestCost {
                    bestCost = cost
                    best = position
                }
            }
        }
        return best
    }
}

/// Moves and fades indicators smoothly from frame to frame toward their layout targets.
struct PeripheralIndicatorAnimator: Sendable {
    struct Item: Equatable, Sendable {
        var side: PeripheralEdgeSide
        var angles: SIMD2<Float>
        var opacity: Float

        /// The drawn position: a fading indicator slides out past the edge of the view.
        var drawnAngles: SIMD2<Float> {
            let slide = (1 - opacity) * 6 * .pi / 180
            return switch side {
            case .left: angles - SIMD2(slide, 0)
            case .right: angles + SIMD2(slide, 0)
            case .top: angles + SIMD2(0, slide)
            case .bottom: angles - SIMD2(0, slide)
            }
        }
    }

    private(set) var items: [String: Item] = [:]
    private static let responseRate: Float = 8
    private static let hidden: Float = 0.01

    mutating func step(toward targets: [PeripheralIndicatorTarget], deltaTime: Float) {
        let blend = 1 - exp(-Self.responseRate * max(deltaTime, 0))
        let byID = Dictionary(targets.map { ($0.agentID, $0) }, uniquingKeysWith: { first, _ in first })

        for target in targets where items[target.agentID] == nil {
            items[target.agentID] = Item(side: target.side, angles: target.angles, opacity: 0)
        }
        for (agentID, current) in items {
            var item = current
            if let target = byID[agentID], target.side == item.side {
                item.angles += (target.angles - item.angles) * blend
                item.opacity += (target.opacity - item.opacity) * blend
            } else {
                // Back in view, closed, or moving to another edge: leave this edge first.
                item.opacity -= item.opacity * blend
                if item.opacity < Self.hidden {
                    if let target = byID[agentID] {
                        item = Item(side: target.side, angles: target.angles, opacity: 0)
                    } else {
                        items[agentID] = nil
                        continue
                    }
                }
            }
            items[agentID] = item
        }
    }
}
