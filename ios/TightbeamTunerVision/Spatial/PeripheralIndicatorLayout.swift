import Foundation
import simd

/// A flat panel in the scene: the agent list, or one window.
struct SpatialPanel: Equatable, Sendable {
    /// Panel-to-world transform. The panel faces its own +Z.
    var transform: simd_float4x4
    /// Extents of the panel around its own origin, in meters.
    var lower: SIMD2<Float>
    var upper: SIMD2<Float>

    var center: SIMD3<Float> {
        SIMD3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
    }

    /// How far the nearest part of the panel is from the head.
    func nearestDistance(from headTransform: simd_float4x4) -> Float {
        let headInPanel = transform.inverse * headTransform.columns.3
        let nearest = simd_clamp(SIMD2(headInPanel.x, headInPanel.y), lower, upper)
        return simd_length(SIMD3(headInPanel.x - nearest.x, headInPanel.y - nearest.y, headInPanel.z))
    }
}

/// One open window, chat or browser, by its key, as the indicator layout needs to see it.
struct PeripheralWindowInput: Equatable, Sendable {
    let agentID: String
    let panel: SpatialPanel
}

enum PeripheralEdgeSide: String, Equatable, Hashable, Sendable {
    case left
    case right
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

    /// The head's pose without its roll: it turns and tilts with the head, but its sideways axis
    /// stays level with the floor, so what rides on it never leans when the head does.
    static func leveled(_ head: simd_float4x4) -> simd_float4x4 {
        let forward = -SIMD3(head.columns.2.x, head.columns.2.y, head.columns.2.z)
        let up = SIMD3(head.columns.1.x, head.columns.1.y, head.columns.1.z)
        // Looking straight up or down, the head's up (or down) shows which way it faces.
        let heading = hypot(forward.x, forward.z) > 1e-4 ? forward : (forward.y < 0 ? up : -up)
        let yaw = atan2(-heading.x, -heading.z)
        let pitch = atan2(forward.y, hypot(forward.x, forward.z))
        var leveled = simd_float4x4(
            simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: pitch, axis: SIMD3(1, 0, 0))
        )
        leveled.columns.3 = head.columns.3
        return leveled
    }

    /// Turns a panel at `position` in `head`'s space so its front faces the head with its sideways
    /// axis level with the floor, whatever way the head frame itself is turned.
    static func levelOrientationFacingHead(from position: SIMD3<Float>, in head: simd_float4x4) -> simd_quatf {
        let world = head * SIMD4(position, 1)
        let toHead = head.columns.3 - world
        let yaw = atan2(toHead.x, toHead.z)
        let pitch = atan2(-toHead.y, hypot(toHead.x, toHead.z))
        let facing = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: pitch, axis: SIMD3(1, 0, 0))
        let headRotation = simd_quatf(simd_float3x3(
            SIMD3(head.columns.0.x, head.columns.0.y, head.columns.0.z),
            SIMD3(head.columns.1.x, head.columns.1.y, head.columns.1.z),
            SIMD3(head.columns.2.x, head.columns.2.y, head.columns.2.z)
        ))
        return (headRotation.inverse * facing).normalized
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
    /// How far from the head, in meters. Nearer than usual in a fisting ring, where the indicator
    /// is scaled to keep its apparent size.
    var distance: Float = PeripheralIndicatorLayout.distance
}

/// Places an indicator at the left or right side of the field of view for each open window
/// outside it. Indicators stack up and down their side clear of each other and of the agent list.
/// They draw over windows behind them and move aside only for a window in front of them,
/// nearer the user than they are.
enum PeripheralIndicatorLayout {
    /// Half of the headset's field of view.
    static let viewHalfAngles = SIMD2<Float>(45, 30) * (.pi / 180)
    /// How far from the head indicators are drawn, in meters.
    static let distance: Float = 1.0
    /// Where indicator centers sit left and right: well inside the edge of the view, toward its
    /// center, so they are seen without looking into the periphery.
    static let edgeAzimuth: Float = 30 * .pi / 180
    /// How far up or down its side an indicator goes toward a window above or below the view.
    static let sideReach: Float = 15 * .pi / 180
    /// How far up or down its side an indicator may be stacked to stay clear of the others.
    static let stackReach: Float = 25 * .pi / 180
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
        var panels: [AngularRect] = []
        if let agentList, let rect = AngularRect(panel: agentList, headTransform: headTransform) {
            panels.append(rect)
        }
        // Windows behind the indicators are drawn over; only those in front are kept clear of.
        panels += windows.map(\.panel).compactMap { panel in
            guard panel.nearestDistance(from: headTransform) < distance else { return nil }
            return AngularRect(panel: panel, headTransform: headTransform)
        }

        var wanted: [(agentID: String, side: PeripheralEdgeSide, along: Float, opacity: Float)] = []
        for window in windows {
            let local = headTransform.inverse * SIMD4(window.panel.center, 1)
            let center = SIMD3(local.x, local.y, local.z)
            let angles = HeadSpace.angles(of: center)
            let extent = window.panel.upper - window.panel.lower
            let windowDistance = max(simd_length(center), 0.01)
            let halfSize = SIMD2(atan(extent.x / 2 / windowDistance), atan(extent.y / 2 / windowDistance))
            // 0 when the window's center is at the edge of the view, 1 when its near side is.
            let outside = (simd_abs(angles) - viewHalfAngles) / halfSize
            let opacity = smoothstep(max(outside.x, outside.y))
            guard opacity > 0 else { continue }

            let side = side(azimuth: angles.x, previous: previous[window.agentID]?.side)
            let along = min(max(angles.y, -sideReach), sideReach)
            wanted.append((window.agentID, side, along, opacity))
        }
        wanted.sort { ($0.along, $0.agentID) < ($1.along, $1.agentID) }

