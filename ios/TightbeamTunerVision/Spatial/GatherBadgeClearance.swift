import CoreGraphics
import Foundation
import RealityKit
import simd

/// Keeps each window's name badge clear of the gather ring's line, the indicators on it and the
/// fist, as seen from both eyes. They are nearer than the windows, so each eye sees them in front
/// of a different part of one, and what they hide is worked out in 3D: rays from each eye past
/// each of them onto the badge's own plane.
///
/// A badge moves within its plane by the least that clears everything, and only if something is in
/// its way, with its center still over its window. Where its window has no such place, the thin,
/// faint line may cross it. Badges that move also keep clear of the others.
enum GatherBadgeClearance {
    /// Attachment points in a meter.
    static let pointsPerMeter: Float = 1360

    /// A flat panel in 3D: its center, its own right and up, and half its size in meters.
    struct Quad: Equatable, Sendable {
        var center: SIMD3<Float>
        var right: SIMD3<Float>
        var up: SIMD3<Float>
        var halfWidth: Float
        var halfHeight: Float

        var normal: SIMD3<Float> { simd_cross(right, up) }

        init(center: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float>, halfWidth: Float, halfHeight: Float) {
            self.center = center
            self.right = simd_normalize(right)
            self.up = simd_normalize(up)
            self.halfWidth = halfWidth
            self.halfHeight = halfHeight
        }

        /// A view `size` points across at `position`, turned by `orientation`.
        init(position: SIMD3<Float>, orientation: simd_quatf, size: CGSize) {
            self.init(
                center: position,
                right: orientation.act(SIMD3(1, 0, 0)),
                up: orientation.act(SIMD3(0, 1, 0)),
                halfWidth: Float(size.width) / pointsPerMeter / 2,
                halfHeight: Float(size.height) / pointsPerMeter / 2
            )
        }

        var corners: [SIMD3<Float>] {
            let x = right * halfWidth, y = up * halfHeight
            return [center - x - y, center + x - y, center + x + y, center - x + y]
        }

        /// The panel's rectangle in its own coordinates, counterclockwise.
        var rectangle: [SIMD2<Float>] {
            [SIMD2(-halfWidth, -halfHeight), SIMD2(halfWidth, -halfHeight),
             SIMD2(halfWidth, halfHeight), SIMD2(-halfWidth, halfHeight)]
        }

        /// A point of the panel's plane in meters along its right and up from its center.
        func coordinates(of point: SIMD3<Float>) -> SIMD2<Float> {
            SIMD2(simd_dot(point - center, right), simd_dot(point - center, up))
        }

        /// The panel moved within its own plane, along its right and up.
        func moved(by offset: SIMD2<Float>) -> Quad {
            var moved = self
            moved.center += right * offset.x + up * offset.y
            return moved
        }
    }

    /// One window's badge where it belongs, at the window's center, and its window, in world space.
    struct Badge: Sendable {
        var key: String
        var quad: Quad
        var window: Quad
    }

    /// The wearer's eyes, in world space.
    struct Eyes: Sendable {
        /// How far each usually is to the side of the point between them, in meters.
        static let offset: Float = 0.032

        /// The point between them, where the head is.
        var center: SIMD3<Float>
        var left: SIMD3<Float>
        var right: SIMD3<Float>

        init(head: simd_float4x4) {
            let toSide = SIMD3(head.columns.0.x, head.columns.0.y, head.columns.0.z) * Self.offset
            center = SIMD3(head.columns.3.x, head.columns.3.y, head.columns.3.z)
            left = center - toSide
            right = center + toSide
        }
    }

    /// The ring's line: points round it in order, and half its width in meters.
    struct Line: Sendable {
        var points: [SIMD3<Float>]
        var halfWidth: Float

