import Foundation
import simd

/// The circle round the fist during a gather: a real circle in 3D, facing the head. In the space of
/// the head the indicators ride on, where the head is the origin.
struct GatherRing: Equatable, Sendable {
    var center: SIMD3<Float>
    /// In meters.
    var radius: Float

    /// The way the circle's plane faces: at the head.
    var normal: SIMD3<Float> { -simd_normalize(center) }

    /// `count` points round the circle.
    func points(_ count: Int) -> [SIMD3<Float>] {
        let across = simd_normalize(simd_cross(normal, abs(normal.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)))
        let along = simd_cross(normal, across)
        return (0..<count).map { step in
            let angle = 2 * Float.pi * Float(step) / Float(count)
            return center + (across * cos(angle) + along * sin(angle)) * radius
        }
    }

    /// Moves toward `target` on the spring the indicators move on (`LayoutSpring`), so they stay
    /// together. `velocity` is how fast the center and radius are changing.
    mutating func step(toward target: GatherRing, velocity: inout SIMD4<Float>, stiffness: Float, deltaTime: Float) {
        var place = SIMD4(center, radius)
        LayoutSpring.step(&place, &velocity, toward: SIMD4(target.center, target.radius), omega: stiffness, deltaTime: deltaTime)
        center = SIMD3(place.x, place.y, place.z)
        radius = place.w
    }

    /// How far away, up to `furthest`, an indicator seen along `direction` can be for all of the
    /// line that passes it to be beneath it from either eye: behind the plane it lies in. `half` is
    /// half its angular size, which also takes in the piece of line beside it.
    func distance(above direction: SIMD3<Float>, half: SIMD2<Float>, atMost furthest: Float) -> Float {
        let reach = cos(simd_length(half)), stroke = simd_length(center) * GatherRingEntity.strokeAngle
        return points(GatherRingEntity.pieceCount).reduce(furthest) { nearest, point in
            let ahead = simd_dot(point, direction)
            return ahead > reach * simd_length(point) ? min(nearest, ahead - stroke) : nearest
        }
    }
}

/// Where the ring and each indicator go.
///
/// The ring faces the head and runs through the indicators: each one's center is on the circle, and
/// the indicator itself faces the eye, level with the floor. Each side's indicators go round their
/// own side of the circle, in the order of their usual places, at different heights as the eye sees
/// them, so none covers another. The circle is as large as that takes. Each is raised off the circle
/// toward the head just far enough for the line to run beneath it, and in front of any window that
/// would cover it.
extension PeripheralIndicatorRing {
    /// The largest the ring is made, as an angle from the fist.
    private static let widestRing = 40 * Float.pi / 180
    /// How far in front of a window's face an indicator goes that the window would cover, in meters:
    /// past the window's title and its name badge too.
    static let windowClearance: Float = 0.05
    /// Left free at the top and bottom of the ring. An indicator right at either end would slide
    /// along it with the least movement of the hand.
    private static let endAngle = 0.5 * Float.pi / 180

    /// `fist` is where the fist is, `up` the way up from the floor and `natural` the indicators'
    /// usual places, all in the head space the indicators ride in.
    ///
    /// `flags` has half the angular size of each drawn flag, by agent ID. One not in it is given
    /// the room of a long name.
    static func arrange(
        natural: [PeripheralIndicatorTarget],
        fist: SIMD3<Float>,
        up: SIMD3<Float>,
        flags: [String: SIMD2<Float>] = [:]
    ) -> (targets: [PeripheralIndicatorTarget], ring: GatherRing) {
        let distance = max(simd_length(fist), 0.1)
        let view = LevelView(toward: fist, up: up)
        let level = view.angles(of: fist).y

        let rooms = Dictionary(uniqueKeysWithValues: natural.map { ($0.agentID, room(for: $0.agentID, flags: flags)) })
        let pitch = 2 * (rooms.values.map(\.y).max() ?? 0)
        let sides = [PeripheralEdgeSide.left, .right].map { side -> (sign: Float, items: [PeripheralIndicatorTarget], halfWidth: Float) in
            let items = natural.filter { $0.side == side }.sorted { ($0.angles.y, $0.agentID) < ($1.angles.y, $1.agentID) }
            return (side == .right ? 1 : -1, items, items.compactMap { rooms[$0.agentID]?.x }.max() ?? 0)
        }.filter { !$0.items.isEmpty }

        /// Whether every side's indicators go round the ring one above the other.
        func holdsAll(_ radius: Float) -> Bool {
            sides.allSatisfy { side in
                let heights = SeenRing(radius: radius, level: level).heights(reaching: side.halfWidth)
                return heights.upperBound - heights.lowerBound >= 2 * endAngle + Float(side.items.count - 1) * pitch
            }
        }
        // Wide enough for the indicators on it to stand clear of the fist, or wider for all to fit.
        var radius = atan(fistRadius / distance) + gap + (sides.map(\.halfWidth).max() ?? 0)
        if !holdsAll(radius) {
            radius = boundary(from: max(radius, widestRing), to: radius, where: holdsAll)
        }
        let seen = SeenRing(radius: radius, level: level)
        let ring = GatherRing(center: fist, radius: distance * tan(radius))

        var directions: [String: SIMD3<Float>] = [:]
        for side in sides {
            let all = seen.heights(reaching: side.halfWidth)
            let middle = (all.lowerBound + all.upperBound) / 2
            let reach = max((all.upperBound - all.lowerBound) / 2 - endAngle, 0)
            let count = Float(side.items.count)
            // Evenly round the side, with the least moves that part them.
            let spaced = spread(
                side.items.indices.map { middle + reach * sin(((Float($0) + 0.5) / count - 0.5) * .pi) },
                spacing: min(pitch, 2 * reach / max(count - 1, 1)), within: (middle - reach)...(middle + reach)
            )
            for (item, height) in zip(side.items, spaced) {
                directions[item.agentID] = view.direction(of: SIMD2(side.sign * seen.across(at: height), height))
            }
        }
        let targets = natural.map { item -> PeripheralIndicatorTarget in
            let direction = directions[item.agentID] ?? simd_normalize(fist)
            return PeripheralIndicatorTarget(
                agentID: item.agentID, side: item.side, angles: HeadSpace.angles(of: direction), opacity: item.opacity,
                distance: ring.distance(above: direction, half: rooms[item.agentID] ?? .zero, atMost: distance / cos(radius)),
                heading: item.heading
            )
        }
        return (targets, ring)
    }