        var indicators: [AngularRect] = []
        return wanted.map { item in
            let angles = freePosition(
                side: item.side,
                along: item.along,
                previous: previous[item.agentID].flatMap { $0.side == item.side ? $0.angles : nil },
                panels: panels,
                indicators: indicators
            )
            indicators.append(AngularRect(center: angles, halfSize: indicatorHalfAngles))
            return PeripheralIndicatorTarget(
                agentID: item.agentID, side: item.side, angles: angles, opacity: item.opacity
            )
        }
    }

    static func smoothstep(_ value: Float) -> Float {
        let t = min(max(value, 0), 1)
        return t * t * (3 - 2 * t)
    }

    private static func side(azimuth: Float, previous: PeripheralEdgeSide?) -> PeripheralEdgeSide {
        // Straight behind, left and right are equally near: keep the side until clearly past it.
        if let previous, abs(azimuth) > .pi - sideSwitchMargin {
            return previous
        }
        return azimuth >= 0 ? .right : .left
    }

    /// The free spot up or down its side nearest to where the indicator would like to be. When a
    /// window in front covers the whole side, indicators still stack clear of each other.
    private static func freePosition(
        side: PeripheralEdgeSide,
        along wanted: Float,
        previous: SIMD2<Float>?,
        panels: [AngularRect],
        indicators: [AngularRect]
    ) -> SIMD2<Float> {
        let step: Float = 0.5 * .pi / 180
        let count = Int((2 * stackReach / step).rounded())
        let azimuth = side == .left ? -edgeAzimuth : edgeAzimuth

        var best = SIMD2(azimuth, wanted)
        var bestCost = Float.infinity
        for candidate in [wanted] + (0...count).map({ -stackReach + Float($0) * step }) {
            let position = SIMD2(azimuth, candidate)
            let rect = AngularRect(center: position, halfSize: indicatorHalfAngles)
            let overlap = panels.reduce(Float(0)) { $0 + $1.overlapArea(with: rect) }
            let crowding = indicators.reduce(Float(0)) { $0 + $1.overlapArea(with: rect) }
            // Overlap outweighs any distance, and overlapping another indicator outweighs any
            // other overlap. A slight pull toward the current spot stops an indicator from
            // hopping between two equally good gaps.
            var cost = crowding * 1_000_000 + overlap * 10_000 + abs(candidate - wanted)
            if let previous { cost += simd_distance(position, previous) * 0.25 }
            if cost < bestCost {
                bestCost = cost
                best = position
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
        var distance: Float = PeripheralIndicatorLayout.distance
        /// `1` at the side of the view to `0` gathered round a fist.
        var sliding: Float = 1

        /// The drawn position: a fading indicator slides out past the edge of the view, or, gathered
        /// round a fist, stays on the ring.
        var drawnAngles: SIMD2<Float> {
            let slide = sliding * (1 - opacity) * 6 * .pi / 180
            return switch side {
            case .left: angles - SIMD2(slide, 0)
            case .right: angles + SIMD2(slide, 0)
            }
        }
    }

    private(set) var items: [String: Item] = [:]
    private static let responseRate: Float = 8
    private static let hidden: Float = 0.01

    /// How much of the way to its target an indicator moves in a frame.
    static func blend(deltaTime: Float) -> Float { 1 - exp(-responseRate * max(deltaTime, 0)) }

    /// Brings each indicator to within `distances`, at once.
    mutating func bringForward(to distances: [String: Float]) {
        for (agentID, distance) in distances {
            guard let item = items[agentID] else { continue }
            items[agentID]?.distance = min(item.distance, distance)
        }
    }

    /// `isGathered` is whether `targets` are round a fist.
    mutating func step(toward targets: [PeripheralIndicatorTarget], isGathered: Bool = false, deltaTime: Float) {
        let sliding: Float = isGathered ? 0 : 1
        let blend = Self.blend(deltaTime: deltaTime)
        let byID = Dictionary(targets.map { ($0.agentID, $0) }, uniquingKeysWith: { first, _ in first })

        for target in targets where items[target.agentID] == nil {
            items[target.agentID] = Item(side: target.side, angles: target.angles, opacity: 0, distance: target.distance, sliding: sliding)
        }
        for (agentID, current) in items {
            var item = current
            item.sliding += (sliding - item.sliding) * blend
            if let target = byID[agentID], target.side == item.side {
                item.angles += (target.angles - item.angles) * blend
                item.opacity += (target.opacity - item.opacity) * blend
                item.distance += (target.distance - item.distance) * blend
            } else {
                // Back in view, closed, or moving to another edge: leave this edge first.
                item.opacity -= item.opacity * blend
                if item.opacity < Self.hidden {
                    if let target = byID[agentID] {
                        item = Item(side: target.side, angles: target.angles, opacity: 0, distance: target.distance, sliding: sliding)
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
