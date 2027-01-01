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
    /// The panel's own size and drawn place, used for the indicator's visibility and heading.
    let panel: SpatialPanel
    /// The drawn surface that can cover a flag, including the flame where it extends beyond the window.
    var coveringPanel: SpatialPanel? = nil
    /// The separate Settings tab strip when it can cover a flag.
    var tabStrip: SpatialPanel? = nil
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

    /// The elevation from level, in radians, at which the direction toward `point` meets the line
    /// `elevation` radians above straight ahead of a head whose up is `headUp`. Both are in a level
    /// frame on that head: the answer is `elevation` while the head is level, and higher or lower as
    /// it tilts up or down. Nil where the head is tilted so far that no direction that way meets it.
    static func levelElevation(
        ofViewElevation elevation: Float, toward point: SIMD3<Float>, headUp: SIMD3<Float>
    ) -> Float? {
        let ahead = hypot(point.x, point.z)
        // How far the head's up leans toward the point, and what is left of it for the direction to
        // turn against as it goes up or down.
        let lean = ahead > 0 ? (point.x * headUp.x + point.z * headUp.z) / ahead : 0
        let turn = hypot(lean, headUp.y)
        guard turn > abs(sin(elevation)) else { return nil }
        let level = asin(sin(elevation) / turn) - atan2(lean, headUp.y)
        return abs(level) < .pi / 2 ? level : nil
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
    /// The side its window is on, which is the side of a fist it gathers on.
    let side: PeripheralEdgeSide
    /// Head-space azimuth and elevation of the indicator's center.
    let angles: SIMD2<Float>
    /// `0` while the window is in view, `1` once all of it has left the view.
    let opacity: Float
    /// How far from the head, in meters. Nearer than usual in a fisting ring, where the indicator
    /// is scaled to keep its apparent size.
    var distance: Float = PeripheralIndicatorLayout.distance
    /// The way to turn to its window, in head space (see `PeripheralIndicatorLayout.heading`).
    var heading = SIMD3<Float>(0, 0, -1)
    /// Its turn to be placed: how far along the edge its window's direction is from the middle of a side,
    /// or of the top or bottom, as of when that last changed clearly.
    var turn: Float = 0
    /// Which line it stands on: `0` is the edge of the safe area, and the others are farther out round it.
    var line = 0
}

/// The line just inside the edge of the view that indicators stand on, all the way round it: a
/// rectangle with rounded corners, in azimuth and elevation. A place on it is how far round it is,
/// counterclockwise from the middle of the right side, in radians of view.
struct PeripheralEdgeLine: Sendable {
    private let box: RoundedBox
    /// The middle of the rectangle, above or below straight ahead when the top and bottom differ.
    private let middle: SIMD2<Float>
    private var corner: SIMD2<Float> { simd_max(box.half - box.radius, .zero) }

    /// Round the edge of `area`, or `out` farther out all round.
    init(_ area: ViewSafeArea, out: Float = 0) {
        box = RoundedBox(
            half: SIMD2((area.left + area.right) / 2, (area.top + area.bottom) / 2) + out,
            radius: PeripheralIndicatorLayout.cornerRadius + out
        )
        middle = SIMD2((area.right - area.left) / 2, (area.top - area.bottom) / 2)
    }

    /// From the middle of a side to the middle of the top or bottom.
    private var quarter: Float { corner.y + box.radius * .pi / 2 + corner.x }
    var length: Float { 4 * quarter }

    /// Where the line is met going from straight ahead in `direction` (of length 1).
    func place(toward direction: SIMD2<Float>) -> Float {
        let met = direction * box.exit(from: -middle, toward: direction) - middle, point = simd_abs(met)
        let along: Float
        if point.y <= corner.y {
            along = point.y
        } else if point.x <= corner.x {
            along = quarter - point.x
        } else {
            along = corner.y + box.radius * atan2(point.y - corner.y, point.x - corner.x)
        }
        switch (met.x >= 0, met.y >= 0) {
        case (true, true): return along
        case (false, true): return 2 * quarter - along
        case (false, false): return 2 * quarter + along
        case (true, false): return length - along
        }
    }