        /// What the eye sees of it, with `gap` left on each side as an angle: a flat strip facing
        /// the eye between each two points.
        func strips(from eye: SIMD3<Float>, gap: Float = 0) -> [[SIMD3<Float>]] {
            points.indices.compactMap { index in
                let from = points[index], to = points[(index + 1) % points.count]
                let across = simd_cross(to - from, (from + to) / 2 - eye)
                // Seen end on it is a point, and the strips beside it cover that.
                guard simd_length(across) > 1e-7 else { return nil }
                func side(_ point: SIMD3<Float>) -> SIMD3<Float> {
                    simd_normalize(across) * (halfWidth + simd_distance(point, eye) * tan(gap))
                }
                return [from - side(from), to - side(to), to + side(to), from + side(from)]
            }
        }
    }

    /// Outlines in world space of what is in the way.
    struct Blockers: Sendable {
        /// The indicators and the fist.
        var solid: [[SIMD3<Float>]] = []
        /// The ring's line.
        var line: [[SIMD3<Float>]] = []
    }

    /// Space left on each side of the ring's line, as an angle seen from the head.
    static let ringGap: Float = 0.3 * .pi / 180
    /// How far in front of its window's face all of a badge is, at least, in meters.
    static let windowGap: Float = 0.01
    /// Space left between two badges, in meters.
    static let badgeGap: Float = 0.01
    /// A badge with two ways round that are about as short keeps to the one it took. It changes
    /// to a way this much shorter, in meters, so a still hand's tremor does not swing it across.
    static let switchMargin: Float = 0.02
    /// Places nearer each other than this, in meters, are the same way round.
    private static let sameWay: Float = 0.05
    private static let tolerance: Float = 1e-5

    // MARK: - What is in the way

    /// The ring's line and the indicators where they are drawn, with some room round each, and the
    /// fist round `palm`. Any pose does: the ring need not face the eye.
    static func blockers(line: Line?, flags: [Quad], palm: SIMD3<Float>?, from eye: SIMD3<Float>) -> Blockers {
        let indicators = flags.map { flag in
            var flag = flag
            // The same room for its flame as the ring leaves round it.
            let flame = simd_distance(flag.center, eye) * tan(PeripheralIndicatorRing.flameAngle)
            flag.halfWidth += flame
            flag.halfHeight += flame
            return flag.corners
        }
        return Blockers(
            solid: indicators + (palm.map { [fist(at: $0, from: eye)] } ?? []),
            line: line?.strips(from: eye, gap: ringGap) ?? []
        )
    }

    /// What the eye sees of a fist closed round `palm`.
    static func fist(at palm: SIMD3<Float>, from eye: SIMD3<Float>) -> [SIMD3<Float>] {
        let turn = simd_quatf(from: SIMD3(0, 0, 1), to: simd_normalize(eye - palm))
        return (0..<24).map { step in
            let angle = 2 * Float.pi * Float(step) / 24
            return palm + turn.act(SIMD3(cos(angle), sin(angle), 0)) * PeripheralIndicatorRing.fistBallRadius
        }
    }

    /// What the eye sees of `outline` against `plane`, in the plane's own coordinates. With
    /// `inFrontOnly`, just the part between the eye and the plane, which hides what is on it.
    static func seen(
        _ outline: [SIMD3<Float>], against plane: Quad, from eye: SIMD3<Float>, inFrontOnly: Bool
    ) -> [SIMD2<Float>] {
        let normal = plane.normal
        let eyeToPlane = simd_dot(plane.center - eye, normal)
        guard abs(eyeToPlane) > 1e-6 else { return [] }
        func depth(_ point: SIMD3<Float>) -> Float { simd_dot(point - eye, normal) / eyeToPlane }
        var polygon = clip(outline) { depth($0) - 1e-3 }
        if inFrontOnly { polygon = clip(polygon) { 1 - depth($0) } }
        return polygon.map { plane.coordinates(of: eye + ($0 - eye) / depth($0)) }
    }

