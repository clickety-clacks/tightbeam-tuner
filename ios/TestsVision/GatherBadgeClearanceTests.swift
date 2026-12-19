import RealityKit
import XCTest
import simd
@testable import TightbeamTunerVision

/// Name badges keep clear of the gather ring, its flags and the fist wherever it is, moving no
/// further than they must. The ring is laid out by the app's own code.
@MainActor
final class GatherBadgeClearanceTests: XCTestCase {
    private let eye = SIMD3<Float>(0, 1.5, 0)
    private let circle = GatherRingEntity()
    private var head: simd_float4x4 { Transform(translation: eye).matrix }
    private var eyes: GatherBadgeClearance.Eyes { GatherBadgeClearance.Eyes(head: head) }
    private let flagSizes = ["left": CGSize(width: 150, height: 38), "right": CGSize(width: 190, height: 38), "site": CGSize(width: 130, height: 40)]

    private func quad(azimuth: Float, height: Float = 0, distance: Float, size: CGSize) -> GatherBadgeClearance.Quad {
        let position = SIMD3(sin(azimuth) * distance, height, -cos(azimuth) * distance)
        return GatherBadgeClearance.Quad(
            position: eye + position,
            orientation: HeadSpace.levelOrientationFacingHead(from: position, in: head),
            size: size
        )
    }

    private func badge(_ key: String, azimuth: Float, distance: Float = 1.4, width: CGFloat = 700) -> GatherBadgeClearance.Badge {
        GatherBadgeClearance.Badge(
            key: key,
            quad: quad(azimuth: azimuth, distance: distance - 0.03, size: CGSize(width: width, height: 144)),
            window: quad(azimuth: azimuth, distance: distance, size: CGSize(width: 680, height: 760))
        )
    }

    private var badges: [GatherBadgeClearance.Badge] {
        [badge("a", azimuth: -0.62), badge("b", azimuth: 0, width: 420), badge("c", azimuth: 0.62, distance: 1.1)]
    }

    /// A fist with its forearm pointing toward `forearm`.
    private func hand(_ palm: SIMD3<Float>, forearm: SIMD3<Float>) -> HandJointSample {
        let along = simd_normalize(forearm)
        let knuckle = palm + along * 0.035, tip = palm + along * 0.01, wrist = palm - along * 0.05
        return HandJointSample(
            wrist: wrist, palmCenter: palm, indexKnuckle: knuckle, indexTip: tip, middleKnuckle: knuckle, middleTip: tip,
            ringKnuckle: knuckle, ringTip: tip, littleKnuckle: knuckle, littleTip: tip, forearm: wrist - along * 0.12
        )
    }

    /// The ring and flags drawn round `fist` as the app draws them, with the arm pointing ahead
    /// and a little up, or toward `forearm`. The ring is then drawn `growth` times as large.
    private func blockers(
        fist: SIMD3<Float>, forearm: SIMD3<Float> = SIMD3(-0.15, 0.3, -0.2), growth: Float = 1
    ) throws -> GatherBadgeClearance.Blockers {
        let windows = [("left", Float(-2.2)), ("right", 1.9), ("site", 2.8)].map { key, azimuth in
            let direction = SIMD3(sin(azimuth), 0, -cos(azimuth)) * 1.4
            let turn = simd_quatf(angle: -azimuth, axis: SIMD3(0, 1, 0))
            return PeripheralWindowInput(agentID: key, panel: SpatialPanel(
                transform: Transform(rotation: turn, translation: eye + direction).matrix,
                lower: SIMD2(-0.25, -0.28), upper: SIMD2(0.25, 0.28)
            ))
        }
        let natural = PeripheralIndicatorLayout.layout(windows: windows, agentList: nil, headTransform: head)
        var ring = PeripheralIndicatorRing.arrange(
            natural: natural, hand: hand(fist, forearm: forearm), up: SIMD3(0, 1, 0),
            flags: flagSizes.mapValues { SIMD2(atan(Float($0.width) / 2720), atan(Float($0.height) / 2720)) }
        )
        XCTAssertEqual(ring.targets.count, 3)
        let root = Entity()
        root.transform = Transform(matrix: head)
        root.addChild(circle.entity)
        ring.ring.radius *= growth
        circle.update(ring.ring, amount: 1)
        let flags = ring.targets.map { target -> GatherBadgeClearance.Quad in
            let flag = Entity()
            root.addChild(flag)
            flag.position = HeadSpace.point(at: target.angles, distance: target.distance)
            flag.scale = SIMD3(repeating: target.distance / PeripheralIndicatorLayout.distance)
            flag.orientation = HeadSpace.levelOrientationFacingHead(from: flag.position, in: head)
            return GatherBadgeClearance.Quad(flag, size: flagSizes[target.agentID] ?? .zero)
        }
        return GatherBadgeClearance.blockers(line: try XCTUnwrap(circle.line), flags: flags, palm: eye + fist, from: eye)
    }

