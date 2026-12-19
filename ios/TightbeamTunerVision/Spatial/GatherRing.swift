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

    /// Turns the way a plane at `fist` faces the least it takes for the eye, at the origin, to see
    /// it at least as far open as `openness`, the sine of the angle between it and the line of sight.
    static func opened(_ normal: SIMD3<Float>, at fist: SIMD3<Float>, openness: Float) -> SIMD3<Float> {
        let toEye = -simd_normalize(fist)
        let seen = simd_dot(normal, toEye)
        guard abs(seen) < openness else { return normal }
        let edge = simd_normalize(normal - seen * toEye)
        return edge * (1 - openness * openness).squareRoot() + toEye * (seen < 0 ? -openness : openness)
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
/// The ring lies flat on top of the arm and runs through the indicators: each one's center is on
/// the circle, and so moves and tilts with the arm, while the indicator itself faces the eye, level
/// with the floor. Each side's indicators go round their own side of the circle, in the order of
/// their usual places, at different heights as the eye sees them, so none covers another. The
/// circle is as large as that takes. Seen edge-on it would have no room for them, so near there its
/// plane leans just far enough to stay a little open.
///
/// Each indicator is raised off the circle, straight toward the head, until all of the line that
/// passes it is behind it for the left and the right eye. The line then runs beneath every
/// indicator, from any side, in real 3D. So is each whole piece the line is drawn in, where any of
/// it passes the indicator, which is what has it drawn first.
extension PeripheralIndicatorRing {
    /// The least the ring is seen open by: the sine of the angle between its plane and the line of sight.
    private static let leastOpenness = sin(18 * Float.pi / 180)
    /// The largest the ring is made, as an angle from the fist: past this its near side would reach the eye.
    private static let widestRing = 40 * Float.pi / 180
    /// Left free at the top and bottom of the ring. An indicator right at either end would slide
    /// along it with the least movement of the hand.
    private static let endAngle = 0.5 * Float.pi / 180
    /// Points round the ring its line is followed by, where the indicators go and where they are raised.
    private static let linePoints = 96, finePoints = 2 * GatherRingEntity.pieceCount
    /// Half the space between the eyes, in meters.
    static let eyeOffset: Float = 0.032
    /// Each eye, in the head's space.
    static let eyes = [SIMD3(-eyeOffset, 0, 0), SIMD3(eyeOffset, 0, 0)]

    /// `hand` is the fist's, `up` the way up from the floor and `natural` the indicators' usual
    /// places, all in the head space the indicators ride in.
    ///
    /// The ring and indicators are moved toward the head, and made smaller in proportion, only as
    /// far as it takes for the hand and forearm not to cover any of them from either eye. They look
    /// the same either way, with the same tilt.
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

        func room(_ target: PeripheralIndicatorTarget) -> SIMD2<Float> {
            (flags[target.agentID] ?? PeripheralIndicatorLayout.indicatorHalfAngles - flameAngle) + flameAngle
        }
        let pitch = 2 * (natural.map { room($0).y }.max() ?? 0)
        let sides = [PeripheralEdgeSide.left, .right].map { side -> (sign: Float, items: [PeripheralIndicatorTarget], halfWidth: Float) in
            let items = natural.filter { $0.side == side }.sorted { ($0.angles.y, $0.agentID) < ($1.angles.y, $1.agentID) }
            return (side == .right ? 1 : -1, items, items.map { room($0).x }.max() ?? 0)
        }.filter { !$0.items.isEmpty }

        var ring = GatherRing(
            center: fist,
            normal: GatherRing.opened(
                GatherRing.normal(forearm: hand.forearmDirection, fist: fist, up: up), at: fist, openness: leastOpenness
            ),
            radius: 0
        )
        func seen(_ angularRadius: Float) -> SeenRing {
            ring.radius = distance * tan(angularRadius)
            return SeenRing(ring.points(linePoints).map { (view.angles(of: $0) - SIMD2(0, fistAngles.y), $0) }, level: fistAngles.y)
        }
        /// Whether every side's indicators go round it one above the other.
        func holdsAll(_ ring: SeenRing) -> Bool {
            sides.allSatisfy { side in
                guard let heights = ring.heights(reaching: side.halfWidth, sign: side.sign) else { return false }
                return heights.upperBound - heights.lowerBound >= 2 * endAngle + Float(side.items.count - 1) * pitch
            }
        }
        // Wide enough for the indicators on it to stand clear of the fist, or wider for all to fit.
        var radius = atan(fistRadius / distance) + gap + (sides.map(\.halfWidth).max() ?? 0)
        var line = seen(radius)
        if !holdsAll(line) {
            var (low, high) = (radius, max(radius, widestRing))
            for _ in 0..<14 {
                let middle = (low + high) / 2
                if holdsAll(seen(middle)) { high = middle } else { low = middle }
            }
            radius = high
            line = seen(radius)
        }

        // Where each indicator is as the eye sees it, and how far away the ring is there.
        var places: [String: (angles: SIMD2<Float>, distance: Float)] = [:]
        for side in sides {
            let all = line.heights(reaching: side.halfWidth, sign: side.sign) ?? 0...0
            let middle = (all.lowerBound + all.upperBound) / 2
            let reach = max((all.upperBound - all.lowerBound) / 2 - endAngle, 0)
            let count = Float(side.items.count)
            // Evenly round the side, with the least moves that part them.
            let spaced = spread(
                side.items.indices.map { middle + reach * sin(((Float($0) + 0.5) / count - 0.5) * .pi) },
                spacing: min(pitch, 2 * reach / max(count - 1, 1)), within: (middle - reach)...(middle + reach)
            )
            for (item, height) in zip(side.items, spaced) {
                guard let place = line.place(at: height, sign: side.sign) else { continue }
                places[item.agentID] = (SIMD2(place.across, height + fistAngles.y), simd_length(place.point))
            }
        }

        // In front of the line and the arm. The nearer the head, the further apart the eyes look
        // from, so once the first pass has found how near all this goes, the second allows for it.
        let arm = armBalls(hand), finer = ring.points(finePoints)
        var scale: Float = 1
        var distances: [String: Float] = [:]
        for _ in 0..<2 {
            let apart = Self.eyes.map { $0 / scale }
            distances = [:]
            var points = line.points
            for item in natural {
                guard let place = places[item.agentID] else { continue }
                let panel = SeenPanel(view.direction(of: place.angles), up: up, half: room(item))
                let nearer = panel.distance(inFrontOf: finer, stroke: distance * GatherRingEntity.strokeAngle, from: apart, atMost: place.distance)
                distances[item.agentID] = nearer
                points += panel.outline(at: nearer)
            }
            scale *= nearness(of: points.map { $0 * scale }, inFrontOf: arm)
        }
        scale = max(scale, 0.1 / distance)
        ring.center *= scale
        ring.radius *= scale
        let targets = natural.map { item -> PeripheralIndicatorTarget in
            let angles = places[item.agentID]?.angles ?? fistAngles
            return PeripheralIndicatorTarget(
                agentID: item.agentID, side: item.side,
                angles: HeadSpace.angles(of: view.direction(of: angles)),
                opacity: item.opacity, distance: (distances[item.agentID] ?? distance) * scale
            )
        }
        return (targets, ring)
    }

    /// Keeps what is drawn in front while it eases after the hand: moves `ring` toward the head as
    /// far as it takes for the arm not to cover it, and returns how far away each of `indicators`
    /// may then be for neither the line nor the arm to be in front of it. From the head, none of it
    /// looks any different.
    static func bringForward(
        ring: inout GatherRing,
        indicators: [String: PeripheralIndicatorAnimator.Item],
        hand: HandJointSample,
        up: SIMD3<Float>,
        flags: [String: SIMD2<Float>]
    ) -> [String: Float] {
        let arm = armBalls(hand)
        let nearer = nearness(of: ring.points(linePoints), inFrontOf: arm)
        ring.center *= nearer
        ring.radius *= nearer
        let line = ring.points(finePoints), stroke = simd_length(ring.center) * GatherRingEntity.strokeAngle
        return indicators.reduce(into: [:]) { result, indicator in
            let item = indicator.value
            let half = (flags[indicator.key] ?? PeripheralIndicatorLayout.indicatorHalfAngles - flameAngle) + flameAngle
            let panel = SeenPanel(HeadSpace.point(at: item.drawnAngles, distance: 1), up: up, half: half)
            let distance = panel.distance(inFrontOf: line, stroke: stroke, from: eyes, atMost: item.distance)
            result[indicator.key] = distance * nearness(of: panel.outline(at: distance), inFrontOf: arm)
        }
    }

    /// How much nearer the head `points` go, in proportion, for `arm` to cover none of them from
    /// either eye.
    private static func nearness(of points: [SIMD3<Float>], inFrontOf arm: [ArmBall]) -> Float {
        var scale: Float = 1
        // Moved nearer, a point is somewhere else as an eye to the side sees it, so look again.
        for _ in 0..<8 {
            var next = scale
            for eye in eyes {
                let balls = arm.map { ArmBall(center: $0.center - eye, radius: $0.radius) }
                for point in points {
                    let seen = point * scale - eye, distance = simd_length(seen)
                    guard distance > 1e-4, let hit = nearestHit(along: seen / distance, arm: balls) else { continue }
                    if hit - armClearance < distance - 1e-5 { next = min(next, scale * max(hit - armClearance, 0.01) / distance) }
                }
            }
            if next == scale { break }
            scale = next
        }
        return scale
    }
}