    #if DEBUG
    /// How much of `panel` the eye cannot see because `outline` is in the way, in square meters.
    static func hiddenArea(of panel: Quad, by outline: [SIMD3<Float>], from eye: SIMD3<Float>) -> Float {
        var shape = seen(outline, against: panel, from: eye, inFrontOnly: true)
        shape = clip(shape) { $0.x + panel.halfWidth }
        shape = clip(shape) { panel.halfWidth - $0.x }
        shape = clip(shape) { $0.y + panel.halfHeight }
        shape = clip(shape) { panel.halfHeight - $0.y }
        guard shape.count >= 3 else { return 0 }
        var twice: Float = 0
        for index in shape.indices {
            let a = shape[index], b = shape[(index + 1) % shape.count]
            twice += a.x * b.y - a.y * b.x
        }
        return abs(twice) / 2
    }
    #endif

    /// The part of a convex polygon where `keeping` is not negative.
    private static func clip<Point: SIMD>(_ polygon: [Point], keeping: (Point) -> Float) -> [Point] where Point.Scalar == Float {
        var result: [Point] = []
        for index in polygon.indices {
            let point = polygon[index], next = polygon[(index + 1) % polygon.count]
            let here = keeping(point), there = keeping(next)
            if here >= 0 { result.append(point) }
            if (here >= 0) != (there >= 0) { result.append(point + (next - point) * (here / (here - there))) }
        }
        return result
    }

    /// How much nearer the eye to draw `badge` so all of it is in front of its window's face,
    /// from `1` for where it is toward `0` at the eye. A badge faces the head and its window may
    /// not, so moved far enough it would pass behind the window. Drawn smaller by the same factor,
    /// it looks the same size in the same place.
    static func nearness(of badge: Quad, inFrontOf window: Quad, from eye: SIMD3<Float>) -> Float {
        let towardEye = simd_dot(eye - window.center, window.normal)
        let normal = towardEye < 0 ? -window.normal : window.normal
        let eyeDistance = abs(towardEye)
        guard eyeDistance > windowGap else { return 1 }
        return badge.corners.reduce(1) { nearest, corner in
            let distance = simd_dot(corner - window.center, normal)
            return distance < windowGap ? min(nearest, (eyeDistance - windowGap) / (eyeDistance - distance)) : nearest
        }
    }

    // MARK: - Where each badge goes

    /// How far each badge moves from where it belongs, along its own right and up, in meters.
    /// `previous` is last frame's answer.
    static func offsets(
        for badges: [Badge], past blockers: Blockers, from eyes: Eyes, previous: [String: SIMD2<Float>] = [:]
    ) -> [String: SIMD2<Float>] {
        /// Where `badge` cannot go for `outline`: what either eye sees of it, and all between.
        func region(of badge: Quad, overlapping outline: [SIMD3<Float>], inFrontOnly: Bool) -> Region? {
            Region(of: badge, overlapping: [eyes.left, eyes.right].flatMap {
                seen(outline, against: badge, from: $0, inFrontOnly: inFrontOnly)
            })
        }
        var result: [String: SIMD2<Float>] = [:]
        var standing: [Quad] = []
        var moving: [(badge: Badge, solid: [Region], line: [Region])] = []
        for badge in badges.sorted(by: { $0.key < $1.key }) {
            func regions(_ outlines: [[SIMD3<Float>]]) -> [Region] {
                outlines.compactMap { region(of: badge.quad, overlapping: $0, inFrontOnly: true) }
            }
            let solid = regions(blockers.solid), line = regions(blockers.line)
            if (solid + line).contains(where: { $0.contains(.zero) }) {
                moving.append((badge, solid, line))
            } else {
                result[badge.key] = .zero
                standing.append(badge.quad)
            }
        }
        for (badge, solid, line) in moving {
            let others = standing.compactMap { other -> Region? in
                var other = other
                other.halfWidth += badgeGap
                other.halfHeight += badgeGap
                return region(of: badge.quad, overlapping: other.corners, inFrontOnly: false)
            }
            let window = Region(seen(badge.window.corners, against: badge.quad, from: eyes.center, inFrontOnly: false))
            let taken = solid + others
            let offset = nearestFree(of: taken + line, within: window, previous: previous[badge.key])
                ?? nearestFree(of: taken, within: window, previous: previous[badge.key])
                ?? nearestFree(of: taken, within: nil, previous: previous[badge.key])
                ?? .zero
            result[badge.key] = offset
            standing.append(badge.quad.moved(by: offset))
        }
        return result
    }