    func angles(at place: Float) -> SIMD2<Float> {
        let round = place - length * (place / length).rounded(.down)
        let index = min(Int(round / quarter), 3), past = round - Float(index) * quarter
        let along = index.isMultiple(of: 2) ? past : quarter - past
        let point: SIMD2<Float>
        if along <= corner.y {
            point = SIMD2(box.half.x, along)
        } else if along >= quarter - corner.x {
            point = SIMD2(quarter - along, box.half.y)
        } else {
            let turn = (along - corner.y) / box.radius
            point = corner + box.radius * SIMD2(cos(turn), sin(turn))
        }
        return middle + point * SIMD2(index == 1 || index == 2 ? -1 : 1, index < 2 ? 1 : -1)
    }

    /// Which edge of the safe area a place is on. A place on a rounded corner belongs to the nearer
    /// edge: the side for the half of the corner next to the side, the top or bottom for the other half.
    func edge(at place: Float) -> ViewSafeArea.Edge {
        let round = place - length * (place / length).rounded(.down)
        let index = min(Int(round / quarter), 3), past = round - Float(index) * quarter
        let along = index.isMultiple(of: 2) ? past : quarter - past
        let isOnSide = along <= corner.y + box.radius * .pi / 4
        switch index {
        case 0: return isOnSide ? .right : .top
        case 1: return isOnSide ? .left : .top
        case 2: return isOnSide ? .left : .bottom
        default: return isOnSide ? .right : .bottom
        }
    }

    /// The shorter way round from `start` to `end`, positive counterclockwise.
    func way(from start: Float, to end: Float) -> Float {
        remainder(end - start, length)
    }
}

/// Places an indicator just inside the edge of view for each open window outside it, in the
/// direction of the window: up, down, to the sides or between. Indicators stand clear of each other
/// and of the agent bar, moving along the edge. They draw over windows behind them and move aside
/// only for a window in front of them, nearer the user than they are.
enum PeripheralIndicatorLayout {
    /// Half of the headset's field of view.
    static let viewHalfAngles = IndicatorAppearanceAxis.standardHalfAngles
    /// How far from the head indicators are drawn, in meters.
    static let distance: Float = 1.0
    /// How round the corners are of the line they stand on, the edge of the `ViewSafeArea`: at most
    /// half the height of the smallest.
    static let cornerRadius: Float = 8 * .pi / 180
    /// With no room left on that line, indicators go on lines round it, up to this many in all.
    private static let mostLines = 12
    /// A spot other than where an indicator already is must have this much more room all round than it
    /// needs, so one between two spots that barely fit does not go back and forth.
    private static let spareRoom: Float = 1 * .pi / 180
    /// Half the angular size of an indicator with a long name, including its flame.
    static let indicatorHalfAngles = SIMD2<Float>(6, 2) * (.pi / 180)
    /// How far past straight behind, or straight ahead above or below the view, a window must swing
    /// before its indicator changes sides.
    static let sideSwitchMargin: Float = 8 * .pi / 180
    /// How far along the edge a window's direction must move to change when its indicator is placed, so
    /// two side by side do not swap places with every small movement of the head.
    static let turnMargin: Float = 2 * .pi / 180

    /// The edge of `safeArea` an indicator placed at `target` stands on, whichever line round it the
    /// indicator is on.
    static func edge(of target: PeripheralIndicatorTarget, safeArea: ViewSafeArea) -> ViewSafeArea.Edge {
        let line = PeripheralEdgeLine(safeArea, out: Float(target.line) * 2 * indicatorHalfAngles.y)
        let direction = simd_length(target.angles) > 1e-6 ? simd_normalize(target.angles) : SIMD2<Float>(1, 0)
        return line.edge(at: line.place(toward: direction))
    }