    /// How much of `quad`, in square meters, the ring's line, the flags and the fist hide
    /// from either eye.
    private func hidden(_ quad: GatherBadgeClearance.Quad, by blockers: GatherBadgeClearance.Blockers) -> Float {
        hidden(quad, by: blockers.solid + blockers.line)
    }

    private func hidden(_ quad: GatherBadgeClearance.Quad, by outlines: [[SIMD3<Float>]]) -> Float {
        [eyes.left, eyes.right].reduce(0) { hidden, eye in
            outlines.reduce(hidden) { $0 + GatherBadgeClearance.hiddenArea(of: quad, by: $1, from: eye) }
        }
    }

    private var fists: [SIMD3<Float>] {
        stride(from: Float(-0.36), through: 0.36, by: 0.04).flatMap { x in
            stride(from: Float(-0.24), through: 0.16, by: 0.04).map { SIMD3(x, $0, -0.42) }
        }
    }

    func testBadgesAreClearWhereverTheFistIsAndOnlyThoseInTheWayMove() throws {
        try checkBadges()
    }

    /// The ring lies on the arm, so it is seen tilted, edge-on or flat.
    func testBadgesAreClearHoweverTheArmPoints() throws {
        for forearm in [SIMD3<Float>(0, 0, -1), SIMD3(-1, 0, -0.3), SIMD3(-1, 1, -0.2), SIMD3(0, 1, 0)] { try checkBadges(forearm: forearm) }
    }

    private func checkBadges(forearm: SIMD3<Float> = SIMD3(-0.15, 0.3, -0.2)) throws {
        var moved = 0, crossed = 0
        for fist in fists {
            let blockers = try blockers(fist: fist, forearm: forearm)
            let offsets = GatherBadgeClearance.offsets(for: badges, past: blockers, from: eyes)
            var drawn: [GatherBadgeClearance.Quad] = []
            for badge in badges {
                let offset = try XCTUnwrap(offsets[badge.key])
                let quad = badge.quad.moved(by: offset)
                XCTAssertLessThan(hidden(quad, by: blockers.solid), 1e-5, "\(badge.key) with the fist at \(fist)")
                if hidden(quad, by: blockers.line) >= 1e-5 {
                    crossed += 1
                    // Badges that stay where they are, and those placed before this one.
                    let others = badges.filter { $0.key != badge.key && (offsets[$0.key] == .zero || $0.key < badge.key) }
                        .map { $0.quad.moved(by: offsets[$0.key] ?? .zero) }
                    let free = clearPlace(for: badge, past: blockers, and: others)
                    XCTAssertNil(free, "The line crosses \(badge.key) with the fist at \(fist), though its window has a clear place")
                }
                if hidden(badge.quad, by: blockers) == 0 {
                    XCTAssertEqual(offset, .zero, "\(badge.key) was not in the way with the fist at \(fist)")
                }
                if offset != .zero { moved += 1 }
                // Its center is still over its own window, as the eye sees them.
                let window = GatherBadgeClearance.seen(badge.window.corners, against: badge.quad, from: eye, inFrontOnly: false)
                XCTAssertEqual(Self.distance(from: offset, to: window), 0, accuracy: 1e-4, "\(badge.key) with the fist at \(fist)")
                for other in drawn {
                    XCTAssertLessThan(hidden(quad, by: [other.corners]) + hidden(other, by: [quad.corners]), 1e-5, "Badges meet with the fist at \(fist)")
                }
                drawn.append(quad)
            }
        }
        XCTAssertGreaterThan(moved, 50, "The fists were in the way of the badges")
        print("The line crosses \(crossed) of \(fists.count * badges.count) badges with the arm toward \(forearm)")
    }

