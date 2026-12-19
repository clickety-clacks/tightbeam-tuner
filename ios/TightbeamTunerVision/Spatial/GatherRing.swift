import Foundation
import simd

/// The circle round the fist during a gather: a real circle in 3D, lying flat on top of the arm.
/// In the space of the head the indicators ride on.
struct GatherRing: Equatable, Sendable {
    var center: SIMD3<Float>
    /// The way the circle's plane faces. Its sign means nothing.
    var normal: SIMD3<Float>
    /// In meters.
    var radius: Float

    /// `count` points round the circle, `margin` meters outside it.
    func points(_ count: Int, margin: Float = 0) -> [SIMD3<Float>] {
        let across = simd_normalize(simd_cross(normal, abs(normal.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)))
        let along = simd_cross(normal, across)
        return (0..<count).map { step in
            let angle = 2 * Float.pi * Float(step) / Float(count)
            return center + (across * cos(angle) + along * sin(angle)) * (radius + margin)
        }
    }

    /// How fast the circle is changing: its center and radius, and its normal.
    struct Motion: Equatable, Sendable {
        var place: SIMD4<Float> = .zero
        var normal: SIMD3<Float> = .zero
    }

    /// Moves toward `target` on the spring the indicators move on (`LayoutSpring`), so they stay
    /// together.
    mutating func step(toward target: GatherRing, motion: inout Motion, stiffness: Float, deltaTime: Float) {
        var place = SIMD4(center, radius)
        LayoutSpring.step(&place, &motion.place, toward: SIMD4(target.center, target.radius), omega: stiffness, deltaTime: deltaTime)
        center = SIMD3(place.x, place.y, place.z)
        radius = place.w
        let facing = simd_dot(target.normal, normal) < 0 ? -target.normal : target.normal
        var turned = normal
        LayoutSpring.step(&turned, &motion.normal, toward: facing, omega: stiffness, deltaTime: deltaTime)
        normal = simd_length(turned) > 1e-4 ? simd_normalize(turned) : facing
    }

    /// The plane on top of the arm: it holds the direction of the forearm and the level direction
    /// across it, so twisting the wrist does not turn it. A forearm near upright or hanging has no
    /// top; there the plane turns smoothly to the side facing the eye, at the origin.
    ///
    /// Somewhere between, an arm leaning toward the eye has its top on the side away from it, and
    /// the two pull opposite ways. That is kept to arms leaning well back toward the face, or
    /// hanging almost straight down.
    static func normal(forearm: SIMD3<Float>, fist: SIMD3<Float>, up: SIMD3<Float>) -> SIMD3<Float> {
        func acrossForearm(_ direction: SIMD3<Float>) -> SIMD3<Float> {
            direction - simd_dot(direction, forearm) * forearm
        }
        // As long as the sine of the forearm's angle from the vertical.
        let top = acrossForearm(up)
        var eye = acrossForearm(-simd_normalize(fist))
        eye = simd_length(eye) > 1e-4 ? simd_normalize(eye) : .zero
        let degree = Float.pi / 180
        let (upright, tilted) = simd_dot(forearm, up) > 0 ? (20 * degree, 50 * degree) : (5 * degree, 20 * degree)
        let normal = top + eye * (1 - smooth(simd_length(top), from: sin(upright), to: sin(tilted)))
        guard simd_length(normal) > 1e-4 else {
            return simd_normalize(simd_cross(forearm, abs(forearm.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0)))
        }
        return simd_normalize(normal)
    }

    static func smooth(_ value: Float, from low: Float, to high: Float) -> Float {
        let t = min(max((value - low) / (high - low), 0), 1)
        return t * t * (3 - 2 * t)
    }
}

extension HandJointSample {
    /// The hand with each joint moved by `transform`.
    func mapped(_ transform: (SIMD3<Float>) -> SIMD3<Float>) -> HandJointSample {
        HandJointSample(
            wrist: transform(wrist), palmCenter: transform(palmCenter),
            indexKnuckle: transform(indexKnuckle), indexTip: transform(indexTip),
            middleKnuckle: transform(middleKnuckle), middleTip: transform(middleTip),
            ringKnuckle: transform(ringKnuckle), ringTip: transform(ringTip),
            littleKnuckle: transform(littleKnuckle), littleTip: transform(littleTip),
            forearm: forearm.map(transform)
        )
    }

    /// Along the forearm toward the hand, or along the hand when the forearm is not tracked.
    var forearmDirection: SIMD3<Float> {
        for along in [forearm.map { wrist - $0 }, middleKnuckle - wrist].compactMap({ $0 }) where simd_length(along) > 1e-4 {
            return simd_normalize(along)
        }
        return SIMD3(0, 0, -1)
    }
}

/// Where the ring and each indicator go.
///
/// The ring lies flat on top of the arm. The indicators do not tilt with it: they face the eye,
/// level with the floor, and stand round it on their own sides, the lowest just above the line and
/// each of the others on the one before it, all as close in round the fist as they fit. What the eye sees of the
/// line and of each indicator is worked out in 3D, so the line never crosses one, however the arm
/// points: seen edge-on, the ring is a line with the indicators standing on it.
extension PeripheralIndicatorRing {
    /// How far up the ring, seen flat, each side's indicators may start.
    private static let heights: ClosedRange<Float> = 0...1
    /// Points round the ring its line is followed by.
    private static let linePoints = 96