    /// `isGathered` is whether they are round a fist, where they come in front of every window. None moves
    /// aside for one then, so the ring, which has them in the order of these places, keeps that order as
    /// a window is dragged by.
    static func layout(
        windows: [PeripheralWindowInput],
        agentList: SpatialPanel?,
        headTransform: simd_float4x4,
        safeArea: ViewSafeArea = .standard,
        appearanceHalfAngles: SIMD2<Float> = viewHalfAngles,
        appearanceHead: simd_float4x4? = nil,
        previous: [String: PeripheralIndicatorTarget] = [:],
        isGathered: Bool = false
    ) -> [PeripheralIndicatorTarget] {
        // Windows behind the indicators are drawn over; only what is in front hides them, worked
        // out in true 3D from the eye: each panel's shadow on the indicator (see `WindowOcclusion`).
        // A panel no nearer than the indicators anywhere can hide none of them.
        let panels = (isGathered ? [] : windows).flatMap { window in
            let body = window.coveringPanel ?? window.panel
            return window.tabStrip.map { [body, $0] } ?? [body]
        }
            .filter { $0.nearestDistance(from: headTransform) < distance }
            .map { WindowQuad($0, inHead: headTransform) }
        // The agent list is kept clear of whichever is in front.
        let list = agentList.map { WindowQuad($0, inHead: headTransform) }
        let edge = PeripheralEdgeLine(safeArea)
        let fromAppearanceHead = appearanceHead?.inverse
        let middles = [SIMD2<Float>(1, 0), SIMD2(0, 1), SIMD2(-1, 0), SIMD2(0, -1)].map(edge.place)

        struct Wish {
            let agentID: String, side: PeripheralEdgeSide, heading: SIMD3<Float>, opacity: Float
            /// Which way from straight ahead it would like to be, and where it is.
            let way: SIMD2<Float>, last: PeripheralIndicatorTarget?
            /// Indicators are placed in this order (see `PeripheralIndicatorTarget.turn`).
            let turn: Float
        }
        var wishes: [Wish] = []
        for window in windows {
            let local = headTransform.inverse * SIMD4(window.panel.center, 1)
            let center = SIMD3(local.x, local.y, local.z)
            let angles = HeadSpace.angles(of: center)
            let extent = window.panel.upper - window.panel.lower
            let appearanceCenter = fromAppearanceHead.map { frame in
                let point = frame * SIMD4(window.panel.center, 1)
                return SIMD3(point.x, point.y, point.z)
            } ?? center
            let windowDistance = max(simd_length(appearanceCenter), 0.01)
            let halfSize = SIMD2(atan(extent.x / 2 / windowDistance), atan(extent.y / 2 / windowDistance))
            // 0 when the window's center crosses the appearance boundary, 1 when its near side crosses it.
            let outside = (simd_abs(HeadSpace.angles(of: appearanceCenter)) - appearanceHalfAngles) / halfSize
            let opacity = smoothstep(max(outside.x, outside.y))
            guard opacity > 0 else { continue }

            let last = previous[window.agentID]
            let side = side(azimuth: angles.x, previous: last?.side)
            let heading = heading(to: center, side: side)
            let way = simd_normalize(SIMD2(heading.x, heading.y)), place = edge.place(toward: way)
            // The middle ones first, so the others part to both sides of them.
            let ahead = middles.map { abs(edge.way(from: $0, to: place)) }.min()!
            let turn = last.flatMap { abs($0.turn - ahead) < turnMargin ? $0.turn : nil } ?? ahead
            wishes.append(Wish(
                agentID: window.agentID, side: side, heading: heading, opacity: opacity, way: way, last: last, turn: turn
            ))
        }
        wishes.sort { ($0.turn, $0.agentID) < ($1.turn, $1.agentID) }

        var indicators: [AngularRect] = []
        return wishes.map { wish in
            let spot = freeSpot(
                toward: wish.way, last: wish.last, safeArea: safeArea, panels: panels, agentList: list, indicators: indicators
            )
            indicators.append(AngularRect(center: spot.angles, halfSize: indicatorHalfAngles))
            return PeripheralIndicatorTarget(
                agentID: wish.agentID, side: wish.side, angles: spot.angles, opacity: wish.opacity, heading: wish.heading, turn: wish.turn,
                line: spot.line
            )
        }
    }

