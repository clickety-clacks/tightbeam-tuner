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

extension WindowQuad {
    /// `panel` as seen from the head: in the space of `headTransform`, where the eye is the origin.
    init(_ panel: SpatialPanel, inHead headTransform: simd_float4x4) {
        let inHead = headTransform.inverse * panel.transform
        let center2D = (panel.lower + panel.upper) / 2
        let half = (panel.upper - panel.lower) / 2
        let center = inHead * SIMD4(center2D.x, center2D.y, 0, 1)
        self.init(
            center: SIMD3(center.x, center.y, center.z),
            right: SIMD3(inHead.columns.0.x, inHead.columns.0.y, inHead.columns.0.z),
            up: SIMD3(inHead.columns.1.x, inHead.columns.1.y, inHead.columns.1.z),
            halfWidth: half.x,
            halfHeight: half.y
        )
    }
}

/// Something that could cover a gathered indicator, where it is drawn and as large.
struct CoveringPanel: Equatable, Sendable {
    var panel: SpatialPanel
    /// The indicator whose window this is, while it is carried out of it or goes back in. The window
    /// starts from where the indicator is, so it leaves that one there.
    var carriedFrom: String?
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
        // Windows behind the indicators are drawn over; only what is in front hides them, worked
        // out in true 3D from the eye: each panel's shadow on the indicator (see `WindowOcclusion`).
        // A panel no nearer than the indicators anywhere can hide none of them.
        let panels = windows.map(\.panel)
            .filter { $0.nearestDistance(from: headTransform) < distance }
            .map { WindowQuad($0, inHead: headTransform) }
        // The agent list is kept clear of whichever is in front.
        let list = agentList.map { WindowQuad($0, inHead: headTransform) }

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
                agentList: list,
                indicators: indicators
            )
            indicators.append(AngularRect(center: angles, halfSize: indicatorHalfAngles))
            return PeripheralIndicatorTarget(
                agentID: item.agentID, side: item.side, angles: angles, opacity: item.opacity
            )
        }
    }

    /// An indicator's panel, facing the head (the origin of head space).
    static func quad(at angles: SIMD2<Float>, distance: Float) -> WindowQuad {
        let center = HeadSpace.point(at: angles, distance: distance)
        let toHead = -simd_normalize(center)
        let right = simd_normalize(simd_cross(SIMD3(0, 1, 0), toHead))
        return WindowQuad(
            center: center, right: right, up: simd_cross(toHead, right),
            halfWidth: distance * tan(indicatorHalfAngles.x), halfHeight: distance * tan(indicatorHalfAngles.y)
        )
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
        panels: [WindowQuad],
        agentList: WindowQuad?,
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
            let indicator = quad(at: position, distance: distance)
            var overlap = panels.reduce(Float(0)) { $0 + WindowOcclusion.hiddenArea(of: indicator, by: $1, from: .zero) }
            if let agentList {
                overlap += WindowOcclusion.hiddenArea(of: indicator, by: agentList, from: .zero)
                    + WindowOcclusion.hiddenArea(of: agentList, by: indicator, from: .zero)
            }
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

/// Moves and fades indicators toward their layout targets, each on its own damped spring
/// (`LayoutSpring`).
struct PeripheralIndicatorAnimator: Sendable {
    struct Item: Equatable, Sendable {
        var side: PeripheralEdgeSide
        var angles: SIMD2<Float>
        var opacity: Float
        var distance: Float = PeripheralIndicatorLayout.distance
        /// `1` at the side of the view to `0` gathered round a fist.
        var sliding: Float = 1
        /// How fast angles, opacity and distance are changing.
        var velocity: SIMD4<Float> = .zero
        var slidingVelocity: Float = 0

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
    /// The springs' natural frequency, in radians per second: Settings "Off-screen window indicators".
    var stiffness: Float = ImmersiveFollowSpring.indicators.defaultStiffness
    private static let hidden: Float = 0.01

    /// Whether any indicator is round a fist, or still on its way back from one.
    var isAwayFromSides: Bool { items.values.contains { $0.sliding < 0.99 } }

    /// Brings each indicator near enough, at once, for the line of `ring` to be beneath it and none of
    /// `panels` to cover it.
    mutating func raise(
        above ring: GatherRing, inFrontOf panels: [(quad: WindowQuad, distance: Float, carriedFrom: String?)], flags: [String: SIMD2<Float>]
    ) {
        for (agentID, item) in items {
            let half = PeripheralIndicatorRing.room(for: agentID, flags: flags)
            let above = ring.distance(above: HeadSpace.point(at: item.drawnAngles, distance: 1), half: half, atMost: item.distance)
            let covering = panels.filter { $0.carriedFrom != agentID }.map { (quad: $0.quad, distance: $0.distance) }
            items[agentID]?.distance = PeripheralIndicatorRing.distance(inFrontOf: covering, at: item.drawnAngles, half: half, atMost: above)
        }
    }

    /// `isGathered` is whether `targets` are round a fist.
    mutating func step(toward targets: [PeripheralIndicatorTarget], isGathered: Bool = false, deltaTime: Float) {
        let sliding: Float = isGathered ? 0 : 1
        let byID = Dictionary(targets.map { ($0.agentID, $0) }, uniquingKeysWith: { first, _ in first })

        for target in targets where items[target.agentID] == nil {
            items[target.agentID] = Item(side: target.side, angles: target.angles, opacity: 0, distance: target.distance, sliding: sliding)
        }
        for (agentID, current) in items {
            var item = current
            let onItsSide = byID[agentID].flatMap { $0.side == item.side ? $0 : nil }
            // Back in view, closed, or moving to another edge: leave this edge first, until a
            // frame has been drawn without it.
            if onItsSide == nil, current.opacity < Self.hidden {
                items[agentID] = byID[agentID].map {
                    Item(side: $0.side, angles: $0.angles, opacity: 0, distance: $0.distance, sliding: sliding)
                }
                continue
            }
            let goal = onItsSide.map { SIMD4($0.angles.x, $0.angles.y, $0.opacity, $0.distance) }
                ?? SIMD4(item.angles.x, item.angles.y, 0, item.distance)
            var state = SIMD4(item.angles.x, item.angles.y, item.opacity, item.distance)
            LayoutSpring.step(&state, &item.velocity, toward: goal, omega: stiffness, deltaTime: deltaTime)
            item.angles = SIMD2(state.x, state.y)
            item.opacity = min(max(state.z, 0), 1)
            item.distance = state.w
            LayoutSpring.step(&item.sliding, &item.slidingVelocity, toward: sliding, omega: stiffness, deltaTime: deltaTime)
            items[agentID] = item
        }
    }
}

/// Every off-screen window indicator, worked out each frame from the drawn windows: where it
/// belongs at the side of the view (`PeripheralIndicatorLayout`), gathered into a ring around a
/// fist during a gather (`PeripheralIndicatorRing`), and drawn on its spring, in the space of the
/// head it follows on its own spring.
struct ImmersiveIndicatorModel: Sendable {
    /// The head the indicators ride on, following the user's head on a spring.
    private(set) var follower = SpringPoseFollower(stiffness: ImmersiveFollowSpring.indicators.defaultStiffness)
    /// Last frame's places along the sides, so an indicator keeps its side and its gap.
    private(set) var targets: [String: PeripheralIndicatorTarget] = [:]
    private(set) var animator = PeripheralIndicatorAnimator()
    private(set) var isGathering = false
    /// From when they set off to a fist until they are back at the sides.
    var areGathered: Bool { isGathering || animator.isAwayFromSides }
    /// The circle round the fist that gathered indicators stand on, as drawn, in the space of the
    /// head they ride on. It springs with them, so they move together. Kept after the fist opens,
    /// so it can fade out where it was.
    private(set) var ring: GatherRing?
    private var ringVelocity: SIMD4<Float> = .zero

    var items: [String: PeripheralIndicatorAnimator.Item] { animator.items }

    /// `head` is the level head; `windows` are in world space. `flags` is half
    /// the angular size of each flag as drawn, so the gathered flags have room side by side and the
    /// circle runs beneath them, never in front. `fist` is where a fist gathering the indicators is, in
    /// world space, if any, and `panels` everything that could cover them, where it is drawn.
    mutating func step(
        deltaTime: Float,
        head: simd_float4x4,
        stiffness: Float,
        windows: [PeripheralWindowInput],
        agentList: SpatialPanel?,
        flags: [String: SIMD2<Float>] = [:],
        fist: SIMD3<Float>?,
        panels: [CoveringPanel] = []
    ) {
        follower.stiffness = stiffness
        animator.stiffness = stiffness
        let indicatorHead = follower.step(toward: head, deltaTime: deltaTime)
        let natural = PeripheralIndicatorLayout.layout(
            windows: windows,
            agentList: agentList,
            headTransform: indicatorHead,
            previous: targets
        )
        targets = Dictionary(uniqueKeysWithValues: natural.map { ($0.agentID, $0) })
        let fromWorld = indicatorHead.inverse
        func inHead(_ point: SIMD3<Float>) -> SIMD3<Float> {
            let local = fromWorld * SIMD4(point, 1)
            return SIMD3(local.x, local.y, local.z)
        }
        var shown = natural
        let wasGathering = isGathering
        isGathering = fist != nil
        if let fist {
            let eye = SIMD3(indicatorHead.columns.3.x, indicatorHead.columns.3.y, indicatorHead.columns.3.z)
            let gathered = PeripheralIndicatorRing.arrange(
                natural: natural,
                fist: inHead(fist),
                up: simd_normalize(inHead(eye + SIMD3(0, 1, 0))),
                flags: flags
            )
            shown = gathered.targets
            if wasGathering, ring != nil {
                ring?.step(toward: gathered.ring, velocity: &ringVelocity, stiffness: stiffness, deltaTime: deltaTime)
            } else {
                ring = gathered.ring
                ringVelocity = .zero
            }
        }
        animator.step(toward: shown, isGathered: isGathering, deltaTime: deltaTime)
        // On their way to the ring or back, they may pass over its line.
        if areGathered, let ring {
            let panels = panels.map {
                (quad: WindowQuad($0.panel, inHead: indicatorHead), distance: $0.panel.nearestDistance(from: indicatorHead), carriedFrom: $0.carriedFrom)
            }
            animator.raise(above: ring, inFrontOf: panels, flags: flags)
        }
    }

    /// Where an indicator is drawn in the space, and the way it faces.
    func worldPose(of agentID: String) -> (position: SIMD3<Float>, orientation: simd_quatf)? {
        guard let item = items[agentID], let head = follower.transform else { return nil }
        let inHead = HeadSpace.point(at: item.drawnAngles, distance: item.distance)
        let world = head * SIMD4(inHead, 1)
        return (SIMD3(world.x, world.y, world.z),
                simd_quatf(head) * HeadSpace.levelOrientationFacingHead(from: inHead, in: head))
    }

    mutating func reset() {
        self = ImmersiveIndicatorModel()
    }
}