    /// Half the angular size an indicator takes up with its flame.
    static func room(for agentID: String, flags: [String: SIMD2<Float>]) -> SIMD2<Float> {
        flags[agentID].map { $0 + flameAngle } ?? PeripheralIndicatorLayout.indicatorHalfAngles
    }

    /// How far away, up to `furthest`, an indicator at `angles` can be for none of `panels` to cover
    /// it from either eye. One on its line of sight and nearer has it come toward the head, to just in
    /// front, where it looks the same size in the same place and takes its own pinch.
    static func distance(
        inFrontOf panels: [(quad: WindowQuad, distance: Float)], at angles: SIMD2<Float>, half: SIMD2<Float>, atMost furthest: Float
    ) -> Float {
        panels.reduce(furthest) { nearest, panel in
            let clear = max(panel.distance - windowClearance, panel.distance / 2)
            guard clear < nearest else { return nearest }
            // As wide as either eye could see it past the panel, and behind every panel.
            let reach = half + SIMD2(atan(GatherBadgeClearance.Eyes.offset / panel.distance), 0)
            var indicator = PeripheralIndicatorLayout.quad(at: angles, distance: 100)
            (indicator.halfWidth, indicator.halfHeight) = (100 * tan(reach.x), 100 * tan(reach.y))
            return WindowOcclusion.covers(panel.quad, indicator, from: .zero) ? clear : nearest
        }
    }

    /// The last value going from `holding`, where `holds` is taken to be true, toward `other` at which
    /// it still is.
    fileprivate static func boundary(from holding: Float, to other: Float, where holds: (Float) -> Bool) -> Float {
        var (inside, outside) = (holding, other)
        for _ in 0..<16 {
            let middle = (inside + outside) / 2
            if holds(middle) { inside = middle } else { outside = middle }
        }
        return inside
    }
}

/// The ring as the eye sees it, a cone of half-angle `radius` round the way to the fist, as azimuth
/// from the fist and elevation from level with the floor. `level` is the fist's own elevation.
private struct SeenRing {
    let radius: Float
    let level: Float

    /// How far to each side of the fist the ring is at `height`: nothing above its top or below its
    /// bottom.
    func across(at height: Float) -> Float {
        let cosine = (cos(radius) - sin(height) * sin(level)) / max(cos(height) * cos(level), 1e-4)
        return acos(min(max(cosine, -1), 1))
    }

    /// The heights at which the ring is far enough out for an indicator centered on it, `halfWidth`
    /// wide to each side, not to reach past the fist to the other side.
    func heights(reaching halfWidth: Float) -> ClosedRange<Float> {
        // The nearer straight up or down, the more azimuth a width takes.
        func reaches(_ height: Float) -> Bool { across(at: height) >= halfWidth / max(cos(height), 0.2) }
        let low = PeripheralIndicatorRing.boundary(from: level, to: max(level - radius, -.pi / 2), where: reaches)
        let high = PeripheralIndicatorRing.boundary(from: level, to: min(level + radius, .pi / 2), where: reaches)
        return low...high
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