    /// The way to turn to a window centered on `center`, of length 1. One ahead is simply where it is.
    /// One behind is reached by turning round to its `side`, so it counts as straight out to that side,
    /// as high or low as it really is: an indicator's point then goes sideways, tilted up or down by the
    /// window's height, and holds still while the window goes by behind.
    static func heading(to center: SIMD3<Float>, side: PeripheralEdgeSide) -> SIMD3<Float> {
        guard center.z > 0 else { return simd_normalize(center) }
        return simd_normalize(SIMD3(hypot(center.x, center.z) * (side == .right ? 1 : -1), center.y, 0))
    }

    /// An indicator's panel, facing the head (the origin of head space).
    static func quad(at angles: SIMD2<Float>, distance: Float, half: SIMD2<Float> = indicatorHalfAngles) -> WindowQuad {
        let center = HeadSpace.point(at: angles, distance: distance)
        let toHead = -simd_normalize(center)
        let right = simd_normalize(simd_cross(SIMD3(0, 1, 0), toHead))
        return WindowQuad(
            center: center, right: right, up: simd_cross(toHead, right),
            halfWidth: distance * tan(half.x), halfHeight: distance * tan(half.y)
        )
    }

    static func smoothstep(_ value: Float) -> Float {
        let t = min(max(value, 0), 1)
        return t * t * (3 - 2 * t)
    }

    private static func side(azimuth: Float, previous: PeripheralEdgeSide?) -> PeripheralEdgeSide {
        // Straight behind, left and right are equally near, and straight ahead neither is: keep the side
        // until clearly past it.
        if let previous, abs(azimuth) > .pi - sideSwitchMargin || abs(azimuth) < sideSwitchMargin {
            return previous
        }
        return azimuth >= 0 ? .right : .left
    }

    /// The free spot nearest to where the indicator would like to be, along the edge of `safeArea` or,
    /// when the other indicators and the agent bar leave no room there, along the next line out that has
    /// some. Where a window in front covers everything, indicators still stay clear of each other.
    private static func freeSpot(
        toward way: SIMD2<Float>,
        last: PeripheralIndicatorTarget?,
        safeArea: ViewSafeArea,
        panels: [WindowQuad],
        agentList: WindowQuad?,
        indicators: [AngularRect]
    ) -> (angles: SIMD2<Float>, line: Int) {
        var best = (angles: SIMD2<Float>.zero, line: 0), leastTaken = Float.infinity
        for line in 0..<mostLines {
            let spot = freeSpot(
                toward: way, current: last?.angles, isOnLine: last?.line == line,
                along: PeripheralEdgeLine(safeArea, out: Float(line) * 2 * indicatorHalfAngles.y),
                panels: panels, agentList: agentList, indicators: indicators
            )
            if spot.taken < leastTaken { (best, leastTaken) = ((spot.angles, line), spot.taken) }
            if spot.taken < 1e-6 { break }
        }
        return best
    }

