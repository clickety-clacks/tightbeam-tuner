import simd
import XCTest
@testable import TightbeamTunerVision

/// The turntable pulled in until its windows would bump into each other (T11): they make room round the
/// user for a while, a full row comes no nearer, and pushing out puts everything back.
@MainActor
final class VisionPullInTests: XCTestCase {
    private let degree: Float = .pi / 180
    private let eye = SIMD3<Float>(0, 1.4, 0)

    private func head(turned: Float = 0, at position: SIMD3<Float>? = nil) -> simd_float4x4 {
        var matrix = simd_float4x4(simd_quatf(angle: turned * degree, axis: SIMD3(0, 1, 0)))
        matrix.columns.3 = SIMD4(position ?? eye, 1)
        return matrix
    }

    /// A place round to the right, in degrees, this far above the level rows rest at.
    private func place(_ right: Float, _ up: Float = 0, distance: Float = 1.55) -> SIMD3<Float> {
        eye + SIMD3(0, ImmersiveRowSetting.height.defaultValue, 0)
            + SpatialTurntableController.arcPosition(azimuth: right * degree, radius: distance, height: up)
    }

    private func workspace(_ places: [String: SIMD3<Float>], scaling: Bool = true) -> SpatialTurntableController {
        let controller = SpatialTurntableController()
        if !scaling { (controller.edgeScaling.sideways.amount, controller.edgeScaling.upDown.amount) = (0, 0) }
        controller.arrangeAroundHead(agentIDs: places.keys.sorted(), headTransform: head())
        for (id, place) in places { controller.moveWindow(agentID: id, toLocalPosition: place, headTransform: head()) }
        settle(controller)
        return controller
    }

    private func settle(_ controller: SpatialTurntableController, seconds: Float = 3, head: simd_float4x4? = nil) {
        for _ in 0..<Int(seconds * 90) { controller.step(deltaTime: 1.0 / 90, headTransform: head ?? self.head()) }
    }

    /// Moves the fists from a spread of `from` to one of `to`, times what it was as they closed.
    private func pull(
        _ controller: SpatialTurntableController, from: Float = 1, to: Float, seconds: Float = 2, _ each: () -> Void = {}
    ) {
        let frames = Int(seconds * 90)
        for frame in 1...frames {
            let spread = exp(simd_mix(log(from), log(to), Float(frame) / Float(frames)))
            controller.updateTwoHandGrab(rotation: 0, separationScale: spread, headTransform: head())
            controller.step(deltaTime: 1.0 / 90, headTransform: head())
            each()
        }
    }

    private func home(_ controller: SpatialTurntableController, _ id: String) -> SIMD3<Float> { controller.window(for: id)!.localPosition }
    private func drawn(_ controller: SpatialTurntableController, _ id: String) -> SIMD3<Float> {
        controller.drawnWindow(controller.window(for: id)!).localPosition
    }
    /// How far from the middle of the level a window is drawn.
    private func away(_ controller: SpatialTurntableController, _ id: String) -> Float { simd_distance(drawn(controller, id), place(0, distance: 0)) }
    private func azimuth(_ point: SIMD3<Float>) -> Float { SpatialTurntableController.horizontalAzimuth(of: point - eye) }

    /// `ids` in order round to the right from behind, as they are drawn.
    private func order(_ controller: SpatialTurntableController, _ ids: [String]) -> [String] {
        let round = ids.sorted { azimuth(drawn(controller, $0)) < azimuth(drawn(controller, $1)) }
        let first = round.firstIndex(of: ids[0])!
        return Array(round[first...] + round[..<first])
    }

    /// The pairs of `ids` one of which covers some of the other, as they are drawn, seen from the eye.
    private func covering(_ controller: SpatialTurntableController, _ ids: [String]) -> [String] {
        let quads = ids.map { id -> WindowQuad in
            var window = controller.drawnWindow(controller.window(for: id)!)
            let scale = CGFloat(controller.drawnScale(id))
            window.size = CGSize(width: window.size.width * scale, height: window.size.height * scale)
            return SpatialTurntableController.quad(of: window)
        }
        return ids.indices.flatMap { i in
            ids.indices.filter { $0 > i && SpatialTurntableController.overlap(quads[i], quads[$0], from: eye) }.map { "\(ids[i]) and \(ids[$0])" }
        }
    }