    /// A move that puts the badge clear of everything with its center over its window, if trying
    /// places all over the window finds one.
    private func clearPlace(
        for badge: GatherBadgeClearance.Badge, past blockers: GatherBadgeClearance.Blockers, and others: [GatherBadgeClearance.Quad]
    ) -> SIMD2<Float>? {
        let window = GatherBadgeClearance.seen(badge.window.corners, against: badge.quad, from: eye, inFrontOnly: false)
        for x in stride(from: -badge.window.halfWidth, through: badge.window.halfWidth, by: 0.02) {
            for y in stride(from: -badge.window.halfHeight, through: badge.window.halfHeight, by: 0.02) {
                let place = SIMD2(x, y), quad = badge.quad.moved(by: place)
                if Self.distance(from: place, to: window) == 0, hidden(quad, by: blockers) == 0,
                   hidden(quad, by: others.map(\.corners)) == 0 { return place }
            }
        }
        return nil
    }

    /// The space inside a large ring is free. The line crosses a badge only when it must, and the
    /// flags and the fist never do, with the badge's center still over its window.
    func testALargeRingLeavesBadgesOverTheirWindows() throws {
        var clear = 0, inside = 0
        for growth in [Float(1.5), 2, 3] {
            for fist in fists {
                let blockers = try blockers(fist: fist, forearm: SIMD3(0, 1, 0), growth: growth)
                let offsets = GatherBadgeClearance.offsets(for: badges, past: blockers, from: eyes)
                for badge in badges {
                    let offset = try XCTUnwrap(offsets[badge.key])
                    let quad = badge.quad.moved(by: offset)
                    XCTAssertLessThan(hidden(quad, by: blockers.solid), 1e-5, "\(badge.key) with the fist at \(fist), ring \(growth)")
                    let window = GatherBadgeClearance.seen(badge.window.corners, against: badge.quad, from: eye, inFrontOnly: false)
                    XCTAssertEqual(Self.distance(from: offset, to: window), 0, accuracy: 1e-4, "\(badge.key) with the fist at \(fist), ring \(growth)")
                    if hidden(quad, by: blockers.line) < 1e-5 { clear += 1 }
                    if offset == .zero, hidden(badge.quad, by: [blockers.line.map { $0[3] }]) > 0 { inside += 1 }
                }
            }
        }
        XCTAssertGreaterThan(clear, 300)
        XCTAssertGreaterThan(inside, 0, "No badge stayed where it was inside the ring")
    }

    /// No shorter move in any direction clears everything.
    func testABadgeMovesNoFurtherThanItMust() throws {
        let only = [badge("b", azimuth: 0, width: 420)]
        for fist in [SIMD3<Float>(0.06, -0.06, -0.42), SIMD3(0, 0, -0.42), SIMD3(-0.1, 0.06, -0.5)] {
            let blockers = try blockers(fist: fist)
            let offset = try XCTUnwrap(GatherBadgeClearance.offsets(for: only, past: blockers, from: eyes)["b"])
            let length = simd_length(offset)
            XCTAssertGreaterThan(length, 0.01, "Not in the way with the fist at \(fist)")
            for step in 0..<180 {
                let angle = 2 * Float.pi * Float(step) / 180
                for part in stride(from: Float(0.02), through: 0.98, by: 0.04) {
                    let shorter = SIMD2(cos(angle), sin(angle)) * length * part
                    XCTAssertGreaterThan(hidden(only[0].quad.moved(by: shorter), by: blockers), 0, "\(shorter) is shorter than \(offset)")
                }
            }
        }
    }