    /// The point nearest zero that is in none of `taken`, and in `bounds` if given. It is on the
    /// edge of one of them, straight out from zero, or where two edges cross.
    private static func nearestFree(of taken: [Region], within bounds: Region?, previous: SIMD2<Float>?) -> SIMD2<Float>? {
        var best: SIMD2<Float>?
        // The one nearest the last answer, the same way round.
        var kept: SIMD2<Float>?
        func consider(_ point: SIMD2<Float>) {
            let length = simd_length(point)
            let isBest = best.map { length < simd_length($0) } ?? true
            let isKept = previous.map { previous in
                let change = simd_distance(point, previous)
                return previous != .zero && change < sameWay && (kept.map { change < simd_distance($0, previous) } ?? true)
            } ?? false
            guard isBest || isKept, bounds?.contains(point, orEdge: true) ?? true,
                  !taken.contains(where: { $0.contains(point) }) else { return }
            if isBest { best = point }
            if isKept { kept = point }
        }
        consider(.zero)
        if best != nil { return best }
        let edges = taken.flatMap(\.edges)
        for edge in edges { consider(edge.normal * edge.offset) }
        // The nearest edges first: no point of one is nearer zero than the edge is.
        let crossing = (edges + (bounds?.edges ?? [])).sorted { abs($0.offset) < abs($1.offset) }
        func isTooFar(_ edge: Region.Edge) -> Bool { best.map { abs(edge.offset) > simd_length($0) + switchMargin } ?? false }
        for (index, a) in crossing.enumerated() {
            if isTooFar(a) { break }
            for b in crossing[(index + 1)...] {
                if isTooFar(b) { break }
                let determinant = a.normal.x * b.normal.y - a.normal.y * b.normal.x
                guard abs(determinant) > 1e-6 else { continue }
                consider(SIMD2(
                    a.offset * b.normal.y - b.offset * a.normal.y,
                    a.normal.x * b.offset - b.normal.x * a.offset
                ) / determinant)
            }
        }
        if let kept, let best, simd_length(kept) < simd_length(best) + switchMargin { return kept }
        return best
    }

    /// A convex region of a badge's plane.
    private struct Region {
        /// A side as the line `dot(normal, point) == offset`, with `normal` pointing out.
        struct Edge {
            var normal: SIMD2<Float>
            var offset: Float
        }

        var edges: [Edge] = []

        init?(_ points: [SIMD2<Float>]) {
            let corners = Self.hull(points)
            guard corners.count >= 3 else { return nil }
            for index in corners.indices {
                let from = corners[index]
                let along = corners[(index + 1) % corners.count] - from
                let length = simd_length(along)
                guard length > 1e-7 else { continue }
                let normal = SIMD2(along.y, -along.x) / length
                edges.append(Edge(normal: normal, offset: simd_dot(normal, from)))
            }
        }

        /// Every move of `badge` that puts some of it over `shape`.
        init?(of badge: Quad, overlapping shape: [SIMD2<Float>]) {
            guard shape.count >= 3 else { return nil }
            self.init(shape.flatMap { point in badge.rectangle.map { point + $0 } })
        }

        func contains(_ point: SIMD2<Float>, orEdge: Bool = false) -> Bool {
            let limit = orEdge ? tolerance : -tolerance
            return edges.allSatisfy { simd_dot($0.normal, point) - $0.offset < limit }
        }