    private let six: [String: SIMD3<Float>] = {
        var places: [String: SIMD3<Float>] = [:]
        let level = SIMD3<Float>(0, 1.4 + ImmersiveRowSetting.height.defaultValue, 0)
        for (index, right) in [Float(-58), -33, -8, 14, 37, 62].enumerated() {
            places["a\(index)"] = level + SpatialTurntableController.arcPosition(
                azimuth: right * .pi / 180, radius: 1.5 + 0.1 * Float(index % 3), height: index.isMultiple(of: 2) ? 0.03 : -0.03
            )
        }
        for (index, right) in [Float(-20), 25].enumerated() {
            places["b\(index)"] = level + SpatialTurntableController.arcPosition(azimuth: right * .pi / 180, radius: 1.5, height: 0.75)
        }
        return places
    }()
    private let row = (0..<6).map { "a\($0)" }, other = ["b0", "b1"]

    /// Six in a row and two in another, all the way in and back out, with and without windows shrinking
    /// to the side.
    func testARowGoesRoundTheUserAsItIsPulledInAndBack() {
        for scaling in [true, false] {
            let controller = workspace(six, scaling: scaling), before = controller.windows
            XCTAssertEqual(covering(controller, row), [])
            for id in six.keys { XCTAssertEqual(drawn(controller, id), home(controller, id), "\(id) was aside already") }

            controller.beginTwoHandGrab(headTransform: head())
            var steps: [(pull: Float, row: Float, other: Float)] = [], covered: Set<String> = [], behind: Float = 0, jump: Float = 0
            var last = Dictionary(uniqueKeysWithValues: six.keys.map { ($0, drawn(controller, $0)) })
            func watch() {
                covered.formUnion(covering(controller, row) + covering(controller, other))
                XCTAssertEqual(order(controller, row), row, "They changed places")
                steps.append((simd_distance(home(controller, "a0"), place(0, distance: 0)), away(controller, "a0"), away(controller, "b0")))
                behind = max(behind, row.map { abs(azimuth(drawn(controller, $0))) }.max()!)
                for id in six.keys {
                    jump = max(jump, simd_distance(drawn(controller, id), last[id]!))
                    last[id] = drawn(controller, id)
                }
            }
            pull(controller, to: 0.12, seconds: 6, watch)
            for _ in 0..<180 { controller.step(deltaTime: 1.0 / 90, headTransform: head()); watch() }
            XCTAssertEqual(covered, [], "Windows bumped into each other")
            XCTAssertGreaterThan(behind, 140 * degree, "The row did not go on behind")
            XCTAssertLessThan(jump, 0.06, "A window jumped")
            let nearest = steps.map(\.row).min()!
            print("Scaling \(scaling): the row of six stops \(nearest) m away, the row of two \(steps.map(\.other).min()!) m")
            XCTAssertGreaterThan(nearest, 0.4)
            XCTAssertLessThan(steps.map(\.other).min()!, nearest - 0.05, "The other row stopped too")
            // The full row stood still while the other came on.
            let full = steps.first { $0.row < nearest * 1.03 }!, end = steps.last!
            XCTAssertEqual(full.row, end.row, accuracy: 0.03)
            XCTAssertLessThan(end.other, full.other - 0.05)

            // Nothing can come nearer: the fists, far past that, push out at once.
            let stopped = away(controller, "b0"), own = simd_distance(home(controller, "b0"), place(0, distance: 0))
            pull(controller, from: 0.12, to: 0.13, seconds: 0.2)
            settle(controller, seconds: 0.5)
            XCTAssertGreaterThan(simd_distance(home(controller, "b0"), place(0, distance: 0)), own * 1.01, "Pushing out did nothing at first")
            XCTAssertGreaterThanOrEqual(away(controller, "b0"), stopped)

            // Let go there, it stays, and the next push takes every window back to where it was put.
            controller.endTwoHandGrab()
            settle(controller)
            XCTAssertFalse(controller.isTurntableManipulated)
            let rest = simd_distance(home(controller, "a0"), place(0, distance: 0)) / simd_distance(before.first { $0.agentID == "a0" }!.localPosition, place(0, distance: 0))
            controller.beginTwoHandGrab(headTransform: head())
            pull(controller, to: 1 / rest, seconds: 3, watch)
            settle(controller)
            XCTAssertEqual(covered, [], "Windows bumped into each other on the way out")
            for window in before {
                XCTAssertLessThan(simd_distance(home(controller, window.agentID), window.localPosition), 2e-3, "\(window.agentID)'s own place changed")
                XCTAssertLessThan(simd_distance(drawn(controller, window.agentID), home(controller, window.agentID)), 1e-4, "\(window.agentID) is still aside")
            }
            controller.endTwoHandGrab()
        }
    }