    /// `taken` is how much of the indicator there is on others or the agent bar, or hidden by it.
    private static func freeSpot(
        toward way: SIMD2<Float>,
        current: SIMD2<Float>?,
        isOnLine: Bool,
        along edge: PeripheralEdgeLine,
        panels: [WindowQuad],
        agentList: WindowQuad?,
        indicators: [AngularRect]
    ) -> (angles: SIMD2<Float>, taken: Float) {
        let wanted = edge.place(toward: way), current = current.map { edge.place(toward: simd_normalize($0)) }
        let step: Float = 0.5 * .pi / 180
        var best = (angles: edge.angles(at: wanted), taken: Float.infinity), bestCost = Float.infinity
        func consider(_ place: Float) {
            // Overlap outweighs any distance, and overlapping another indicator outweighs any
            // other overlap. A slight pull toward the current spot stops an indicator from
            // hopping between two equally good gaps. The quickest to work out goes first.
            var cost = abs(edge.way(from: wanted, to: place))
            if let current { cost += abs(edge.way(from: current, to: place)) * 0.25 }
            guard cost < bestCost else { return }
            let position = edge.angles(at: place)
            let isHere = current == nil || isOnLine && abs(edge.way(from: current!, to: place)) < 2 * step
            let half = indicatorHalfAngles + (isHere ? 0 : spareRoom)
            let rect = AngularRect(center: position, halfSize: half)
            let crowding = indicators.reduce(Float(0)) { $0 + $1.overlapArea(with: rect) }
            cost += crowding * 1_000_000
            guard cost < bestCost else { return }
            let indicator = quad(at: position, distance: distance, half: half)
            let bar = agentList.map {
                WindowOcclusion.hiddenArea(of: indicator, by: $0, from: .zero) + WindowOcclusion.hiddenArea(of: $0, by: indicator, from: .zero)
            } ?? 0
            cost += panels.reduce(bar) { $0 + WindowOcclusion.hiddenArea(of: indicator, by: $1, from: .zero) } * 10_000
            if cost < bestCost { (best, bestCost) = ((position, crowding + bar), cost) }
        }
        consider(wanted)
        // Outward both ways, until whatever is farther costs more than the best so far.
        let nearest = (wanted / step).rounded()
        for count in 0...Int(edge.length / 2 / step) where (Float(count) - 0.5) * step < bestCost {
            consider((nearest + Float(count)) * step)
            consider((nearest - Float(count)) * step)
        }
        return best
    }
}

/// Moves and fades indicators toward their layout targets, each on its own damped spring
/// (`LayoutSpring`). One whose place jumps far along the edge, as when its window passes straight
/// behind or the agent bar is in between, fades out where it was and in where it belongs.
struct PeripheralIndicatorAnimator: Sendable {
    struct Item: Equatable, Sendable {
        var side: PeripheralEdgeSide
        var angles: SIMD2<Float>
        var opacity: Float
        var distance: Float = PeripheralIndicatorLayout.distance
        /// The way its point goes: toward the way to turn to its window, in head space.
        var heading = SIMD3<Float>(0, 0, -1)
        /// Where its spring is taking it.
        var goal: SIMD2<Float>
        /// Whether that is round a fist.
        var isGathered = false
        /// `1` at the edge of the view to `0` gathered round a fist.
        var sliding: Float = 1
        /// How fast angles, opacity and distance are changing.
        var velocity: SIMD4<Float> = .zero
        var headingVelocity: SIMD3<Float> = .zero
        var slidingVelocity: Float = 0

        /// The drawn position: a fading indicator slides out toward the edge of the view, or, gathered
        /// round a fist, stays on the ring.
        var drawnAngles: SIMD2<Float> {
            let slide = sliding * (1 - opacity) * 6 * .pi / 180, out = simd_length(angles)
            return out > 1e-4 ? angles * (1 + slide / out) : angles
        }

        init(_ target: PeripheralIndicatorTarget, isGathered: Bool) {
            (side, angles, opacity, distance) = (target.side, target.angles, 0, target.distance)
            (heading, goal, self.isGathered) = (target.heading, target.angles, isGathered)
            sliding = isGathered ? 0 : 1
        }

        /// Whether it goes to `target` in sight: to and from a fist, along the ring on its own side of
        /// it, and not far along the edge.
        fileprivate func follows(_ target: PeripheralIndicatorTarget, isGathered: Bool) -> Bool {
            if isGathered { return target.side == side }
            return self.isGathered || simd_distance(target.angles, goal) < PeripheralIndicatorAnimator.farthestSlide
        }
    }