        /// The corners of the smallest convex shape round `points`, counterclockwise.
        private static func hull(_ points: [SIMD2<Float>]) -> [SIMD2<Float>] {
            let sorted = points.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
            guard sorted.count >= 3 else { return [] }
            func half(_ points: [SIMD2<Float>]) -> [SIMD2<Float>] {
                var chain: [SIMD2<Float>] = []
                for point in points {
                    while chain.count >= 2 {
                        let a = chain[chain.count - 1] - chain[chain.count - 2]
                        let b = point - chain[chain.count - 1]
                        guard a.x * b.y - a.y * b.x <= 0 else { break }
                        chain.removeLast()
                    }
                    chain.append(point)
                }
                return Array(chain.dropLast())
            }
            return half(sorted) + half(sorted.reversed())
        }
    }
}

extension GatherBadgeClearance.Quad {
    /// An entity's view, `size` points across, where it is drawn.
    @MainActor
    init(_ entity: Entity, size: CGSize) {
        let scale = entity.scale(relativeTo: nil).x
        self.init(
            position: entity.position(relativeTo: nil),
            orientation: entity.orientation(relativeTo: nil),
            size: CGSize(width: size.width * CGFloat(scale), height: size.height * CGFloat(scale))
        )
    }

    /// The part of an entity's view in `rect`, in points from its center with +Y down.
    @MainActor
    init(_ entity: Entity, rect: CGRect) {
        self.init(entity, size: rect.size)
        center = entity.convert(
            position: SIMD3(Float(rect.midX), -Float(rect.midY), 0) / GatherBadgeClearance.pointsPerMeter, to: nil
        )
    }
}

/// Each badge's move out of the way of the gather ring, as drawn. While where it goes moves
/// smoothly, as the fist does, the badge moves with it, so it does not trail behind and get
/// covered. When that jumps, as to the other side of the ring, the badge swings over on the spring
/// the indicators ride on, as tight as Settings has it.
struct GatherBadgeOffsets: Sendable {
    /// The fastest a badge is carried along, in meters a second: 2 cm in a frame on the headset.
    private static let carrySpeed: Float = 1.8
    /// The most that speed changes from one frame to the next while where it goes moves smoothly.
    /// A single short jump changes it by more.
    private static let smoothChange: Float = 0.3

    private struct Motion {
        var goal: SIMD2<Float>
        /// How fast the goal last moved, in meters a second.
        var velocity: SIMD2<Float> = .zero
        /// How far the badge has been carried. The spring takes it the rest of the way.
        var carried: SIMD2<Float>
        var spring: SpringPoseFollower
    }

    private var motions: [String: Motion] = [:]

    /// How far the badge is drawn from where it belongs, or nil before it has been placed.
    subscript(key: String) -> SIMD2<Float>? {
        guard let motion = motions[key], let swing = motion.spring.transform?.columns.3 else { return nil }
        return motion.carried + SIMD2(swing.x, swing.y)
    }

    /// A badge new to `badges` starts where it is going. One no longer in it, fading out, stays
    /// where it was.
    mutating func step(
        _ badges: [GatherBadgeClearance.Badge], past blockers: GatherBadgeClearance.Blockers, from eyes: GatherBadgeClearance.Eyes,
        stiffness: Float, deltaTime: Float
    ) {
        let goals = GatherBadgeClearance.offsets(for: badges, past: blockers, from: eyes, previous: motions.mapValues(\.goal))
        for (key, goal) in goals {
            var motion = motions[key] ?? Motion(goal: goal, carried: goal, spring: SpringPoseFollower(stiffness: stiffness))
            let velocity = deltaTime > 0 ? (goal - motion.goal) / deltaTime : .zero
            if simd_length(velocity) <= Self.carrySpeed, simd_distance(velocity, motion.velocity) <= Self.smoothChange {
                motion.carried += goal - motion.goal
            }
            motion.goal = goal
            motion.velocity = velocity
            motion.spring.stiffness = stiffness
            motion.spring.step(toward: Transform(translation: SIMD3(goal - motion.carried, 0)).matrix, deltaTime: deltaTime)
            motions[key] = motion
        }
    }

    mutating func remove(_ key: String) { motions[key] = nil }

    mutating func reset() { motions = [:] }
}