/// An indicator as it stands in front of the head, facing it and level with the floor, `half` its
/// angular size to each side.
private struct SeenPanel {
    private let direction: SIMD3<Float>
    private let right: SIMD3<Float>
    private let above: SIMD3<Float>
    /// Half its size at a distance of one.
    private let half: SIMD2<Float>

    init(_ direction: SIMD3<Float>, up: SIMD3<Float>, half: SIMD2<Float>) {
        self.direction = direction
        let across = simd_cross(direction, up)
        right = simd_normalize(simd_length(across) > 1e-4 ? across : SIMD3(1, 0, 0))
        above = simd_cross(right, direction)
        self.half = SIMD2(tan(half.x), tan(half.y))
    }

    /// Points round and across it, `distance` away.
    func outline(at distance: Float) -> [SIMD3<Float>] {
        [-1, 0, 1].flatMap { (x: Float) in
            [-1, 0, 1].map { (y: Float) in (direction + right * (x * half.x) + above * (y * half.y)) * distance }
        }
    }

    /// The furthest away it can be, up to `furthest`, for no point of `line`, `stroke` thick, to be
    /// in front of it from any of `eyes`, nor the points beside one that it covers. `line` is closed.
    func distance(inFrontOf line: [SIMD3<Float>], stroke: Float, from eyes: [SIMD3<Float>], atMost furthest: Float) -> Float {
        // One over the distance: where an eye sees a point on the panel is in proportion to it.
        var closeness = 1 / furthest
        let depths = line.map { simd_dot($0, direction) }
        for eye in eyes {
            let eyeAhead = simd_dot(eye, direction)
            let eyeAside = SIMD2(simd_dot(eye, right), simd_dot(eye, above))
            for (index, point) in line.enumerated() {
                let ahead = depths[index]
                let least = min(ahead, depths[(index + 1) % line.count], depths[(index + line.count - 1) % line.count])
                // Nearer than this point, it is in front of it.
                let nearest = 1 / max(least - stroke, 0.01)
                guard ahead - eyeAhead > 0.01, nearest > closeness else { continue }
                let aside = (SIMD2(simd_dot(point, right), simd_dot(point, above)) - eyeAside) / (ahead - eyeAhead)
                let shift = eyeAside - aside * eyeAhead
                // Between these the point is over the panel, at `aside + shift * closeness` half sizes.
                var (from, to) = (0 as Float, nearest)
                for axis in 0..<2 {
                    if abs(shift[axis]) < 1e-7 {
                        if abs(aside[axis]) >= half[axis] { to = -1 }
                    } else {
                        let ends = ((-half[axis] - aside[axis]) / shift[axis], (half[axis] - aside[axis]) / shift[axis])
                        from = max(from, min(ends.0, ends.1))
                        to = min(to, max(ends.0, ends.1))
                    }
                }
                if from < to { closeness = max(closeness, to) }
            }
        }
        return 1 / closeness
    }
}