    private(set) var items: [String: Item] = [:]
    /// The springs' natural frequency, in radians per second: Settings "Off-screen window indicators".
    var stiffness: Float = ImmersiveFollowSpring.indicators.defaultStiffness
    private static let hidden: Float = 0.01
    /// A place at the edge this far from the last, in radians, is reached by fading, not sliding.
    static let farthestSlide: Float = 15 * .pi / 180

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
            items[target.agentID] = Item(target, isGathered: isGathered)
        }
        for (agentID, current) in items {
            var item = current
            let followed = byID[agentID].flatMap { item.follows($0, isGathered: isGathered) ? $0 : nil }
            // Back in view, closed, or moving to another place: leave this one first, until a
            // frame has been drawn without it.
            if followed == nil, current.opacity < Self.hidden {
                items[agentID] = byID[agentID].map { Item($0, isGathered: isGathered) }
                continue
            }
            if let followed {
                (item.side, item.goal, item.isGathered) = (followed.side, followed.angles, isGathered)
                LayoutSpring.step(&item.heading, &item.headingVelocity, toward: followed.heading, omega: stiffness, deltaTime: deltaTime)
            }
            let goal = followed.map { SIMD4($0.angles.x, $0.angles.y, $0.opacity, $0.distance) }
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
/// belongs at the edge of the view (`PeripheralIndicatorLayout`), gathered into a ring around a
/// fist during a gather (`PeripheralIndicatorRing`), and drawn on its spring, in the space of the
/// head it follows on its own spring.
struct ImmersiveIndicatorModel: Sendable {
    /// The head the indicators ride on, following the user's head on a spring.
    private(set) var follower = SpringPoseFollower(stiffness: ImmersiveFollowSpring.indicators.defaultStiffness)
    /// Last frame's places along the edge, so an indicator keeps its side and its gap.
    private(set) var targets: [String: PeripheralIndicatorTarget] = [:]
    private(set) var animator = PeripheralIndicatorAnimator()
    private(set) var isGathering = false
    /// From when they set off to a fist until they are back at the edge of view.
    var areGathered: Bool { isGathering || animator.isAwayFromSides }
    /// The circle round the fist that gathered indicators stand on, as drawn, in the space of the
    /// head they ride on. It springs with them, so they move together. Kept after the fist opens,
    /// so it can fade out where it was.
    private(set) var ring: GatherRing?
    private var ringVelocity: SIMD4<Float> = .zero

    var items: [String: PeripheralIndicatorAnimator.Item] { animator.items }

    /// `head` is the level head; `windows` are in world space. `safeArea` is what they stand round. `flags` is half
    /// the angular size of each flag as drawn, so the gathered flags have room side by side and the
    /// circle runs beneath them, never in front. `fist` is where a fist gathering the indicators is, in
    /// world space, if any, and `panels` everything that could cover them, where it is drawn.
    mutating func step(
        deltaTime: Float,
        head: simd_float4x4,
        stiffness: Float,
        safeArea: ViewSafeArea = .standard,
        appearanceHalfAngles: SIMD2<Float> = PeripheralIndicatorLayout.viewHalfAngles,
        appearanceHead: simd_float4x4? = nil,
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
            safeArea: safeArea,
            appearanceHalfAngles: appearanceHalfAngles,
            appearanceHead: appearanceHead,
            previous: targets,
            isGathered: fist != nil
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

    /// The way an indicator's point goes on the indicator as it faces the user, +X right and +Y up: to
    /// where its window really is from where it stands itself, at the edge of view or round a fist.
    func pointDirection(of agentID: String) -> SIMD2<Float>? {
        guard let item = items[agentID], let head = follower.transform else { return nil }
        let place = HeadSpace.point(at: item.angles, distance: 1)
        let seen = HeadSpace.levelOrientationFacingHead(from: place, in: head).inverse.act(item.heading)
        let direction = SIMD2(seen.x, seen.y)
        return simd_length(direction) > 1e-4 ? simd_normalize(direction) : nil
    }

    mutating func reset() {
        self = ImmersiveIndicatorModel()
    }
}