    /// Two windows near each other, both badges behind the ring.
    func testMovedBadgesDoNotLandOnEachOther() throws {
        let pair = [badge("a", azimuth: -0.16, width: 420), badge("b", azimuth: 0.16, distance: 1.2, width: 420)]
        for x in stride(from: Float(-0.1), through: 0.1, by: 0.01) {
            let blockers = try blockers(fist: SIMD3(x, 0, -0.42))
            let offsets = GatherBadgeClearance.offsets(for: pair, past: blockers, from: eyes)
            let drawn = try pair.map { $0.quad.moved(by: try XCTUnwrap(offsets[$0.key])) }
            XCTAssertLessThan(hidden(drawn[0], by: [drawn[1].corners]) + hidden(drawn[1], by: [drawn[0].corners]), 1e-5, "fist at \(x)")
            for quad in drawn { XCTAssertLessThan(hidden(quad, by: blockers), 1e-5, "fist at \(x)") }
        }
    }

    /// As the fist crosses the view at 10 cm a second the badges go with it. They swing over on
    /// their spring when the way round changes, never jump, and are covered only while they do.
    func testBadgesSwingAsTheFistMoves() throws {
        var offsets = GatherBadgeOffsets()
        var last: [String: SIMD2<Float>] = [:]
        var covered: [String: Int] = [:], longest = 0
        var steps: [String: [SIMD2<Float>]] = [:]
        for frame in 0..<720 {
            let x = -0.3 + 0.6 * min(Float(frame) / 540, 1)
            let blockers = try blockers(fist: SIMD3(x, -0.1, -0.42))
            offsets.step(
                badges, past: blockers, from: eyes, stiffness: ImmersiveFollowSpring.indicators.defaultStiffness, deltaTime: 1 / 90
            )
            for badge in badges {
                let offset = try XCTUnwrap(offsets[badge.key])
                if let before = last[badge.key] { XCTAssertLessThan(simd_distance(before, offset), 0.03, "\(badge.key), frame \(frame)") }
                if let before = last[badge.key] { steps[badge.key, default: []].append(offset - before) }
                last[badge.key] = offset
                // A twentieth of it, for either eye.
                let isCovered = hidden(badge.quad.moved(by: offset), by: blockers) > 0.05 * 4 * badge.quad.halfWidth * badge.quad.halfHeight
                covered[badge.key] = isCovered ? (covered[badge.key] ?? 0) + 1 : 0
                longest = max(longest, covered[badge.key] ?? 0)
            }
        }
        XCTAssertLessThan(longest, 40, "A badge was covered for \(longest) frames on end")
        // No hop: a step unlike both the one before and the one after.
        for (key, steps) in steps {
            for index in steps.indices.dropFirst().dropLast() {
                let hop = min(simd_distance(steps[index], steps[index - 1]), simd_distance(steps[index], steps[index + 1]))
                XCTAssertLessThan(hop, 0.006, "\(key) hopped in frame \(index + 1)")
            }
        }
        // At rest, each is clear.
        let blockers = try blockers(fist: SIMD3(0.3, -0.1, -0.42))
        for badge in badges {
            XCTAssertLessThan(hidden(badge.quad.moved(by: try XCTUnwrap(last[badge.key])), by: blockers), 1e-4, badge.key)
        }
    }

    /// How far `point` is outside the convex `shape`, either way round.
    private static func distance(from point: SIMD2<Float>, to shape: [SIMD2<Float>]) -> Float {
        let turn: Float = zip(shape, shape.dropFirst() + shape.prefix(1)).reduce(0) { $0 + $1.0.x * $1.1.y - $1.0.y * $1.1.x } < 0 ? -1 : 1
        return zip(shape, shape.dropFirst() + shape.prefix(1)).map { a, b in
            let along = simd_normalize(b - a)
            return turn * simd_dot(SIMD2(along.y, -along.x), point - a)
        }.reduce(0, max)
    }
}