/// The ring's line as the eye sees it, as angles from the fist, and where each bit of it is.
private struct SeenRing {
    private struct End {
        /// Across and up from the fist.
        var angles: SIMD2<Float>
        var point: SIMD3<Float>

        func toward(_ other: End, _ part: Float) -> End {
            End(angles: angles + (other.angles - angles) * part, point: point + (other.point - point) * part)
        }
    }

    private let ends: [End]
    /// The fist's elevation.
    private let level: Float

    var points: [SIMD3<Float>] { ends.map(\.point) }

    init(_ line: [(angles: SIMD2<Float>, point: SIMD3<Float>)], level: Float) {
        ends = line.map { End(angles: $0.angles, point: $0.point) }
        self.level = level
    }

    private var segments: [(End, End)] { ends.indices.map { (ends[$0], ends[($0 + 1) % ends.count]) } }

    /// The heights at which the line is far enough out to the side of `sign` for an indicator
    /// centered on it, `halfWidth` wide to each side, not to reach past the fist to the other side.
    func heights(reaching halfWidth: Float, sign: Float) -> ClosedRange<Float>? {
        // The nearer straight up or down, the more azimuth a width takes.
        func beyond(_ end: End) -> Float { end.angles.x * sign - halfWidth / max(cos(end.angles.y + level), 0.2) }
        var low = Float.infinity, high = -Float.infinity
        for (from, to) in segments {
            let (start, stop) = (beyond(from), beyond(to))
            if start >= 0 { (low, high) = (min(low, from.angles.y), max(high, from.angles.y)) }
            if start * stop < 0 {
                let height = from.toward(to, start / (start - stop)).angles.y
                (low, high) = (min(low, height), max(high, height))
            }
        }
        return low <= high ? low...high : nil
    }

    /// Where the line is at `height`, at its furthest out to the side of `sign`.
    func place(at height: Float, sign: Float) -> (across: Float, point: SIMD3<Float>)? {
        var best: End?
        for (from, to) in segments where min(from.angles.y, to.angles.y) <= height && height <= max(from.angles.y, to.angles.y) {
            let rise = to.angles.y - from.angles.y
            let end = from.toward(to, rise == 0 ? 0 : (height - from.angles.y) / rise)
            if end.angles.x * sign > best.map({ $0.angles.x * sign }) ?? -.infinity { best = end }
        }
        return best.map { ($0.angles.x, $0.point) }
    }
}

/// What the eye sees, as azimuth and elevation from level with the floor, the azimuth from the way
/// to the fist. An indicator, which is level and faces the eye, has its sides straight up and down
/// and its top and bottom level here, whichever way the head is tilted.
private struct LevelView {
    private let right: SIMD3<Float>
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
}