    /// `hand` is the fist's, `up` the way up from the floor and `natural` the indicators' usual
    /// places, all in the head space the indicators ride in.
    ///
    /// The ring and indicators are moved toward the eye, and made smaller in proportion, only as
    /// far as it takes for the hand and forearm not to cover any of them. Seen from the eye they
    /// look the same either way, with the same tilt.
    ///
    /// `flags` has half the angular size of each drawn flag, by agent ID. One not in it is given
    /// the room of a long name.
    static func arrange(
        natural: [PeripheralIndicatorTarget],
        hand: HandJointSample,
        up: SIMD3<Float>,
        flags: [String: SIMD2<Float>] = [:]
    ) -> (targets: [PeripheralIndicatorTarget], ring: GatherRing) {
        let fist = hand.palmCenter
        let distance = max(simd_length(fist), 0.1)
        let view = LevelView(toward: fist, up: up)
        let fistAngles = view.angles(of: fist)
        let fistRadius = atan(Self.fistRadius / distance) + gap

        func halfSize(_ target: PeripheralIndicatorTarget) -> SIMD2<Float> {
            flags[target.agentID] ?? PeripheralIndicatorLayout.indicatorHalfAngles - flameAngle
        }
        // Big enough for the fuller side's indicators, with their flames, to go round half of it.
        let pitch = 2 * (natural.map { halfSize($0).y }.max() ?? 0) + 2 * flameAngle
        let fullerSide = max(natural.filter { $0.side == .left }.count, natural.filter { $0.side == .right }.count)
        let angularRadius = max(fistRadius, Float(fullerSide - 1) * pitch / 2)
        var ring = GatherRing(
            center: fist,
            normal: GatherRing.normal(forearm: hand.forearmDirection, fist: fist, up: up),
            radius: distance * tan(angularRadius)
        )
        let line = ring.points(linePoints)
        let seenLine = line.map { view.angles(of: $0) - fistAngles }

        // The ring's own directions toward the right and the top of the view, as the eye sees it.
        let sight = simd_normalize(fist)
        var across = view.right - simd_dot(view.right, ring.normal) * ring.normal
        across = simd_length(across) > 1e-3 ? simd_normalize(across) : simd_normalize(simd_cross(ring.normal, sight))
        var upward = simd_cross(ring.normal, across)
        var openness = simd_dot(upward, simd_cross(view.right, sight))
        if openness < 0 { (upward, openness) = (-upward, -openness) }

        var places: [String: (angles: SIMD2<Float>, distance: Float)] = [:]
        for side in [PeripheralEdgeSide.left, .right] {
            let sign: Float = side == .right ? 1 : -1
            let usual = HeadSpace.angles(of: fist)
            // By height round the side, from level with the fist to the top: where each one's usual
            // place is from there, with the least moves that part them.
            let items = natural.filter { $0.side == side }.map { item -> (item: PeripheralIndicatorTarget, angle: Float) in
                let offset = item.angles - usual
                return (item, atan2(offset.y, max(abs(offset.x), minimumSideward)))
            }.sorted { ($0.angle, $0.item.agentID) < ($1.angle, $1.item.agentID) }
            let heights = spread(
                items.map { min(max(sin($0.angle), Self.heights.lowerBound), Self.heights.upperBound) },
                spacing: pitch / angularRadius, within: Self.heights
            )
            // Everything from here on is measured outward from the fist to this side, and up.
            let outline = SeenLine(seenLine.map { SIMD2($0.x * sign, $0.y) })
            // The lowest stands on the line, and each of the others on the one before it.
            let lowest = min(heights.first ?? 0, Self.heights.upperBound)
            var floor = outline.top(outward: outline.end.x * (1 - lowest * lowest).squareRoot()) + GatherRingEntity.strokeAngle / 2
            for (item, _) in items {
                let room = halfSize(item) + flameAngle
                var place = SIMD2(fistRadius + room.x, floor + room.y)
                var inner: Float = 0
                // An indicator's outline depends a little on where it is, so settle on its place.
                for _ in 0..<8 {
                    let bounds = view.bounds(of: SIMD2(place.x * sign, place.y) + fistAngles, half: room)
                    // In toward the fist until it meets the line, the fist's own room or the other side.
                    let beside = max(floor, fistAngles.y - bounds.high.y, 0)
                    inner = max(
                        outline.reach(above: floor - GatherRingEntity.strokeAngle / 2),
                        max(fistRadius * fistRadius - beside * beside, 0).squareRoot()
                    )
                    let nearest = min((bounds.low.x - fistAngles.x) * sign, (bounds.high.x - fistAngles.x) * sign)
                    place += SIMD2(inner - nearest, floor - (bounds.low.y - fistAngles.y))
                }
                floor = view.bounds(of: SIMD2(place.x * sign, place.y) + fistAngles, half: room).high.y - fistAngles.y
                // As far away as the part of the ring it stands by. Edge-on, the near and far side
                // of the ring look alike, and it stands between them.
                let out = min(inner / max(outline.end.x, 1e-4), 1)
                let by = across * sign * out
                    + upward * (1 - out * out).squareRoot() * GatherRing.smooth(openness, from: 0, to: 0.25)
                places[item.agentID] = (SIMD2(place.x * sign, place.y) + fistAngles, simd_length(fist + by * ring.radius))
            }
        }

        // In front of the arm, along the line of sight.
        let arm = armBalls(hand)
        var scale: Float = 1
        func clear(_ point: SIMD3<Float>) {
            let distance = simd_length(point)
            guard distance > 1e-4, let hit = nearestHit(along: point / distance, arm: arm) else { return }
            scale = min(scale, (hit - armClearance) / distance)
        }
        for point in line { clear(point) }
        for item in natural {
            guard let place = places[item.agentID] else { continue }
            for direction in view.outline(of: place.angles, half: halfSize(item) + flameAngle) { clear(direction * place.distance) }
        }
        scale = max(scale, 0.1 / distance)
        ring.center *= scale
        ring.radius *= scale
        let targets = natural.map { item -> PeripheralIndicatorTarget in
            let place = places[item.agentID] ?? (fistAngles, distance)
            return PeripheralIndicatorTarget(
                agentID: item.agentID, side: item.side,
                angles: HeadSpace.angles(of: view.direction(of: place.angles)),
                opacity: item.opacity, distance: place.distance * scale
            )
        }
        return (targets, ring)
    }
}