    /// Windows move no farther than the bump needs, and only those that bump.
    func testOnlyWindowsThatWouldBumpMove() {
        let controller = workspace(["a": place(-12), "b": place(12), "c": place(100)])
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.75)
        settle(controller, seconds: 1)
        XCTAssertEqual(drawn(controller, "c"), home(controller, "c"))
        let a = azimuth(drawn(controller, "a")) / degree, b = azimuth(drawn(controller, "b")) / degree
        XCTAssertLessThan(a, -12.2)
        XCTAssertEqual(a, -b, accuracy: 0.3, "One made room for the other")
        XCTAssertEqual(covering(controller, ["a", "b", "c"]), [])
        XCTAssertLessThan(b, 16)
    }

    /// A hard pull runs into the end, gives a little, and comes back to rest there.
    func testACoastGivesAtTheEndAndSpringsBack() {
        let controller = workspace(six)
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: exp(-1.5), seconds: 0.5)
        controller.endTwoHandGrab()
        var nearest = Float.infinity
        for _ in 0..<450 {
            controller.step(deltaTime: 1.0 / 90, headTransform: head())
            nearest = min(nearest, away(controller, "b0"))
        }
        XCTAssertFalse(controller.isTurntableManipulated)
        XCTAssertEqual(controller.nearestPull(), 1, accuracy: 1e-3)
        let rest = away(controller, "b0")
        print("It came to \(nearest) m and rests at \(rest) m")
        XCTAssertGreaterThan(rest, nearest * 1.005, "It did not give")
        XCTAssertLessThan(rest, nearest * 1.2, "It gave too much")
        XCTAssertEqual(covering(controller, row), [])
    }

    /// A window the user put partly over another stays so, and pulling in hides no more of it.
    func testAnOverlapTheUserMadeStays() {
        let controller = workspace(["a": place(-5), "b": place(7, distance: 1.4), "c": place(60)])
        for id in ["a", "b", "c"] { XCTAssertEqual(drawn(controller, id), home(controller, id), "\(id) moved by itself") }
        // Wherever the head turns, and as they grow.
        for turned in [Float(50), -60, 0] {
            settle(controller, head: head(turned: turned))
            XCTAssertEqual(drawn(controller, "a"), home(controller, "a"))
        }
        func over() -> Float {
            let half = SpatialTurntableController.defaultWindowSize.width / 2 / 1360
            func reach(_ id: String) -> Float { atan(Float(half) / away(controller, id)) }
            return reach("a") + reach("b") - abs(azimuth(drawn(controller, "a")) - azimuth(drawn(controller, "b")))
        }
        let before = over()
        XCTAssertGreaterThan(before, 5 * degree)
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.5)
        settle(controller, seconds: 1)
        XCTAssertEqual(over(), before, accuracy: 0.5 * degree)
        pull(controller, from: 0.5, to: 1)
        settle(controller)
        for id in ["a", "b", "c"] { XCTAssertLessThan(simd_distance(drawn(controller, id), home(controller, id)), 1e-4) }
        XCTAssertEqual(over(), before, accuracy: 0.01 * degree)
    }

    /// V4: taken from where it stands for now and put down elsewhere, a window has its own place there.
    func testAWindowDraggedWhilePulledInStaysWhereItIsPut() throws {
        let controller = workspace(six)
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.5)
        controller.endTwoHandGrab()
        settle(controller)
        let taken = drawn(controller, "a5")
        XCTAssertGreaterThan(simd_distance(taken, home(controller, "a5")), 0.1, "It was not aside")
        let homes = Dictionary(uniqueKeysWithValues: row.map { ($0, home(controller, $0)) })
        // Into the other row, beside its two.
        controller.beginDrag(agentID: "a5")
        XCTAssertLessThan(simd_distance(home(controller, "a5"), taken), 1e-5)
        let apart = place(140, 0.75 * 0.5, distance: 0.8)
        controller.moveWindow(agentID: "a5", toLocalPosition: apart, headTransform: head())
        controller.endHandMoves()
        settle(controller)
        XCTAssertLessThan(simd_distance(home(controller, "a5"), apart), 1e-4)
        XCTAssertLessThan(simd_distance(drawn(controller, "a5"), apart), 1e-4)
        for id in row.dropLast() { XCTAssertEqual(home(controller, id), homes[id], "\(id)'s own place changed") }

        // Among the ones standing aside, over two of them: it stays between those.
        controller.beginDrag(agentID: "a0")
        settle(controller, seconds: 2)
        let left = drawn(controller, "a3"), right = drawn(controller, "a4")
        let between = place((azimuth(left) + azimuth(right)) / 2 / degree, distance: away(controller, "a3"))
        controller.moveWindow(agentID: "a0", toLocalPosition: between, headTransform: head())
        controller.endHandMoves()
        settle(controller)
        XCTAssertLessThan(abs(azimuth(drawn(controller, "a0")) - azimuth(between)), 8 * degree, "It slid away from where it was put")
        let own = azimuth(home(controller, "a0"))
        XCTAssertTrue((azimuth(home(controller, "a3"))...azimuth(home(controller, "a4"))).contains(own), "It is not between the two it was put between")
    }

    /// Full round the user, the row keeps its distance wherever the head turns, and nothing bumps.
    func testAFullRowIsSteadyAsTheHeadTurns() {
        let controller = workspace(six)
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.2)
        controller.endTwoHandGrab()
        settle(controller)
        let distance = away(controller, "a2"), homes = controller.windows.map(\.localPosition)
        var covered: Set<String> = []
        for frame in 0..<720 {
            controller.step(deltaTime: 1.0 / 90, headTransform: head(turned: Float(frame) / 2))
            covered.formUnion(covering(controller, row))
            XCTAssertEqual(away(controller, "a2"), distance, accuracy: 1e-3)
        }
        XCTAssertEqual(covered, [])
        XCTAssertEqual(controller.windows.map(\.localPosition), homes)
    }

    /// An indicator brings the window itself to the front, not the place it is aside from.
    func testAnIndicatorBringsAWindowThatStandsAsideToTheFront() throws {
        let controller = workspace(six)
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.35)
        controller.endTwoHandGrab()
        settle(controller)
        XCTAssertGreaterThan(abs(azimuth(drawn(controller, "a5")) - azimuth(home(controller, "a5"))), 20 * degree)
        controller.focusWindow(agentID: "a5", headTransform: head())
        settle(controller)
        XCTAssertEqual(azimuth(drawn(controller, "a5")), 0, accuracy: 0.5 * degree)
    }

    /// Immersive ended while pulled in, the own places are what is kept, and the next visit shows the
    /// windows as they stood, the ones the user put over each other too.
    func testTheNextVisitHasEveryWindowWhereItStood() {
        var places = six
        places["b1"] = place(-12, 0.75, distance: 1.4)
        let controller = workspace(places)
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.4)
        controller.comeToRest()
        settle(controller)
        XCTAssertGreaterThan(simd_distance(drawn(controller, "a5"), home(controller, "a5")), 0.1)
        XCTAssertFalse(controller.savedOverlaps["b0"]!.isEmpty)
        XCTAssertTrue(controller.savedOverlaps["a5"]!.isEmpty)

        let next = SpatialTurntableController()
        next.arrangeAroundHead(agentIDs: places.keys.sorted(), headTransform: head())
        for id in places.keys { next.moveWindow(agentID: id, toLocalPosition: home(controller, id), headTransform: head()) }
        next.restoreOverlaps(controller.savedOverlaps)
        next.step(deltaTime: 1.0 / 90, headTransform: head())
        for id in places.keys {
            XCTAssertEqual(home(next, id), home(controller, id))
            XCTAssertLessThan(simd_distance(drawn(next, id), drawn(controller, id)), 1e-3, "\(id) stands elsewhere")
        }
    }
}