/// The ring's line as the eye sees it from one side: how far outward from the fist, and how far up.
private struct SeenLine {
    /// The point furthest out.
    let end: SIMD2<Float>
    private let segments: [(SIMD2<Float>, SIMD2<Float>)]

    init(_ points: [SIMD2<Float>]) {
        end = points.max { $0.x < $1.x } ?? .zero
        segments = points.indices.map { (points[$0], points[($0 + 1) % points.count]) }
    }

    /// The highest the line gets from `x` outward.
    func top(outward x: Float) -> Float {
        segments.reduce(end.y) { top, segment in
            let (near, far) = segment.0.x < segment.1.x ? segment : (segment.1, segment.0)
            guard far.x >= x else { return top }
            let from = near.x >= x ? near.y : near.y + (far.y - near.y) * (x - near.x) / (far.x - near.x)
            return max(top, from, far.y)
        }
    }

    /// The furthest out the line gets above `y`, or zero.
    func reach(above y: Float) -> Float {
        segments.reduce(0) { reach, segment in
            let (low, high) = segment.0.y < segment.1.y ? segment : (segment.1, segment.0)
            guard high.y > y else { return reach }
            let from = low.y > y ? low.x : low.x + (high.x - low.x) * (y - low.y) / (high.y - low.y)
            return max(reach, from, high.x)
        }
    }
}

/// What the eye sees, as azimuth and elevation from level with the floor, the azimuth from the way
/// to the fist. An indicator, which is level and faces the eye, has its sides straight up and down
/// and its top and bottom level here, whichever way the head is tilted.
private struct LevelView {
    let right: SIMD3<Float>
    private let up: SIMD3<Float>
    private let ahead: SIMD3<Float>

    init(toward fist: SIMD3<Float>, up: SIMD3<Float>) {
        self.up = up
        func level(_ direction: SIMD3<Float>) -> SIMD3<Float> { direction - simd_dot(direction, up) * up }
        // Straight below or above the eye, the head shows which way is ahead.
        let ways = [level(fist), level(SIMD3(0, 0, -1)), level(SIMD3(0, up.z > 0 ? 1 : -1, 0))]
        ahead = simd_normalize(ways.first { simd_length($0) > 1e-3 } ?? SIMD3(0, 0, -1))
        right = simd_cross(ahead, up)
    }

    func angles(of point: SIMD3<Float>) -> SIMD2<Float> {
        HeadSpace.angles(of: SIMD3(simd_dot(point, right), simd_dot(point, up), -simd_dot(point, ahead)))
    }

    func direction(of angles: SIMD2<Float>) -> SIMD3<Float> {
        let point = HeadSpace.point(at: angles, distance: 1)
        return right * point.x + up * point.y - ahead * point.z
    }

    /// Points round and across an indicator `half` its angular size, as it stands at unit distance.
    func outline(of angles: SIMD2<Float>, half: SIMD2<Float>) -> [SIMD3<Float>] {
        let center = direction(of: angles)
        let across = right * cos(angles.x) + ahead * -sin(angles.x)
        let above = simd_cross(across, center)
        return [-1, 0, 1].flatMap { (x: Float) in
            [-1, 0, 1].map { (y: Float) in center + across * (x * tan(half.x)) + above * (y * tan(half.y)) }
        }
    }

    func bounds(of angles: SIMD2<Float>, half: SIMD2<Float>) -> (low: SIMD2<Float>, high: SIMD2<Float>) {
        let seen = outline(of: angles, half: half).map { self.angles(of: $0) }
        return (seen.reduce(seen[0], simd_min), seen.reduce(seen[0], simd_max))
    }
}
