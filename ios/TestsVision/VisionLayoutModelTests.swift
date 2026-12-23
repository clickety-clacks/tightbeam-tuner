import simd
import RealityKit
import XCTest
@testable import TightbeamTunerVision

/// The one layout model: where every window is drawn, worked out in true 3D from the user's eye,
/// on springs.
@MainActor
final class VisionLayoutModelTests: XCTestCase {
    private let eyeHeight: Float = 1.4

    private func head(_ position: SIMD3<Float> = SIMD3(0, 1.4, 0), yaw: Float = 0) -> simd_float4x4 {
        var matrix = simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)))
        matrix.columns.3 = SIMD4(position, 1)
        return matrix
    }

    private func settle(_ controller: SpatialTurntableController, seconds: Float = 4, head: simd_float4x4) {
        for _ in 0..<Int(seconds * 90) { controller.step(deltaTime: 1.0 / 90, headTransform: head) }
    }

    /// A controller with `ids` open since before the visit, the first straight ahead.
    private func workspace(_ ids: [String], head: simd_float4x4, scaling: Bool = true) -> SpatialTurntableController {
        let controller = SpatialTurntableController()
        if !scaling {
            controller.edgeScaling.sideways.endpointPercent = 100
            controller.edgeScaling.upDown.endpointPercent = 100
        }
        // These fixtures isolate the ordinary peeking behaviour. VisionPullInTests exercises the
        // hold timer and the transition from peeking to an open space.
        controller.holdTime = .infinity
        controller.arrangeAroundHead(agentIDs: ids, headTransform: head)
        settle(controller, seconds: 1, head: head)
        return controller
    }

    private func home(_ controller: SpatialTurntableController, _ id: String) throws -> SpatialChatWindow {
        try XCTUnwrap(controller.window(for: id))
    }

    private func drawn(_ controller: SpatialTurntableController, _ id: String) throws -> SpatialChatWindow {
        controller.drawnWindow(try home(controller, id))
    }

    /// The panel of `window`, which is where it is drawn or elsewhere, as large as it is drawn.
    private func seen(_ controller: SpatialTurntableController, _ window: SpatialChatWindow) -> WindowQuad {
        var window = window
        let scale = CGFloat(controller.drawnScale(window.agentID))
        window.size = CGSize(width: window.size.width * scale, height: window.size.height * scale)
        return SpatialTurntableController.quad(of: window)
    }

    /// Puts `id` where it is held by its bar, as a drag does.
    private func drag(_ controller: SpatialTurntableController, _ id: String, to position: SIMD3<Float>, head: simd_float4x4) {
        controller.beginDrag(agentID: id)
        controller.moveWindow(agentID: id, toLocalPosition: position, headTransform: head)
    }

    /// The middle of the level rows rest at.
    private func level(_ controller: SpatialTurntableController, _ head: simd_float4x4) -> SIMD3<Float> {
        controller.levelPoint(around: eye(controller, head))
    }

    private func eye(_ controller: SpatialTurntableController, _ head: simd_float4x4) -> SIMD3<Float> {
        controller.localEyePoint(from: head)
    }

    // MARK: - True 3D Occlusion

    func testWindowsOverlapOnlyFromWhereTheHeadIs() {
        // Nearer and to the left; farther and straight ahead.
        let near = WindowQuad(position: SIMD3(-0.25, 1.4, -1.0), orientation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), size: CGSize(width: 400, height: 400))
        let far = WindowQuad(position: SIMD3(0, 1.4, -2.5), orientation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), size: CGSize(width: 1000, height: 800))
        XCTAssertNotEqual(near.center.z, far.center.z, "different depths")
        let here = SIMD3<Float>(0, 1.4, 0)
        XCTAssertTrue(WindowOcclusion.covers(near, far, from: here), "from here the near one hides part of the far one")
        XCTAssertFalse(WindowOcclusion.covers(far, near, from: here), "the far one hides nothing of the near one")
        let toTheRight = SIMD3<Float>(0.6, 1.4, 0)
        XCTAssertFalse(WindowOcclusion.covers(near, far, from: toTheRight), "from the right they are clear of each other")
        XCTAssertFalse(WindowOcclusion.covers(far, near, from: toTheRight))
    }

    func testWindowsLinedUpInAngleThatDoNotActuallyOverlap() {
        let eye = SIMD3<Float>(0, 1.4, 0)
        func direction(_ degrees: Float) -> SIMD3<Float> {
            SIMD3(sin(degrees * .pi / 180), 0, -cos(degrees * .pi / 180))
        }
        // A near panel facing the eye, 12° to the right.
        let near = WindowQuad(position: eye + direction(12), orientation: simd_quatf(angle: -12 * .pi / 180, axis: SIMD3(0, 1, 0)), size: CGSize(width: 272, height: 272))
        // A wide panel 30° to the right, 2 m off, turned almost edge on.
        let slanted = WindowQuad(position: eye + 2 * direction(30), orientation: simd_quatf(angle: 50 * .pi / 180, axis: SIMD3(0, 1, 0)), size: CGSize(width: 1360, height: 272))

        // By their center directions and half sizes over distance alone, they would overlap.
        func span(_ quad: WindowQuad) -> ClosedRange<Float> {
            let offset = quad.center - eye
            let azimuth = atan2(offset.x, -offset.z)
            let half = atan(quad.halfWidth / simd_length(offset))
            return (azimuth - half)...(azimuth + half)
        }
        XCTAssertTrue(span(near).overlaps(span(slanted)), "the angular estimate says they overlap")
        XCTAssertFalse(WindowOcclusion.covers(near, slanted, from: eye), "the real panels do not")
        XCTAssertFalse(WindowOcclusion.covers(slanted, near, from: eye))
    }

    // MARK: - Peek

    /// `a` is dragged in front of `b`, nearer and bigger, so all of `b` is hidden.
    private func dragInFront(_ controller: SpatialTurntableController, of id: String, by dragged: String, head: simd_float4x4) throws {
        let eye = self.eye(controller, head)
        let target = try home(controller, id).localPosition
        controller.setSize(CGSize(width: 1400, height: 1400), for: dragged)
        drag(controller, dragged, to: eye + (target - eye) * 0.55, head: head)
    }

    func testDraggingAWindowOverAnotherMakesItPeekAndItSpringsHome() throws {
        let head = self.head()
        let controller = workspace(["a", "b"], head: head)
        let homeBefore = try home(controller, "b")
        try dragInFront(controller, of: "b", by: "a", head: head)
        let held = try home(controller, "a").localPosition

        // Start the peek with the held window's settled size. When size changes during a peek,
        // the existing stay rule keeps a shorter strip visible instead of shifting again.
        for _ in 0..<360 { controller.stepViewEffects(deltaTime: 1.0 / 90) }
        controller.step(deltaTime: 1.0 / 90, headTransform: head)
        let peek = try XCTUnwrap(controller.peeks["b"], "b is all but hidden, so it peeks")
        XCTAssertLessThan(simd_distance(try drawn(controller, "b").localPosition, homeBefore.localPosition),
                          0.3 * peek.angle * simd_length(homeBefore.localPosition), "it springs, it does not jump")
        settle(controller, head: head)
        let peeking = try drawn(controller, "b")
        let eye = self.eye(controller, head)
        let quad = seen(controller, peeking)
        XCTAssertEqual(
            WindowOcclusion.visibleArea(of: quad, past: [seen(controller, try home(controller, "a"))], from: eye),
            WindowOcclusion.peekArea(of: quad, from: eye), accuracy: 0.03 * WindowOcclusion.peekArea(of: quad, from: eye),
            "a strip of it shows past the dragged window, and no more than that"
        )
        XCTAssertEqual(try home(controller, "b"), homeBefore, "where it really is has not changed")
        XCTAssertEqual(try home(controller, "a").localPosition, held, "the dragged window goes only where the hand puts it")

        // The drag moves off.
        drag(controller, "a", to: SIMD3(-1.5, 1.4, -0.5), head: head)
        settle(controller, head: head)
        XCTAssertEqual(try drawn(controller, "b").localPosition, homeBefore.localPosition, "b is back exactly home")
        XCTAssertNil(controller.peeks["b"])
    }

    func testCoastingWindowUsesLivePeekAndSavesOnlyTheSettledRealAnchor() throws {
        let head = self.head()
        let controller = workspace(["a", "b"], head: head)
        let eye = self.eye(controller, head)
        // Give the panels separate rows on the same sight line. A same-row pair can
        // become visible through ordinary row spacing as soon as the hand lets go.
        place(controller, "b", CGSize(width: 420, height: 420), elevation: 25, distance: 2.2, head: head)
        settle(controller, seconds: 0.7, head: head)
        let neighbour = try home(controller, "b")
        let under = eye + (neighbour.localPosition - eye) * 0.42
        controller.setSize(CGSize(width: 950, height: 900), for: "a")
        let grip = try drawn(controller, "a").localPosition
        XCTAssertTrue(controller.beginDrag(agentID: "a", at: grip))
        controller.moveHand(to: under)
        settle(controller, seconds: 0.7, head: head)
        XCTAssertNotNil(controller.peeks["b"])

        let released = try home(controller, "a").localPosition
        let velocity = SIMD3<Float>(1.4, 0.2, -0.3)
        controller.endHandMoves(release: .init(agentID: "a", velocity: velocity))
        controller.step(deltaTime: 1.0 / 90, headTransform: head)
        XCTAssertNotNil(controller.windowCoasts["a"])
        XCTAssertEqual(controller.rows().count, 2)
        XCTAssertNotNil(controller.peeks["b"], "The neighbour still peeks around the moving panel")
        XCTAssertEqual(try home(controller, "b").localPosition, neighbour.localPosition)
        let advancing = try home(controller, "a")
        XCTAssertGreaterThan(advancing.localPosition.x, released.x)
        XCTAssertEqual(controller.placementForSaving(advancing).localPosition, released)

        settle(controller, head: head)
        XCTAssertNil(controller.windowCoasts["a"])
        XCTAssertNil(controller.peeks["b"])
        XCTAssertEqual(try home(controller, "b").localPosition, neighbour.localPosition)
        let stopped = try home(controller, "a").localPosition
        XCTAssertGreaterThan(stopped.x, released.x + 0.6)
        XCTAssertEqual(controller.savedCustomPlacements["a"], stopped)
    }

    func testFastInwardCoastStopsAtTheExistingHeadClearance() throws {
        let head = self.head()
        let controller = workspace(["a"], head: head)
        let eye = self.eye(controller, head)
        let ahead = eye + SIMD3<Float>(0, 0, -0.5)
        XCTAssertTrue(controller.beginDrag(agentID: "a", at: try drawn(controller, "a").localPosition))
        controller.moveHand(to: ahead)
        controller.endHandMoves(release: .init(agentID: "a", velocity: SIMD3(0, 0, 10)))
        controller.step(deltaTime: 0.1, headTransform: head)
        XCTAssertNil(controller.windowCoasts["a"])
        XCTAssertEqual(try home(controller, "a").localPosition.z, -SpatialTurntableController.headClearance, accuracy: 0.001)
    }

    func testCoastLandingInOverlapLeavesBothWindowsVisibleAfterRestoringLayout() throws {
        let head = self.head()
        let ids = ["front", "behind"]
        let controller = workspace(ids, head: head)
        let eye = self.eye(controller, head)
        place(controller, "behind", CGSize(width: 420, height: 420), distance: 1.55, head: head)
        place(controller, "front", CGSize(width: 1250, height: 900), azimuth: -38, distance: 1.1, head: head)
        settle(controller, seconds: 1, head: head)

        XCTAssertTrue(controller.beginDrag(agentID: "front", at: try drawn(controller, "front").localPosition))
        controller.moveHand(to: eye + SIMD3(-0.38, 0, -0.9))
        controller.endHandMoves(release: .init(agentID: "front", velocity: SIMD3(0.76, 0, 0)))
        settle(controller, seconds: 5, head: head)

        XCTAssertNil(controller.windowCoasts["front"])
        XCTAssertNotNil(controller.savedOverlaps["front"]?["behind"], "The coast landed in a remembered overlap")
        let anchors = Dictionary(uniqueKeysWithValues: controller.windows.map {
            ($0.agentID, controller.placementForSaving($0).localPosition)
        })
        let covered = try XCTUnwrap(showing(controller, head: head, homes: Set(ids))["behind"])
        XCTAssertLessThan(covered.strips, 0.45, "The real anchors put the back panel behind the front one")
        assertNothingHidden(controller, head: head, "after an overlapping coast settles")

        let restored = SpatialTurntableController()
        restored.savedCustomPlacements = anchors
        restored.arrangeAroundHead(agentIDs: ids, headTransform: head)
        for window in controller.windows { restored.setSize(window.size, for: window.agentID) }
        restored.restoreOverlaps(controller.savedOverlaps)
        settle(restored, head: head)

        XCTAssertEqual(Dictionary(uniqueKeysWithValues: restored.windows.map { ($0.agentID, $0.localPosition) }), anchors)
        XCTAssertEqual(restored.savedOverlaps, controller.savedOverlaps)
        assertNothingHidden(restored, head: head, "after restoring the real anchors and overlap")
    }

    func testAWindowInFrontOfTheDraggedOneMovesUntilItIsClear() throws {
        let head = self.head()
        let controller = workspace(["a", "b"], head: head)
        let eye = self.eye(controller, head)
        let front = try home(controller, "b").localPosition
        // a is dragged behind b, seen partly past it.
        drag(controller, "a", to: eye + (front - eye) * 1.6, head: head)
        settle(controller, head: head)
        let dragged = seen(controller, try home(controller, "a"))
        XCTAssertNotNil(controller.peeks["b"])
        XCTAssertFalse(WindowOcclusion.covers(seen(controller, try drawn(controller, "b")), dragged, from: eye),
                       "the window in the hand is in full view")
    }

    func testAWindowHiddenAtRestPeeks() throws {
        let head = self.head()
        let controller = workspace(["a", "b"], head: head)
        let eye = self.eye(controller, head)
        // a, put down in front of b and bigger: b would be completely hidden.
        controller.setSize(CGSize(width: 1400, height: 1400), for: "a")
        controller.moveWindow(agentID: "a", toLocalPosition: eye + (try home(controller, "b").localPosition - eye) * 0.6, headTransform: head)
        settle(controller, head: head)
        XCTAssertNotNil(controller.peeks["b"])
        assertNothingHidden(controller, head: head, "put down behind")
    }

    /// How much of each window shows past all the others, where they are drawn or, for `homes`,
    /// where they really are: in peek strips, and as a share of the window.
    private func showing(
        _ controller: SpatialTurntableController, head: simd_float4x4, homes: Set<String> = []
    ) -> [String: (strips: Float, share: Float)] {
        let eye = self.eye(controller, head)
        let quads = controller.windows.map { window in
            seen(controller, homes.contains(window.agentID) ? window : controller.drawnWindow(window))
        }
        var shown: [String: (strips: Float, share: Float)] = [:]
        for (index, window) in controller.windows.enumerated() {
            var others = quads
            let quad = others.remove(at: index)
            let area = WindowOcclusion.visibleArea(of: quad, past: others, from: eye)
            shown[window.agentID] = (area / WindowOcclusion.peekArea(of: quad, from: eye), area / (4 * quad.halfWidth * quad.halfHeight))
        }
        return shown
    }

    /// No window, where it is drawn, is all but hidden by the others (V1).
    private func assertNothingHidden(
        _ controller: SpatialTurntableController, head: simd_float4x4, _ what: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        for (id, shown) in showing(controller, head: head) {
            XCTAssertGreaterThan(shown.strips, 0.45, "\(id) is hidden: \(what)", file: file, line: line)
        }
    }

    /// Puts `id` at `azimuth` degrees to the right of straight ahead, `elevation` degrees up.
    private func place(
        _ controller: SpatialTurntableController, _ id: String, _ size: CGSize = SpatialTurntableController.defaultWindowSize,
        azimuth: Float = 0, elevation: Float = 0, distance: Float, head: simd_float4x4
    ) {
        let a = azimuth * .pi / 180, e = elevation * .pi / 180
        controller.setSize(size, for: id)
        controller.moveWindow(
            agentID: id,
            toLocalPosition: eye(controller, head) + distance * SIMD3(cos(e) * sin(a), sin(e), -cos(e) * cos(a)),
            headTransform: head
        )
    }

    /// Puts `ids` one behind the other in `direction` from the eye, the nearest biggest.
    private func lineUp(_ controller: SpatialTurntableController, _ ids: [String], toward direction: SIMD3<Float>, head: simd_float4x4) {
        let eye = self.eye(controller, head)
        for (index, id) in ids.enumerated() {
            let size = CGFloat(1000 - 200 * index)
            controller.setSize(CGSize(width: size, height: size), for: id)
            controller.moveWindow(agentID: id, toLocalPosition: eye + (1 + 0.6 * Float(index)) * simd_normalize(direction), headTransform: head)
        }
    }

    func testNoWindowIsHiddenInAnyDirectionStraightAboveAndBelowIncluded() throws {
        let head = self.head()
        let ways: [(String, SIMD3<Float>)] = [
            ("overhead", SIMD3(0, 1, 0)), ("just off overhead", SIMD3(0.01, 1, -0.02)), ("below", SIMD3(0, -1, 0)),
            ("steeply up", SIMD3(0.1, 1, -0.3)), ("halfway up, behind", SIMD3(-0.5, 1, 1)), ("ahead", SIMD3(0, 0, -1))
        ]
        for (name, direction) in ways {
            let controller = workspace(["a", "b", "c"], head: head)
            lineUp(controller, ["a", "b", "c"], toward: direction, head: head)
            let homes = try ["b", "c"].map { try home(controller, $0) }
            settle(controller, head: head)
            XCTAssertNotNil(controller.peeks["b"], "\(name): b was behind a")
            assertNothingHidden(controller, head: head, name)
            XCTAssertEqual(try ["b", "c"].map { try home(controller, $0) }, homes, "\(name): only drawn aside")
            // Nothing in front any more: both go home.
            let eye = self.eye(controller, head)
            controller.moveWindow(agentID: "a", toLocalPosition: eye + SIMD3(1.5, 0, 0), headTransform: head)
            controller.moveWindow(agentID: "b", toLocalPosition: eye + SIMD3(0, 0, 1.5), headTransform: head)
            settle(controller, head: head)
            XCTAssertEqual(try drawn(controller, "c"), homes[1], name)
        }
    }

    func testNoWindowIsHiddenWhenAFistLiftRaisesThemSteeply() throws {
        let head = self.head()
        let controller = workspace(["a", "b"], head: head)
        lineUp(controller, ["a", "b"], toward: SIMD3(0, 0, -1), head: head)
        controller.beginTwoHandGrab(headTransform: head)
        for frame in 1...360 {
            controller.updateTwoHandGrab(rotation: 0, separationScale: 1, lift: 5 * Float(frame) / 360, headTransform: head)
            controller.step(deltaTime: 1.0 / 90, headTransform: head)
        }
        for window in controller.windows { XCTAssertGreaterThan(window.localPosition.y, 4) }
        settle(controller, head: head)
        assertNothingHidden(controller, head: head, "raised 5 m")
        // Let go, the row comes back. Put up there by hand and walked in under, they line up overhead.
        let raised = controller.windows
        controller.endTwoHandGrab()
        settle(controller, seconds: 6, head: head)
        assertNothingHidden(controller, head: head, "back at the level")
        for window in raised { controller.moveWindow(agentID: window.agentID, toLocalPosition: window.localPosition, headTransform: head) }
        let under = self.head(SIMD3(0, 1.4, -1.3))
        settle(controller, head: under)
        assertNothingHidden(controller, head: under, "from underneath")
    }

    func testAWindowWalledInOnBothSidesPeeksUpOrDown() throws {
        let head = self.head()
        let wall = (0..<8).map { "wall\($0)" }
        let controller = workspace(wall + ["behind"], head: head, scaling: false)
        let eye = self.eye(controller, head)
        for (index, id) in wall.enumerated() {
            let azimuth = 2 * Float.pi * Float(index) / Float(wall.count)
            controller.setSize(CGSize(width: 1200, height: 800), for: id)
            controller.moveWindow(agentID: id, toLocalPosition: eye + 0.9 * SIMD3(sin(azimuth), 0, -cos(azimuth)), headTransform: head)
        }
        controller.setSize(CGSize(width: 400, height: 400), for: "behind")
        controller.moveWindow(agentID: "behind", toLocalPosition: eye + SIMD3(0, 0, -2), headTransform: head)
        settle(controller, head: head)
        XCTAssertTrue([AsideWay.up, .down].contains(try XCTUnwrap(controller.peeks["behind"]).way))
        assertNothingHidden(controller, head: head, "walled in")
    }

    func testAWindowInPlainViewStaysPutWhateverTouchesItsEdges() throws {
        let head = self.head()
        // A nearer chat just over each side edge.
        let between = workspace(["left", "middle", "right"], head: head)
        place(between, "middle", distance: 2, head: head)
        place(between, "left", azimuth: -15, distance: 1.4, head: head)
        place(between, "right", azimuth: 15, distance: 1.4, head: head)
        // A wide window over only the bottom edge.
        let below = workspace(["wide", "middle"], head: head)
        place(below, "middle", distance: 2, head: head)
        place(below, "wide", CGSize(width: 1800, height: 500), elevation: -15, distance: 1.4, head: head)
        for (controller, name) in [(between, "a neighbour over each edge"), (below, "a window over the bottom edge")] {
            settle(controller, head: head)
            let shown = try XCTUnwrap(showing(controller, head: head)["middle"])
            XCTAssertLessThan(shown.share, 0.999, "\(name): it is touched")
            XCTAssertGreaterThan(shown.share, 0.5, name)
            XCTAssertTrue(controller.peeks.isEmpty, name)
        }
    }

    func testAWindowClearOfTheHeldOneIsNotLeftBehindAThird() throws {
        let head = self.head()
        let controller = workspace(["held", "near", "nearer"], head: head, scaling: false)
        place(controller, "held", distance: 1.6, head: head)
        place(controller, "near", azimuth: 2, distance: 1.5, head: head)
        place(controller, "nearer", azimuth: 20, distance: 1.2, head: head)
        controller.beginDrag(agentID: "held")
        settle(controller, head: head)
        let shown = showing(controller, head: head)
        XCTAssertEqual(try XCTUnwrap(shown["held"]).share, 1, accuracy: 1e-3, "the window in the hand is in full view")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(shown["near"]).strips, 0.95)
    }

    /// The same random numbers every run.
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// The small unsteady motion of a head or a hand, `size` meters RMS to the sides and half that
    /// up and down. It never repeats.
    private struct Sway {
        private var waves: [[SIMD3<Float>]] = []

        init(_ size: Float, using rng: inout Seeded) {
            for axis in 0..<3 {
                waves.append((0..<4).map { _ in
                    SIMD3((axis == 1 ? 0.5 : 1) * size / Float(2).squareRoot(),
                          2 * .pi * .random(in: 0.15...1.75, using: &rng), .random(in: 0...(2 * .pi), using: &rng))
                })
            }
        }

        func at(_ time: Float) -> SIMD3<Float> {
            let offsets = waves.map { $0.reduce(Float(0)) { $0 + $1.x * sin($1.y * time + $1.z) } }
            return SIMD3(offsets[0], offsets[1], offsets[2])
        }
    }

    /// How far the place a window is drawn at moved from one frame to the next, in radians to the
    /// right and up, if that is over a degree and a half.
    private func jump(to peek: WindowPeek?, from last: WindowPeek?) -> SIMD2<Float>? {
        func offset(_ peek: WindowPeek?) -> SIMD2<Float> {
            switch peek?.way {
            case nil: .zero
            case .right: SIMD2(peek!.angle, 0)
            case .left: SIMD2(-peek!.angle, 0)
            case .up: SIMD2(0, peek!.angle)
            case .down: SIMD2(0, -peek!.angle)
            }
        }
        let moved = offset(peek) - offset(last)
        return simd_length(moved) > 0.03 ? moved : nil
    }

    /// Seven seconds of a head that sways and, with a window held, a hand that trembles. Windows
    /// may move as that begins, and step farther out when the sway reaches farther than before; one
    /// that goes back the way it came after three seconds is swinging to and fro.
    private func assertNothingSwings(
        _ controller: SpatialTurntableController, held: String?, sway: Float, using rng: inout Seeded, _ name: String, line: UInt = #line
    ) throws {
        let headSway = Sway(sway, using: &rng), handSway = Sway(0.003, using: &rng)
        let hand = try held.map { try home(controller, $0).localPosition }
        var last = controller.peeks
        var lastJumps: [String: SIMD2<Float>] = [:]
        var swinging: Set<String> = []
        for frame in 0..<630 {
            let time = Float(frame) / 90
            let head = self.head(SIMD3(0, 1.4, 0) + headSway.at(time))
            if let held, let hand { controller.moveWindow(agentID: held, toLocalPosition: hand + handSway.at(time), headTransform: head) }
            controller.step(deltaTime: 1.0 / 90, headTransform: head)
            for id in controller.windows.map(\.agentID) {
                guard let jump = jump(to: controller.peeks[id], from: last[id]) else { continue }
                if time >= 3, let before = lastJumps[id], simd_dot(jump, before) < 0 { swinging.insert(id) }
                lastJumps[id] = jump
            }
            last = controller.peeks
        }
        XCTAssertEqual(swinging, [], "swinging, head swaying \(sway * 1000) mm: \(name)", line: line)
    }

    /// L2, V3: a window held at and around the edge of hiding another.
    func testAPeekingWindowDoesNotSwingWhenHeadAndHandSway() throws {
        var rng = Seeded(state: 41)
        for stop in stride(from: Float(-14), through: 14, by: 4) {
            let head = self.head()
            let controller = workspace(["held", "behind"], head: head)
            place(controller, "behind", CGSize(width: 500, height: 500), distance: 2, head: head)
            controller.beginDrag(agentID: "held")
            place(controller, "held", CGSize(width: 760, height: 760), azimuth: -20, distance: 1.2, head: head)
            settle(controller, seconds: 1, head: head)
            place(controller, "held", CGSize(width: 760, height: 760), azimuth: stop, distance: 1.2, head: head)
            settle(controller, seconds: 2, head: head)
            try assertNothingSwings(controller, held: "held", sway: 0.002, using: &rng, "held at \(stop) degrees")
        }
    }

    /// L2, V3: one window held exactly in line with another, before it, behind it and level with it.
    func testWindowsExactlyInLineDoNotSwingWhileOneIsHeld() throws {
        var rng = Seeded(state: 42)
        let sizes = [(CGSize(width: 500, height: 500), Float(0.002)), (CGSize(width: 760, height: 900), 0.008), (CGSize(width: 1200, height: 800), 0.002)]
        for heldDistance in [Float(0.8), 1.4, 1.5, 1.6, 2.5] {
            for (size, sway) in sizes {
                let head = self.head()
                let controller = workspace(["held", "other"], head: head)
                place(controller, "other", distance: 1.5, head: head)
                place(controller, "held", size, distance: heldDistance, head: head)
                controller.beginDrag(agentID: "held")
                settle(controller, seconds: 2, head: head)
                try assertNothingSwings(controller, held: "held", sway: sway, using: &rng, "held \(heldDistance) m away, \(size)")
            }
        }
    }

    func testACancelledCarryPutsAPeekingWindowBackInItsOwnPlace() throws {
        let head = self.head()
        let controller = workspace(["a", "b"], head: head)
        controller.setSize(CGSize(width: 1400, height: 1400), for: "a")
        let homeBefore = try home(controller, "b")
        controller.moveWindow(agentID: "a", toLocalPosition: eye(controller, head) + (homeBefore.localPosition - eye(controller, head)) * 0.6, headTransform: head)
        settle(controller, head: head)
        XCTAssertNotNil(controller.peeks["b"])
        XCTAssertTrue(controller.beginCarry(
            agentID: "b", flagSize: CGSize(width: 0.12, height: 0.03), grabOffset: .zero, hand: SIMD3(0.3, 1.2, -0.5)
        ))
        settle(controller, seconds: 0.5, head: head)
        controller.cancelCarry(agentID: "b")
        settle(controller, head: head)
        XCTAssertEqual(controller.takeCarryOutcomes(), [.returned(agentID: "b")])
        XCTAssertEqual(try home(controller, "b").localPosition, homeBefore.localPosition)
    }

    func testRestingWindowsTurnToTheUserAsTheyWalkAndStayWhereTheyAre() throws {
        let controller = workspace(["a", "b", "c"], head: head())
        let before = controller.windows.map(\.localPosition)
        let walked = head(SIMD3(0.6, 1.5, -0.4))
        controller.step(deltaTime: 1.0 / 90, headTransform: walked)
        let eye = self.eye(controller, walked)
        func off(_ id: String) throws -> Float {
            let window = try drawn(controller, id)
            let facing = SpatialTurntableController.orientation(of: window).act(SIMD3(0, 0, 1))
            return acos(min(simd_dot(facing, simd_normalize(eye - window.localPosition)), 1))
        }
        XCTAssertGreaterThan(try off("a"), 0.05, "on a spring")
        settle(controller, head: walked)
        for id in ["a", "b", "c"] { XCTAssertEqual(try off(id), 0, accuracy: 1e-3, id) }
        XCTAssertEqual(controller.windows.map(\.localPosition), before)
    }

    func testTheRotateButtonsTurnOnTheTurntablesSpring() throws {
        let head = self.head(SIMD3(0.5, 1.4, 0.3))
        let controller = workspace(["a", "b"], head: head)
        let start = controller.bearing("a", from: head)
        func turned() -> Float { start - controller.bearing("a", from: head) }
        controller.applyManualTurntableDelta(0.5, headTransform: head)
        XCTAssertEqual(turned(), 0)
        controller.step(deltaTime: 1.0 / 90, headTransform: head)
        XCTAssertGreaterThan(turned(), 0)
        XCTAssertLessThan(turned(), 0.05)
        // Pressed again on the way: both turns arrive.
        controller.applyManualTurntableDelta(0.5, headTransform: head)
        settle(controller, head: head)
        XCTAssertEqual(turned(), 1, accuracy: 1e-3)
        XCTAssertFalse(controller.isTurntableManipulated)
    }

    /// The crowds tried here, of many tried outside these tests. The last two lists are crowds in
    /// which a window swung, or stayed away from its place, before each remembered its scene.
    private let anyCrowds = [0, 1, 2], stoppedCrowds = [2, 55], putBackCrowds = [37, 62]

    /// Crowds of windows of all sizes, near and far, all round and up to straight overhead, some
    /// with one held, and some all at the same distance: the invariants themselves.
    func testInAnyCrowdNothingIsHiddenAndEverythingComesToRest() throws {
        for crowd in anyCrowds {
            var rng = Seeded(state: UInt64(crowd) << 32 | 104)
            let still = self.head()
            let ids = (0..<Int.random(in: 2...8, using: &rng)).map { "w\($0)" }
            let controller = workspace(ids, head: still)
            let distance: Float? = Bool.random(using: &rng) ? .random(in: 1...2, using: &rng) : nil
            let spread = Float.random(in: 5...60, using: &rng), middle = Float.random(in: -90...90, using: &rng)
            for id in ids {
                place(controller, id, CGSize(width: .random(in: 400...1400, using: &rng), height: .random(in: 400...1000, using: &rng)),
                      azimuth: .random(in: -spread...spread, using: &rng),
                      elevation: min(max(middle + .random(in: -20...20, using: &rng), -90), 90),
                      distance: distance ?? .random(in: 0.8...3, using: &rng), head: still)
            }
            let held = Bool.random(using: &rng) ? ids[0] : nil
            if let held { controller.beginDrag(agentID: held) }
            settle(controller, head: still)
            let name = "crowd \(crowd), \(ids.count) windows about \(middle) degrees up, \(held == nil ? "none" : "one") held, \(distance == nil ? "near and far" : "all at one distance")"
            let shown = showing(controller, head: still)
            for id in ids where id != held {
                XCTAssertGreaterThan(shown[id]!.strips, 0.45, "\(id) is hidden: \(name)")
                // Where it peeks, at least as much of it shows as would at home, unless it made way for the held one.
                guard controller.peeks[id] != nil else { continue }
                let atHome = showing(controller, head: still, homes: [id])
                let blocked = held.map { atHome[$0]!.share < shown[$0]!.share - 1e-3 } ?? false
                if !blocked { XCTAssertGreaterThanOrEqual(shown[id]!.strips, min(atHome[id]!.strips, 1) - 0.05, "\(id) shows less: \(name)") }
            }
            if let held { XCTAssertEqual(shown[held]!.share, 1, accuracy: 2e-3, "the held window is covered: \(name)") }

            try assertNothingSwings(controller, held: held, sway: crowd.isMultiple(of: 2) ? 0.002 : 0.008, using: &rng, name)
        }
    }

    /// L2, V3: a window carried over others, held still just as one of them goes home.
    func testNothingSwingsWhenTheHandStopsAsAWindowGoesHome() throws {
        for crowd in stoppedCrowds {
            var rng = Seeded(state: UInt64(crowd) << 32 | 105)
            let ids = (0..<Int.random(in: 2...6, using: &rng)).map { "w\($0)" }
            let head = self.head()
            let controller = workspace(["held"] + ids, head: head)
            let spread = Float.random(in: 10...45, using: &rng), carried = Float.random(in: 0.8...1.5, using: &rng)
            for id in ids {
                place(controller, id, azimuth: .random(in: -spread...spread, using: &rng), elevation: .random(in: -10...10, using: &rng),
                      distance: .random(in: 1.2...2.1, using: &rng), head: head)
            }
            controller.beginDrag(agentID: "held")
            place(controller, "held", azimuth: -90, distance: carried, head: head)
            settle(controller, head: head)
            var stopped = false
            for step in 1...720 {
                let last = controller.peeks
                place(controller, "held", azimuth: -90 + Float(step) / 4, distance: carried, head: head)
                controller.step(deltaTime: 1.0 / 90, headTransform: head)
                guard last.contains(where: { $0.value.angle > 0.03 && controller.peeks[$0.key] == nil }) else { continue }
                stopped = true
                let sway: Float = crowd.isMultiple(of: 2) ? 0.002 : 0.008
                try assertNothingSwings(controller, held: "held", sway: sway, using: &rng, "crowd \(crowd), stopped at step \(step)")
                break
            }
            XCTAssertTrue(stopped, "no window went home in crowd \(crowd)")
        }
    }

    /// V3: a window carried across the others and put back exactly where it was leaves each window
    /// that was in its own place there.
    func testADragThatEndsWhereItBeganSendsEveryWindowHome() throws {
        for crowd in putBackCrowds {
            var rng = Seeded(state: UInt64(crowd) << 32 | 106)
            let ids = (0..<Int.random(in: 3...8, using: &rng)).map { "w\($0)" }
            let head = self.head()
            let controller = workspace(ids, head: head)
            let spread = crowd.isMultiple(of: 2) ? Float.random(in: 50...90, using: &rng) : .random(in: 15...35, using: &rng)
            for id in ids {
                place(controller, id, azimuth: .random(in: -spread...spread, using: &rng), elevation: .random(in: -12...12, using: &rng),
                      distance: .random(in: 1.1...2.3, using: &rng), head: head)
            }
            settle(controller, head: head)
            let home = Set(ids).subtracting(controller.peeks.keys)
            guard let dragged = ids.first(where: home.contains) else { continue }
            let eye = self.eye(controller, head), start = try self.home(controller, dragged).localPosition
            controller.beginDrag(agentID: dragged)
            for frame in 0...450 {
                let turn = simd_quatf(angle: 1.2 * sin(2 * .pi * Float(frame) / 450), axis: SIMD3(0, 1, 0))
                controller.moveWindow(agentID: dragged, toLocalPosition: eye + turn.act(start - eye), headTransform: head)
                controller.step(deltaTime: 1.0 / 90, headTransform: head)
            }
            controller.moveWindow(agentID: dragged, toLocalPosition: start, headTransform: head)
            controller.endHandMoves()
            settle(controller, head: head)
            XCTAssertEqual(home.intersection(controller.peeks.keys), [], "not back home: crowd \(crowd), \(ids.count) windows within \(spread) degrees")
        }
    }

    func testGrabbingAPeekingWindowMakesWhereItPeeksItsOwnPlace() throws {
        let head = self.head()
        let controller = workspace(["a", "b"], head: head)
        try dragInFront(controller, of: "b", by: "a", head: head)
        settle(controller, head: head)
        controller.endHandMoves()
        let peeked = try drawn(controller, "b").localPosition
        XCTAssertNotEqual(peeked, try home(controller, "b").localPosition)
        controller.beginDrag(agentID: "b")
        XCTAssertEqual(simd_distance(try home(controller, "b").localPosition, peeked), 0, accuracy: 1e-5)
        controller.endHandMoves()
        // a is taken away: b stays where it was grabbed.
        drag(controller, "a", to: SIMD3(1.5, 1.4, 0.5), head: head)
        controller.endHandMoves()
        settle(controller, head: head)
        XCTAssertEqual(simd_distance(try drawn(controller, "b").localPosition, peeked), 0, accuracy: 1e-4)
    }

    // MARK: - A New Window

    func testANewWindowPopsInAndOnlyTheWindowsItCoversMoveAside() throws {
        let head = self.head()
        let controller = workspace(["a", "b", "c"], head: head)
        let eye = self.eye(controller, head)
        for id in ["a", "b", "c"] {
            XCTAssertEqual(controller.drawnOpacity(id), 1, "already open when the visit began: no pop")
        }
        let before = try ["a", "b", "c"].reduce(into: [String: SpatialChatWindow]()) { $0[$1] = try home(controller, $1) }
        controller.syncOpenWindows(agentIDs: ["a", "b", "c", "new"], headTransform: head)
        // It opens right in front, over the window straight ahead.
        XCTAssertEqual(controller.drawnOpacity("new"), 0)
        XCTAssertEqual(controller.drawnScale("new"), SpatialTurntableController.popInStartScale, accuracy: 1e-5)
        controller.step(deltaTime: 1.0 / 90, headTransform: head)
        XCTAssertTrue(controller.takeLayoutChange(), "moved windows are saved")
        settle(controller, head: head)
        XCTAssertEqual(controller.drawnOpacity("new"), 1)
        XCTAssertEqual(controller.drawnScale("new"), 1)

        let new = seen(controller, try home(controller, "new"))
        // Windows moved aside, by the new window or by one it moved: nothing else moves.
        let movedQuads = try ["a", "b", "c"].filter {
            simd_distance(try home(controller, $0).localPosition, before[$0]!.localPosition) > 1e-4
        }.reduce(into: [String: WindowQuad]()) { $0[$1] = seen(controller, try home(controller, $1)) }
        XCTAssertLessThan(movedQuads.count, 3, "a window out of the way stays put")
        for id in ["a", "b", "c"] {
            let now = try home(controller, id)
            XCTAssertFalse(SpatialTurntableController.overlap(seen(controller, now), new, from: eye), "\(id) is clear of the new window")
            let old = seen(controller, before[id]!)
            let wasInTheWay = ([new] + movedQuads.filter { $0.key != id }.map(\.value)).contains {
                SpatialTurntableController.overlap(old, $0, from: eye)
            }
            XCTAssertEqual(movedQuads[id] != nil, wasInTheWay, "\(id) moves only if it was in the way")
            // Same distance and height around the user, still facing them.
            XCTAssertEqual(simd_distance(now.localPosition, eye), simd_distance(before[id]!.localPosition, eye), accuracy: 1e-3)
        }
        // No new overlaps among the others.
        for (x, y) in [("a", "b"), ("a", "c"), ("b", "c")] {
            XCTAssertFalse(SpatialTurntableController.overlap(
                seen(controller, try home(controller, x)), seen(controller, try home(controller, y)), from: eye
            ), "\(x) and \(y)")
        }
    }

    func testWithNoRoomAroundTheUserTheTurntableGrowsOutward() throws {
        let head = self.head()
        // Enough wide windows around the user that nothing can turn aside far enough.
        let ids = (0..<9).map { "w\($0)" }
        let controller = workspace(ids, head: head, scaling: false)
        let eye = self.eye(controller, head)
        for (index, id) in ids.enumerated() {
            controller.setSize(CGSize(width: 1500, height: 760), for: id)
            let azimuth = Float(index) * 2 * .pi / Float(ids.count)
            controller.moveWindow(agentID: id, toLocalPosition: eye + 1.55 * SIMD3(sin(azimuth), 0, -cos(azimuth)), headTransform: head)
        }
        settle(controller, seconds: 1, head: head)
        controller.syncOpenWindows(agentIDs: ids + ["new"], headTransform: head)
        controller.setSize(CGSize(width: 1500, height: 760), for: "new")
        settle(controller, head: head)
        XCTAssertEqual(simd_distance(try home(controller, "new").localPosition, eye), SpatialTurntableController.defaultArcRadius, accuracy: 1e-4,
                       "the new window stays where it opened")
        for id in ids {
            XCTAssertGreaterThan(simd_distance(try home(controller, id).localPosition, eye), 1.6, "\(id) moved out to make room")
        }
    }

    // MARK: - Turntable About the Head

    func testAFistTurnGoesWithTheHeadAndTurnsAboutIt() throws {
        let start = self.head()
        let controller = workspace(["a", "b", "c"], head: start)
        controller.beginTwoHandGrab(headTransform: start)
        let before = try ["a", "b", "c"].reduce(into: [String: SIMD3<Float>]()) { $0[$1] = controller.worldPosition(for: try home(controller, $1)) }

        // Walking while the fists hold: everything comes along.
        let walked = self.head(SIMD3(0.6, 1.4, -0.3))
        controller.updateTwoHandGrab(rotation: 0, separationScale: 1, headTransform: walked)
        settle(controller, head: walked)
        for id in ["a", "b", "c"] {
            XCTAssertEqual(simd_distance(controller.worldPosition(for: try home(controller, id)), before[id]! + SIMD3(0.6, 0, -0.3)), 0, accuracy: 1e-3)
        }

        // Turning the fists now turns everything about where the head is now.
        controller.updateTwoHandGrab(rotation: 0.7, separationScale: 1, headTransform: walked)
        settle(controller, head: walked)
        let pivot = SIMD3<Float>(0.6, 0, -0.3)
        let turn = simd_quatf(angle: 0.7, axis: SIMD3(0, 1, 0))
        for id in ["a", "b", "c"] {
            let position = controller.worldPosition(for: try home(controller, id))
            XCTAssertEqual(simd_distance(position, pivot + turn.act(before[id]! + SIMD3(0.6, 0, -0.3) - pivot)), 0, accuracy: 1e-3)
            // Every window faces the user's eyes where they are now.
            let window = try home(controller, id)
            let facing = SpatialTurntableController.orientation(of: window)
            let toEye = simd_normalize(SpatialTurntableController.eyePoint(from: walked) - position)
            XCTAssertGreaterThan(simd_dot(facing.act(SIMD3(0, 0, 1)), toEye), 0.999, "\(id) faces the user")
        }
        controller.endTwoHandGrab()
    }

    // MARK: - Momentum

    /// Moves the fists for half a second at a steady pace and lets go: `pull` is the rate of the
    /// spread's logarithm, `lift` meters, both per second.
    private func flick(
        _ controller: SpatialTurntableController, pull: Float = 0, lift: Float = 0, frames: Int = 45, head: simd_float4x4
    ) {
        controller.beginTwoHandGrab(headTransform: head)
        for frame in 1...frames {
            let time = Float(frame) / 90
            controller.updateTwoHandGrab(rotation: 0, separationScale: exp(pull * time), lift: lift * time, headTransform: head)
            controller.step(deltaTime: 1.0 / 90, headTransform: head)
        }
        controller.endTwoHandGrab()
    }

    func testAFastReleaseKeepsScalingThenSettles() throws {
        let head = self.head()
        for pull: Float in [1.2, -1.2] {
            let controller = workspace(["a", "b"], head: head)
            let eye = self.eye(controller, head)
            flick(controller, pull: pull, head: head)
            let released = simd_distance(try home(controller, "a").localPosition, eye)
            XCTAssertEqual(controller.pushCoast, pull, accuracy: 0.1, "it goes on at the speed it was let go at")
            var previous = released
            for _ in 0..<20 {
                controller.step(deltaTime: 1.0 / 90, headTransform: head)
                let now = simd_distance(try home(controller, "a").localPosition, eye)
                XCTAssertGreaterThan((now - previous) * pull, 0, "still scaling the same way")
                previous = now
            }
            settle(controller, head: head)
            XCTAssertFalse(controller.isTurntableManipulated, "it comes to rest")
            let rest = simd_distance(try home(controller, "a").localPosition, eye)
            // About half a second's worth of its release speed, as a turn coasts.
            XCTAssertEqual(log(rest / released), pull / SpatialTurntableController.coastDecelerationPerSecond, accuracy: 0.05)
            settle(controller, seconds: 1, head: head)
            XCTAssertEqual(simd_distance(try home(controller, "a").localPosition, eye), rest)
            XCTAssertEqual(controller.bearing("a", from: head), 0, accuracy: 1e-5, "it only scales")
        }
    }

    func testAHardPullCoastsNoNearerThanTheHeadAllows() throws {
        let head = self.head()
        let controller = workspace(["a"], head: head)
        flick(controller, pull: -6, head: head)
        settle(controller, head: head)
        XCTAssertEqual(simd_distance(try home(controller, "a").localPosition, level(controller, head)),
                       SpatialTurntableController.headClearance, accuracy: 1e-3)
    }

    func testRaisingTheFistsLiftsEverythingAndTheRowComesToRestBelowTheEyes() throws {
        let head = self.head()
        let controller = workspace(["a", "b", "c"], head: head), eye = self.eye(controller, head)
        // Never placed before, the windows start at the level.
        XCTAssertEqual(try home(controller, "a").localPosition.y, eye.y - 0.15, accuracy: 1e-5)
        // At the eyes' own height, where earlier builds left them, they stay until the fists move them.
        for id in ["a", "b", "c"] {
            controller.moveWindow(agentID: id, toLocalPosition: try home(controller, id).localPosition + SIMD3(0, 0.15, 0), headTransform: head)
        }
        let before = try ["a", "b", "c"].map { try home(controller, $0).localPosition }
        settle(controller, seconds: 1, head: head)
        XCTAssertEqual(try ["a", "b", "c"].map { try home(controller, $0).localPosition }, before)

        // Held: everything settles as far up as the fists went, and moves nowhere else.
        controller.beginTwoHandGrab(headTransform: head)
        controller.updateTwoHandGrab(rotation: 0, separationScale: 1, lift: 0.3, headTransform: head)
        controller.step(deltaTime: 1.0 / 90, headTransform: head)
        XCTAssertLessThan(try home(controller, "a").localPosition.y - before[0].y, 0.05, "on a spring")
        settle(controller, head: head)
        for (id, start) in zip(["a", "b", "c"], before) {
            XCTAssertEqual(simd_distance(try home(controller, id).localPosition, start + SIMD3(0, 0.3, 0)), 0, accuracy: 1e-3)
        }
        // Let go, the only row springs back, to a little below the eyes.
        controller.endTwoHandGrab()
        controller.step(deltaTime: 1.0 / 90, headTransform: head)
        XCTAssertEqual(try home(controller, "a").localPosition.y - before[0].y, 0.3, accuracy: 0.01, "no jump")
        settle(controller, head: head)
        for (id, start) in zip(["a", "b", "c"], before) {
            XCTAssertEqual(simd_distance(try home(controller, id).localPosition, start - SIMD3(0, 0.15, 0)), 0, accuracy: 1e-3)
        }
        XCTAssertFalse(controller.isTurntableManipulated)
    }

    /// Let go at a speed, the rows go by like the Price Is Right wheel: too slow to push one past, it
    /// falls back; faster, one or several go by; and at the last one they bounce.
    func testAFlickPushesAsManyRowsPastAsItsSpeedCarriesIt() throws {
        for (speed, passed) in [(Float(0), 0), (0.4, 0), (0.9, 1), (1.5, 2), (4, 3), (-0.4, 0), (-2, 0)] {
            let head = self.head(), ids = ["top", "topToo", "second", "third", "bottom"]
            let heights: [Float] = [0.05, -0.05, -0.7, -1.4, -2.1]
            let controller = workspace(ids, head: head), eye = self.eye(controller, head), level = self.level(controller, head)
            for (index, id) in ids.enumerated() {
                let place = SpatialTurntableController.arcPosition(azimuth: Float(index), radius: 1.55, height: heights[index])
                controller.moveWindow(agentID: id, toLocalPosition: level + place, headTransform: head)
            }
            // Dropping windows moves nothing.
            settle(controller, seconds: 1, head: head)
            XCTAssertEqual(try home(controller, "top").localPosition.y, level.y + 0.05, accuracy: 1e-5)

            // Tight on the fists, so the rows go at their speed after a short flick.
            controller.grabSpringStiffness = 80
            flick(controller, lift: speed, frames: 12, head: head)
            var last = try home(controller, "top").localPosition.y, highest = last
            let moved = last - level.y - 0.05
            for frame in 0..<(6 * 90) {
                controller.step(deltaTime: 1.0 / 90, headTransform: head)
                let now = try home(controller, "top").localPosition.y
                if frame == 0 { XCTAssertEqual((now - last) * 90, speed, accuracy: 0.1 + 0.2 * abs(speed), "goes on as it was going") }
                (last, highest) = (now, max(highest, now))
            }
            XCTAssertFalse(controller.isTurntableManipulated, "at rest")
            print("\(speed) m/s after \(moved) m: \(last - level.y - 0.05) m up, \(highest - level.y - 0.05) at most")
            if speed == 0.4 { XCTAssertGreaterThan(highest - last, 0.1, "it did not go on and fall back") }
            // The whole row is at the level, its windows as far apart as they were.
            for (id, height) in zip(ids, heights) {
                XCTAssertEqual(try home(controller, id).localPosition.y, level.y + height + 0.7 * Float(passed), accuracy: 1e-3, "\(speed): \(id)")
            }
            let row = try XCTUnwrap(controller.currentRow(eye: eye))
            XCTAssertEqual(row.height, level.y, accuracy: 1e-3)
        }
    }

    /// The speed it takes to push one row past goes with the force set in Settings. However light it is,
    /// a gentler pull falls back, and however firm, a hard one passes several.
    func testTheForceSetsTheSpeedItTakesToPassARow() throws {
        let force = ImmersiveRowSetting.force
        for pull in [force.range.lowerBound, force.defaultValue, force.range.upperBound] {
            func passed(_ speed: Float) throws -> Int {
                var paging = try XCTUnwrap(RowPaging(rows: (0..<30).map { 0.7 * Float($0) }, velocity: -speed, pull: pull))
                return Int((-paging.finish() / 0.7).rounded())
            }
            for (speed, rows) in [(Float(0.4), 0), (0.48, 0), (0.54, 1), (0.8, 1), (0.95, 2), (2, 4)] {
                XCTAssertGreaterThanOrEqual(try passed(speed * pull), min(rows, 3), "\(speed) of \(pull)")
                if rows < 3 { XCTAssertEqual(try passed(speed * pull), rows, "\(speed) of \(pull)") }
            }
        }
    }

    /// The level is live: the row at it, or on its way to it, goes with the slider on a spring and stays
    /// the current one, and the other rows go along.
    func testTheRowsGoWithTheHeightSlider() throws {
        let head = self.head(), ids = ["low", "middle", "middleToo", "top"], heights: [Float] = [-0.7, 0.04, -0.04, 0.7]
        func rows() -> SpatialTurntableController {
            let controller = workspace(ids, head: head), level = self.level(controller, head)
            for (index, id) in ids.enumerated() {
                controller.moveWindow(
                    agentID: id, toLocalPosition: level + SpatialTurntableController.arcPosition(azimuth: Float(index), radius: 1.55, height: heights[index]), headTransform: head
                )
            }
            return controller
        }
        func assertRest(_ controller: SpatialTurntableController, _ row: Int, _ name: String) throws {
            settle(controller, seconds: 6, head: head)
            XCTAssertFalse(controller.isTurntableManipulated, name)
            for (index, id) in ids.enumerated() {
                XCTAssertEqual(try home(controller, id).localPosition.y, level(controller, head).y + heights[index] - 0.7 * Float(row), accuracy: 1e-3, "\(name): \(id)")
            }
        }
        func lowest() -> Float { ImmersiveRowSetting.height.range.lowerBound }
        func highest() -> Float { ImmersiveRowSetting.height.range.upperBound }

        // All the way up and down the slider, as a hand drags it.
        var controller = rows()
        for (from, to) in [(controller.rowLevel, lowest()), (lowest(), highest())] {
            var last = try home(controller, "middle").localPosition.y
            for frame in 1...60 {
                controller.setRowLevel(from + (to - from) * Float(frame) / 60)
                controller.step(deltaTime: 1.0 / 90, headTransform: head)
                let now = try home(controller, "middle").localPosition.y
                XCTAssertLessThan(abs(now - last), 0.03, "it jumped")
                last = now
            }
            XCTAssertEqual(last, level(controller, head).y + 0.04, accuracy: 0.35, "it is not live")
            try assertRest(controller, 0, "slid to \(to)")
        }

        // Still gliding: the row it was going to is the one that comes to the new level.
        for speed: Float in [0.3, -0.9] {
            controller = rows()
            controller.grabSpringStiffness = 80
            flick(controller, lift: speed, frames: 12, head: head)
            controller.setRowLevel(lowest())
            try assertRest(controller, speed < -0.5 ? 1 : 0, "slid while gliding at \(speed)")
        }

        // An indicator tapped meanwhile: its row goes on to the new level.
        controller = rows()
        controller.focusWindow(agentID: "top", headTransform: head)
        settle(controller, seconds: 0.1, head: head)
        controller.setRowLevel(0.05)
        try assertRest(controller, 1, "slid during a swing")

        // Held by the fists: nothing moves until they let go.
        controller = rows()
        controller.beginTwoHandGrab(headTransform: head)
        settle(controller, seconds: 0.1, head: head)
        controller.setRowLevel(-0.3)
        let held = try home(controller, "middle").localPosition
        settle(controller, seconds: 1, head: head)
        XCTAssertEqual(simd_distance(try home(controller, "middle").localPosition, held), 0, accuracy: 1e-4)
        controller.endTwoHandGrab()
        try assertRest(controller, 0, "slid while held")
    }

    /// Each row turns on its own, and coasts at its own speed. One it passes in front of peeks, and
    /// goes back once it is past.
    func testEachRowTurnsOnItsOwn() throws {
        let head = self.head(), ids = ["a", "b", "up", "upToo"]
        let controller = workspace(ids, head: head), eye = self.eye(controller, head)
        func put(_ id: String, _ azimuth: Float, _ height: Float, _ radius: Float = 1.55) {
            controller.moveWindow(agentID: id, toLocalPosition: eye + SpatialTurntableController.arcPosition(azimuth: azimuth, radius: radius, height: height), headTransform: head)
        }
        // The upper row hangs low enough behind the other that a window of it can all but hide one.
        put("a", 0, 0, 1); put("b", 2, 0, 1); put("up", -0.9, 0.6, 2.5); put("upToo", 2.6, 0.65, 2.5)
        controller.setSize(CGSize(width: 900, height: 1300), for: "a")
        settle(controller, seconds: 1, head: head)
        XCTAssertEqual(controller.rows().map(\.agentIDs), [["a", "b"], ["up", "upToo"]])
        let before = Dictionary(uniqueKeysWithValues: ids.map { ($0, controller.bearing($0, from: head)) })
        func turned(_ id: String) -> Float { SpatialTurntableController.shortestAngleDelta(from: controller.bearing(id, from: head), to: before[id]!) }

        // The fists turn the row at the level past one in the other.
        controller.beginTwoHandGrab(headTransform: head)
        var peeked = false
        for frame in 1...180 {
            controller.updateTwoHandGrab(rotation: 1.8 * Float(frame) / 180, separationScale: 1, headTransform: head)
            controller.step(deltaTime: 1.0 / 90, headTransform: head)
            peeked = peeked || controller.peeks["up"] != nil
        }
        settle(controller, seconds: 2, head: head)
        controller.endTwoHandGrab()
        settle(controller, head: head)
        XCTAssertEqual(turned("a"), 1.8, accuracy: 1e-3)
        XCTAssertEqual(turned("b"), 1.8, accuracy: 1e-3)
        XCTAssertEqual(turned("up"), 0, accuracy: 1e-5)
        XCTAssertEqual(turned("upToo"), 0, accuracy: 1e-5)
        XCTAssertTrue(peeked, "V1: nothing made way for the row going by")
        XCTAssertTrue(controller.peeks.isEmpty)
        XCTAssertEqual(try drawn(controller, "up"), try home(controller, "up"), "V3")

        // A window taken from a row still coasting stays where it is put, then turns with its new row.
        controller.beginTwoHandGrab(headTransform: head)
        for frame in 1...30 {
            controller.updateTwoHandGrab(rotation: -2 * Float(frame) / 90, separationScale: 1, headTransform: head)
            controller.step(deltaTime: 1.0 / 90, headTransform: head)
        }
        controller.endTwoHandGrab()
        controller.step(deltaTime: 1.0 / 90, headTransform: head)
        XCTAssertNotEqual(controller.coastAngularVelocity, 0)
        let coasting = turned("a")
        controller.beginDrag(agentID: "b")
        let place = eye + SpatialTurntableController.arcPosition(azimuth: -2, radius: 1.8, height: 0.6)
        controller.moveWindow(agentID: "b", toLocalPosition: place, headTransform: head)
        controller.endHandMoves()
        settle(controller, seconds: 5, head: head)
        XCTAssertLessThan(turned("a"), coasting - 0.2, "the rest of the row coasts on")
        XCTAssertEqual(try home(controller, "b").localPosition, place)
        XCTAssertEqual(controller.rows().map(\.agentIDs), [["a"], ["b", "up", "upToo"]])

        // An indicator of the other row: that row comes to the level, and only it turns.
        let a = controller.bearing("a", from: head)
        controller.focusWindow(agentID: "up", headTransform: head)
        settle(controller, head: head)
        XCTAssertEqual(controller.bearing("up", from: head), 0, accuracy: 1e-3)
        XCTAssertEqual(controller.bearing("a", from: head), a, accuracy: 1e-5)
        XCTAssertEqual(try XCTUnwrap(controller.currentRow(eye: eye)).height, level(controller, head).y, accuracy: 1e-3)
        XCTAssertEqual(try XCTUnwrap(controller.currentRow(eye: eye)).agentIDs, ["b", "up", "upToo"])
    }

    /// Two fists turn the row the head points at as they close, for as long as they hold and as it coasts,
    /// whichever row is at the level. Up and down, and the rotate buttons, go by the row at the level.
    func testTwoFistsTurnTheRowTheHeadPointsAt() throws {
        func looking(_ tilt: Float, yaw: Float = 0) -> simd_float4x4 {
            var matrix = simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: tilt, axis: SIMD3(1, 0, 0)))
            matrix.columns.3 = SIMD4(0, 1.4, 0, 1)
            return matrix
        }
        // Up at the top row, also facing away from its windows, a little up, level, and down.
        for (tilt, yaw, turning) in [(Float(0.4), Float(0), "top"), (0.4, 2, "top"), (0.1, 0, "middle"), (0, 0, "middle"), (-0.5, 0, "low")] {
            let head = looking(tilt, yaw: yaw), ids = ["top", "topToo", "middle", "middleToo", "low", "lowToo"]
            let controller = workspace(ids, head: head), level = self.level(controller, head)
            for (index, id) in ids.enumerated() {
                let place = SpatialTurntableController.arcPosition(azimuth: Float(index % 2) * 0.8 - 0.4, radius: 1.55, height: 0.7 * Float(1 - index / 2))
                controller.moveWindow(agentID: id, toLocalPosition: level + place, headTransform: head)
            }
            let before = Dictionary(uniqueKeysWithValues: ids.map { ($0, controller.bearing($0, from: head)) })
            func turned(_ id: String) -> Float { SpatialTurntableController.shortestAngleDelta(from: controller.bearing(id, from: head), to: before[id]!) }
            // The head tips the other way once the fists hold, and they lift a little too.
            controller.beginTwoHandGrab(headTransform: head)
            let away = looking(-tilt, yaw: yaw)
            for frame in 1...45 {
                controller.updateTwoHandGrab(rotation: Float(frame) / 45, separationScale: 1, lift: 0.1 * Float(frame) / 45, headTransform: away)
                controller.step(deltaTime: 1.0 / 90, headTransform: away)
            }
            let held = turned(turning)
            XCTAssertGreaterThan(held, 0.5)
            controller.endTwoHandGrab()
            settle(controller, seconds: 6, head: away)
            XCTAssertFalse(controller.isTurntableManipulated)
            XCTAssertGreaterThan(turned(turning), held + 0.4, "\(turning) did not coast on")
            for id in ids {
                XCTAssertEqual(turned(id), id.hasPrefix(turning) ? turned(turning) : 0, accuracy: 1e-3, "\(id), looking \(tilt) up")
                XCTAssertEqual(try home(controller, id).localPosition.y, level.y + 0.7 * Float(1 - ids.firstIndex(of: id)! / 2), accuracy: 1e-3, id)
            }
            // The rotate buttons turn the row at the level, wherever the user looks.
            let middle = turned("middle"), top = turned("top")
            controller.applyManualTurntableDelta(0.3, headTransform: head)
            settle(controller, head: head)
            XCTAssertEqual(turned("middle"), middle + 0.3, accuracy: 1e-3)
            XCTAssertEqual(turned("top"), top, accuracy: 1e-3)
        }
    }

    func testTheClosestWindowOnTheHeadRayChoosesTheRow() {
        let straight = head(), ids = ["near", "left", "right", "far"]
        let controller = workspace(ids, head: straight), eye = controller.localEyePoint(from: straight)
        for (id, offset) in [
            ("near", SIMD3<Float>(0, 0.24, -0.8)),
            ("left", SIMD3(-2.8, 0.24, 0)),
            ("right", SIMD3(2.8, 0.24, 0)),
            ("far", SIMD3(0, 0.96, -3.2)),
        ] {
            controller.moveWindow(agentID: id, toLocalPosition: eye + offset, headTransform: straight)
        }
        XCTAssertEqual(controller.rows().map(\.agentIDs), [["near", "left", "right"], ["far"]])
        let pitch = simd_quatf(angle: atan(Float(0.3)), axis: SIMD3(1, 0, 0))
        var looking = simd_float4x4(pitch)
        looking.columns.3 = straight.columns.3
        XCTAssertEqual(controller.rowLookedAt(from: looking)?.agentIDs, ["near", "left", "right"])
        // Looking away at the same tilt misses both panels and keeps the tilt-based choice.
        looking = simd_float4x4(simd_quatf(angle: .pi, axis: SIMD3(0, 1, 0)) * pitch)
        looking.columns.3 = straight.columns.3
        XCTAssertEqual(controller.rowLookedAt(from: looking)?.agentIDs, ["far"])
    }

    /// Pushed out, the row keeps its windows, since every height stays as it was: the fists turn that
    /// row, and it coasts on together once they let go.
    func testTheSameWindowsTurnAndCoastWithTheirRowPushedOut() {
        let head = head(), ids = ["first", "second", "other"]
        let controller = workspace(ids, head: head), eye = controller.localEyePoint(from: head)
        let level = controller.levelPoint(around: eye)
        for (id, offset) in [
            ("first", SIMD3<Float>(0, 0, -1.55)),
            ("second", SIMD3(1.55, 0.32, 0)),
            ("other", SIMD3(-1.55, 0.9, 0)),
        ] {
            controller.moveWindow(agentID: id, toLocalPosition: level + offset, headTransform: head)
        }
        let before = ids.map { controller.bearing($0, from: head) }
        func turns() -> [Float] {
            zip(ids, before).map { id, bearing in
                SpatialTurntableController.shortestAngleDelta(from: controller.bearing(id, from: head), to: bearing)
            }
        }
        XCTAssertEqual(controller.rowLookedAt(from: head)?.agentIDs, ["first", "second"])
        controller.beginTwoHandGrab(headTransform: head)
        controller.updateTwoHandGrab(rotation: 0, separationScale: 3, headTransform: head)
        settle(controller, seconds: 1, head: head)
        XCTAssertEqual(controller.rows().map(\.agentIDs), [["first", "second"], ["other"]])
        for frame in 1...45 {
            controller.updateTwoHandGrab(rotation: Float(frame) / 45, separationScale: 3, headTransform: head)
            controller.step(deltaTime: 1.0 / 90, headTransform: head)
        }
        let held = turns()
        XCTAssertGreaterThan(held[0], 0.5)
        XCTAssertEqual(held[1], held[0], accuracy: 1e-3)
        controller.endTwoHandGrab()
        settle(controller, seconds: 6, head: head)
        let coasted = turns()
        XCTAssertGreaterThan(coasted[0], held[0] + 0.4)
        XCTAssertEqual(coasted[1], coasted[0], accuracy: 1e-3)
        XCTAssertEqual(coasted[2], 0, accuracy: 1e-3)
    }

    /// Between two rows the nearer one turns, with nothing near where the head points still the nearest,
    /// and a row of one window like any other. Another row's coast stops as the fists close.
    func testTheNearestRowToTheHeadsDirectionTurnsWhereverItPoints() throws {
        func looking(_ tilt: Float) -> simd_float4x4 {
            var matrix = simd_float4x4(simd_quatf(angle: tilt, axis: SIMD3(1, 0, 0)))
            matrix.columns.3 = SIMD4(0, 1.4, 0, 1)
            return matrix
        }
        let level = looking(0), ids = ["one", "middle", "middleToo"]
        let controller = workspace(ids, head: level), center = self.level(controller, level)
        for (id, azimuth, height) in [("one", Float(2), Float(0.7)), ("middle", -0.4, 0), ("middleToo", 0.4, 0)] {
            controller.moveWindow(agentID: id, toLocalPosition: center + SpatialTurntableController.arcPosition(azimuth: azimuth, radius: 1.55, height: height), headTransform: level)
        }
        // Halfway between them, as seen from the eyes, is about 7° up.
        let halfway = (atan2(Float(0.55), 1.55) + atan2(Float(-0.15), 1.55)) / 2
        for (tilt, row) in [(halfway + 0.01, ["one"]), (halfway - 0.01, ["middle", "middleToo"]), (1.5, ["one"]), (-1.5, ["middle", "middleToo"])] {
            let head = looking(tilt)
            // Both rows first, one after the other, so that the last still coasts as the fists close.
            for other in [looking(0.35), level] {
                controller.beginTwoHandGrab(headTransform: other)
                for frame in 1...20 {
                    controller.updateTwoHandGrab(rotation: -Float(frame) / 45, separationScale: 1, headTransform: other)
                    controller.step(deltaTime: 1.0 / 90, headTransform: other)
                }
                controller.endTwoHandGrab()
                controller.step(deltaTime: 1.0 / 90, headTransform: other)
            }
            XCTAssertNotEqual(controller.coastAngularVelocity, 0)
            let before = Dictionary(uniqueKeysWithValues: ids.map { ($0, controller.bearing($0, from: head)) })
            controller.beginTwoHandGrab(headTransform: head)
            // The head goes on moving as they close.
            for frame in 1...90 {
                let moving = looking(tilt - 0.6 * Float(frame) / 90)
                controller.updateTwoHandGrab(rotation: 0.5, separationScale: 1, headTransform: moving)
                controller.step(deltaTime: 1.0 / 90, headTransform: moving)
            }
            settle(controller, head: head)
            controller.endTwoHandGrab()
            settle(controller, head: head)
            for id in ids {
                let turned = SpatialTurntableController.shortestAngleDelta(from: controller.bearing(id, from: head), to: before[id]!)
                XCTAssertEqual(turned, row.contains(id) ? 0.5 : 0, accuracy: 1e-3, "\(id), looking \(tilt) up")
            }
        }
    }

    func testTheGestureLiftsAThirdFartherThanBothFistsRise() {
        func fist(_ at: SIMD3<Float>) -> HandJointSample {
            let knuckle = at + SIMD3(0, 0, -0.05)
            return HandJointSample(
                wrist: at + SIMD3(0, 0, 0.05), palmCenter: at,
                indexKnuckle: knuckle, indexTip: at, middleKnuckle: knuckle, middleTip: at,
                ringKnuckle: knuckle, ringTip: at, littleKnuckle: knuckle, littleTip: at
            )
        }
        var gesture = TwoHandTurntableGesture()
        _ = gesture.update(TwoHandInput(leftHand: fist(SIMD3(-0.2, 1, -0.4)), rightHand: fist(SIMD3(0.2, 1, -0.4))))
        let both = gesture.update(TwoHandInput(leftHand: fist(SIMD3(-0.2, 1.1, -0.4)), rightHand: fist(SIMD3(0.2, 1.1, -0.4))))
        XCTAssertTrue(both.isEngaged)
        XCTAssertEqual(both.lift, 0.1 * 16 / 9, accuracy: 1e-5)
        XCTAssertEqual(both.rotation, 0, accuracy: 1e-5)
        XCTAssertEqual(both.separationScale, 1, accuracy: 1e-5)
    }

    // MARK: - Off-Screen Flags Gathered to a Fist

    /// L2, G1: the flags and the circle round the fist are the model's own, on its springs.
    func testFlagsAndTheCircleSpringRoundTheFistTogether() throws {
        let windows = [("l", Float(-110)), ("r", Float(110))].map { id, degrees in
            let azimuth = degrees * .pi / 180
            var transform = simd_float4x4(simd_quatf(angle: -azimuth, axis: SIMD3(0, 1, 0)))
            transform.columns.3 = SIMD4(1.5 * sin(azimuth), eyeHeight, -1.5 * cos(azimuth), 1)
            return PeripheralWindowInput(
                agentID: id, panel: SpatialPanel(transform: transform, lower: SIMD2(-0.3, -0.3), upper: SIMD2(0.3, 0.3))
            )
        }
        let flags = ["l": SIMD2<Float>(1.6, 0.8) * (.pi / 180), "r": SIMD2<Float>(4.8, 0.8) * (.pi / 180)]
        // Turned and somewhere in the room, so a hand taken in the wrong space would show.
        let head = self.head(SIMD3(0.4, eyeHeight, -0.3), yaw: 0.6)
        var model = ImmersiveIndicatorModel()
        func step(_ frames: Int, palm: SIMD3<Float>?) {
            for _ in 0..<frames {
                model.step(
                    deltaTime: 1.0 / 90, head: head, stiffness: ImmersiveFollowSpring.indicators.defaultStiffness,
                    windows: windows, agentList: nil, flags: flags,
                    fist: palm.map { let point = head * SIMD4($0, 1); return SIMD3(point.x, point.y, point.z) }
                )
            }
        }
        func check(palm: SIMD3<Float>, _ message: String) throws {
            let wanted = PeripheralIndicatorRing.arrange(
                natural: Array(model.targets.values), fist: palm, up: SIMD3(0, 1, 0), flags: flags
            )
            let ring = try XCTUnwrap(model.ring)
            XCTAssertLessThan(simd_distance(ring.center, wanted.ring.center), 1e-3, message)
            XCTAssertEqual(ring.radius, wanted.ring.radius, accuracy: 1e-3, message)
            for target in wanted.targets {
                let item = try XCTUnwrap(model.items[target.agentID])
                XCTAssertLessThan(simd_distance(item.angles, target.angles), 1e-3, "\(target.agentID): \(message)")
                XCTAssertEqual(item.distance, target.distance, accuracy: 1e-3, "\(target.agentID): \(message)")
            }
        }
        step(360, palm: nil)
        XCTAssertFalse(model.isGathering)
        XCTAssertNil(model.ring)
        let palm = SIMD3<Float>(0.06, -0.12, -0.42), moved = palm + SIMD3(-0.1, 0.05, 0)
        step(360, palm: palm)
        XCTAssertTrue(model.isGathering)
        try check(palm: palm, "round the fist")
        let before = try XCTUnwrap(model.ring), flagBefore = try XCTUnwrap(model.items["r"])
        step(1, palm: moved)
        let wentBy = simd_distance(try XCTUnwrap(model.ring).center, before.center)
        XCTAssertGreaterThan(wentBy, 0)
        XCTAssertLessThan(wentBy, 0.01, "the circle springs")
        XCTAssertLessThan(simd_distance(try XCTUnwrap(model.items["r"]).angles, flagBefore.angles), 0.02, "the flags spring")
        step(360, palm: moved)
        try check(palm: moved, "after the fist")
        step(1, palm: nil)
        XCTAssertFalse(model.isGathering)
        XCTAssertNotNil(model.ring, "it fades out where it was")
    }

    // MARK: - Room Among Windows That Already Overlap

    func testOpeningAWindowLeavesWindowsThatAlreadyOverlapEachOtherAlone() throws {
        let head = self.head()
        let controller = workspace(["front", "p", "q"], head: head)
        let eye = self.eye(controller, head)
        // p and q overlap behind the user, on either side of straight behind.
        for (id, azimuth) in [("p", Float.pi - 0.1), ("q", -.pi + 0.1)] {
            controller.moveWindow(agentID: id, toLocalPosition: eye + 1.5 * SIMD3(sin(azimuth), 0, -cos(azimuth)), headTransform: head)
        }
        let before = try (home(controller, "p").localPosition, home(controller, "q").localPosition)
        controller.syncOpenWindows(agentIDs: ["front", "p", "q", "new"], headTransform: head)
        settle(controller, head: head)
        XCTAssertEqual(try home(controller, "p").localPosition, before.0)
        XCTAssertEqual(try home(controller, "q").localPosition, before.1)
        XCTAssertFalse(SpatialTurntableController.overlap(
            seen(controller, try home(controller, "front")),
            seen(controller, try home(controller, "new")), from: eye
        ))
    }

    func testOpeningSettingsOnlyMovesWindowsThatOverlapItsVisibleTabs() throws {
        let head = self.head()
        let settingsID = VisionAppModel.settingsWindowKey
        for height in [Float(0.22), -0.22, 0] {
            let controller = workspace(["neighbor", settingsID], head: head)
            let eye = self.eye(controller, head)
            let settingsSize = CGSize(width: 720, height: 820)
            let strip = VisionSettingsTabStrip.spatialBounds(windowWidth: settingsSize.width)
            let stripCenterX = (strip.lower.x + strip.upper.x) / 2

            controller.windows[1].size = settingsSize
            controller.windows[1].localPosition = eye + SIMD3(0, 0, -1.5)
            controller.windows[1].localYaw = 0
            controller.windows[1].localPitch = 0
            controller.windows[0].size = CGSize(width: 40, height: 40)
            controller.windows[0].localPosition = eye + SIMD3(stripCenterX, height, -1.5) * (1.6 / 1.5)
            controller.windows[0].localYaw = 0
            controller.windows[0].localPitch = 0
            let before = try home(controller, "neighbor").localPosition
            controller.newlyOpenedAgentIDs.insert(settingsID)
            controller.makeRoomForOpenedWindows()

            let after = try home(controller, "neighbor").localPosition
            if height == 0 {
                XCTAssertNotEqual(after, before, "The strip itself needs room")
                XCTAssertEqual(controller.savedCustomPlacements["neighbor"], after)
            } else {
                XCTAssertEqual(after, before, "Empty space beside Settings needs no room")
                XCTAssertNil(controller.savedCustomPlacements["neighbor"])
            }
        }
    }

    func testRoomIsMadeForAWindowOpenedStraightOverhead() throws {
        for tilt in [Float(75), 85, 89, 90, -90] {
            let up = head() * simd_float4x4(simd_quatf(angle: tilt * .pi / 180, axis: SIMD3(1, 0, 0)))
            let controller = workspace(["a"], head: head())
            for id in ["one", "two", "three"] {
                controller.syncOpenWindows(agentIDs: controller.windows.map(\.agentID) + [id], headTransform: up)
                settle(controller, seconds: 2, head: up)
                XCTAssertTrue(controller.peeks.isEmpty, "\(tilt) degrees: \(id) left a window hidden")
                for shown in showing(controller, head: up) {
                    XCTAssertEqual(shown.value.share, 1, accuracy: 1e-3, "\(tilt) degrees, \(id) opened: \(shown.key) is covered")
                }
            }
        }
    }

    func testOpeningAWindowStraightOverheadWithOneAlreadyThereFinishes() throws {
        let up = head() * simd_float4x4(simd_quatf(angle: .pi / 2, axis: SIMD3(1, 0, 0)))
        let controller = workspace(["a"], head: head())
        controller.syncOpenWindows(agentIDs: ["a", "over"], headTransform: up)
        settle(controller, seconds: 1, head: up)
        controller.syncOpenWindows(agentIDs: ["a", "over", "again"], headTransform: up)
        settle(controller, seconds: 1, head: up)
        for window in controller.windows { XCTAssertTrue(simd_length(window.localPosition).isFinite) }
    }

    // MARK: - Rows

    /// The names of the windows of each row, lowest first, of windows of these heights (points) with
    /// their middles this far above the eye, `distance` away all round the user.
    private func rows(_ windows: [(id: String, up: Float, height: CGFloat)], distance: Float = 1.55) -> [String] {
        let eye = SIMD3<Float>(0.3, 1.4, -0.2)
        let placed = windows.enumerated().map { index, window in
            SpatialChatWindow(
                agentID: window.id,
                localPosition: eye + SpatialTurntableController.arcPosition(azimuth: Float(index) * 2, radius: distance, height: window.up),
                localYaw: 0, size: CGSize(width: 680, height: window.height)
            )
        }
        return SpatialTurntableController.rows(of: placed, around: eye).map { $0.agentIDs.sorted().joined() }
    }

    func testRowsAreTheWindowsAtAboutTheSameHeight() {
        XCTAssertEqual(rows([]), [])
        XCTAssertEqual(rows([("a", 0.9, 760)]), ["a"])
        let two: [(String, Float, CGFloat)] = [("a", 0, 760), ("x", 0.7, 760), ("b", 0.15, 760), ("y", 0.6, 760), ("c", -0.1, 780)]
        XCTAssertEqual(rows(two), ["abc", "xy"])
        // Pushed out and pulled in, which leaves every height as it is, the same rows.
        for scale: Float in [0.5, 1.4, 3] {
            XCTAssertEqual(rows(two, distance: 1.55 * scale), ["abc", "xy"], "\(scale)")
        }
        // Stacked edge to edge far away.
        XCTAssertEqual(rows([("a", 0, 760), ("b", 0.6, 760), ("c", 1.2, 760)], distance: 6), ["a", "b", "c"])
        // A flight of stairs is several rows.
        XCTAssertEqual(rows((0..<9).map { (String($0), Float($0) * 0.15, 760) }), ["012", "345", "678"])
        // A tall window beside two rows is in the one it overlaps most, and one beside neither is alone.
        let tall: [(String, Float, CGFloat)] = [("a", 0, 760), ("b", 0.05, 760), ("x", 0.95, 760), ("y", 1, 760)]
        XCTAssertEqual(rows(tall + [("t", 0.45, 1500)]), ["abt", "xy"])
        XCTAssertEqual(rows(tall + [("t", 0.55, 1500)]), ["ab", "txy"])
        XCTAssertEqual(rows(tall + [("t", 2.4, 1500)]), ["ab", "xy", "t"])
    }

    func testShortRowsStaySeparateWithTallWindowsElsewhereAndFocusPicksTheUpperRow() throws {
        let head = head(SIMD3(0, 1.35, 0))
        let turn = Float.pi / 180
        func scene(count: Int, upperHeight: Float) -> SpatialTurntableController {
            let controller = SpatialTurntableController()
            let ids = (0..<count).map(String.init)
            controller.arrangeAroundHead(agentIDs: ids, headTransform: head)
            for (index, id) in ids.enumerated() {
                controller.setSize(CGSize(width: 680, height: index < 2 ? 420 : 760), for: id)
                controller.moveWindow(
                    agentID: id, toLocalPosition: SpatialTurntableController.arcPosition(
                        azimuth: index < 2 ? 15 * turn : Float(index) * 0.9, radius: 1.55,
                        height: index == 0 ? 1.20 : index == 1 ? upperHeight : 2.30
                    ), headTransform: head
                )
            }
            controller.restoreOverlaps([:])
            settle(controller, seconds: 3, head: head)
            return controller
        }

        XCTAssertEqual(scene(count: 2, upperHeight: 1.56).rows().map(\.agentIDs), [Set(["0"]), Set(["1"])])
        XCTAssertEqual(scene(count: 5, upperHeight: 1.48).rows().map(\.agentIDs), [Set(["0", "1"]), Set(["2", "3", "4"])])

        let controller = scene(count: 5, upperHeight: 1.56)
        XCTAssertEqual(controller.rows().map(\.agentIDs), [Set(["0"]), Set(["1"]), Set(["2", "3", "4"])])
        let eye = controller.localEyePoint(from: head)
        XCTAssertEqual(controller.currentRow(eye: eye)?.agentIDs, Set(["0"]))
        XCTAssertEqual(try XCTUnwrap(controller.focusWindow(agentID: "1", headTransform: head)), 15 * turn, accuracy: 0.001)
        settle(controller, seconds: 6, head: head)

        XCTAssertEqual(controller.currentRow(eye: controller.localEyePoint(from: head))?.agentIDs, Set(["1"]))
        let upper = try XCTUnwrap(controller.window(for: "1"))
        XCTAssertEqual(upper.localPosition.y, 1.20, accuracy: 0.002)
        XCTAssertEqual(controller.drawnWindow(upper).localPosition.y, 1.20, accuracy: 0.002)
        XCTAssertEqual(controller.rows().map(\.agentIDs), [Set(["0"]), Set(["1"]), Set(["2", "3", "4"])])
    }

    func testAnOverlappingPanelBridgesTheSpaceBetweenShortNeighbours() {
        XCTAssertEqual(rows([
            ("A", 1.30, 760), ("B", 1.31, 420), ("C", 1.63, 420), ("D", 2.50, 760), ("E", 2.50, 760),
        ]), ["ABC", "DE"])
        // Edge to edge, two rows however far away.
        XCTAssertEqual(rows([("a", 0, 680), ("b", 0.5, 680)], distance: 2.5), ["a", "b"])
    }

    // MARK: - Tile Row

    /// Any windows anywhere, with the turntable turned, pushed out and raised and the user turned and
    /// standing elsewhere: those of the row at eye level end up next to each other in front of the
    /// user, in order, and the others stay. Nothing passes through the user's head on the way.
    func testTileRowPutsTheWindowsAtEyeLevelNextToEachOtherInFront() throws {
        var generator = Seeded(state: 7)
        func random(_ range: ClosedRange<Float>) -> Float { Float.random(in: range, using: &generator) }
        var squeezed = 0
        for (count, radii) in [1, 2, 3, 4, 5, 6, 7, 8, 11, 18].flatMap({ [($0, Float(1.2)...1.8), ($0, 2...4)] }) {
            let name = "\(count) windows \(radii) m away"
            let ids = (0..<count).map { "w\($0)" } + ["high", "low"]
            let controller = workspace(ids, head: self.head())
            let head = self.head(SIMD3(random(-1...1), random(1.1...1.7), random(-1...1)), yaw: random(-3...3))
            controller.turntableOrigin = SIMD3(random(-1...1), 0, random(-1...1))
            let eye = self.eye(controller, head)
            // These saved positions were arranged around the new center.
            controller.layoutEye = eye
            for id in ids {
                let rise: Float = switch id {
                case "high": 1
                case "low": -1
                default: random(-0.12...0.12)
                }
                controller.setSize(CGSize(width: CGFloat(random(400...1400)), height: CGFloat(random(400...1000))), for: id)
                controller.moveWindow(
                    agentID: id,
                    toLocalPosition: eye + SpatialTurntableController.arcPosition(azimuth: random(-3.1...3.1), radius: random(radii), height: rise),
                    headTransform: head
                )
            }
            settle(controller, seconds: 0.5, head: head)
            let ahead = SpatialTurntableController.headForwardAzimuth(from: head)
            /// How far round to the right of where the user faces a point is.
            func aside(_ point: SIMD3<Float>) -> Float {
                SpatialTurntableController.shortestAngleDelta(from: ahead, to: SpatialTurntableController.horizontalAzimuth(of: point - eye))
            }
            func away(_ window: SpatialChatWindow) -> Float { hypot(window.localPosition.x - eye.x, window.localPosition.z - eye.z) }
            func row() -> [SpatialChatWindow] {
                controller.windows.filter { $0.agentID.hasPrefix("w") }.sorted { aside($0.localPosition) < aside($1.localPosition) }
            }
            let order = row().map(\.agentID), others = [try home(controller, "high"), try home(controller, "low")]
            let distances = row().map { away($0) }
            let height = row().reduce(0) { $0 + $1.localPosition.y } / Float(count)

            controller.tileRow(headTransform: head)
            var nearest = Float.infinity
            for _ in 0..<(2 * 90) {
                controller.step(deltaTime: 1.0 / 90, headTransform: head)
                for id in order { nearest = min(nearest, simd_distance(try drawn(controller, id).localPosition, eye)) }
            }
            XCTAssertGreaterThan(nearest, 0.6 * distances.min()!, "\(name): one passed through the user")
            XCTAssertTrue(controller.takeLayoutChange(), "\(name): not saved")
            XCTAssertEqual([try home(controller, "high"), try home(controller, "low")].map(\.localPosition), others.map(\.localPosition), name)

            let tiled = row()
            XCTAssertEqual(tiled.map(\.agentID), order, name)
            let distance = away(tiled[0])
            var edges: [(left: Float, right: Float)] = []
            for window in tiled {
                let quad = seen(controller, window), middle = aside(quad.center)
                let corners = quad.corners.map { SpatialTurntableController.shortestAngleDelta(from: middle, to: aside($0)) }
                edges.append((middle + corners.min()!, middle + corners.max()!))
                XCTAssertEqual(away(window), distance, accuracy: 0.001, name)
                XCTAssertEqual(window.localPosition.y, height, accuracy: 0.001, name)
                XCTAssertGreaterThan(simd_dot(quad.normal, simd_normalize(eye - quad.center)), 0.9999, "\(name): L5")
            }
            let smallest = SpatialTurntableController.tileRowSmallestGap, full = SpatialTurntableController.tileRowGap
            let gap = count > 1 ? edges[1].left - edges[0].right : full
            for (window, next) in zip(edges, edges.dropFirst()) {
                XCTAssertEqual(next.left - window.right, gap, accuracy: 0.001, name)
            }
            XCTAssertEqual(edges[0].left, -edges[count - 1].right, accuracy: 0.001, "\(name): not centered ahead")
            let middleDistance = (distances.sorted()[(count - 1) / 2] + distances.sorted()[count / 2]) / 2
            if distance > middleDistance + 0.001 {
                // Just far enough to fit at the smallest gap wherever the head turns.
                let circle = try XCTUnwrap(controller.standingRows(tiled).first).circle
                XCTAssertEqual(controller.leastMultiplier(circle, from: 0.5), 1, accuracy: 0.002, "\(name): moved out with room left")
            } else {
                XCTAssertEqual(distance, middleDistance, accuracy: 0.001, name)
            }
            // Different gaps put the panels at different head angles. Check the widest gap
            // with the most in front using the drawn sizes at each alternative's own positions.
            let facing = SpatialTurntableController.arcPosition(azimuth: ahead, radius: distance, height: height - eye.y)
            func frontCount(at alternative: Float, slack: Float) -> Int {
                var widths = edges.map { $0.right - $0.left }
                for _ in 0..<24 {
                    var edge = -(widths.reduce(0, +) + alternative * Float(count - 1)) / 2
                    let next = zip(tiled, widths).map { window, width in
                        let middle = edge + width / 2
                        edge += width + alternative
                        var trial = window
                        trial.localPosition = eye + SpatialTurntableController.arcPosition(
                            azimuth: ahead + middle, radius: distance, height: height - eye.y
                        )
                        SpatialTurntableController.aim(&trial, at: eye)
                        let scale = controller.edgeScaling.scale(ofWindowAt: trial.localPosition, from: eye, facing: facing)
                        let corners = SpatialTurntableController.footprint(of: trial, scale: scale).panel.corners.map {
                            SpatialTurntableController.shortestAngleDelta(from: middle, to: aside($0))
                        }
                        return corners.max()! - corners.min()!
                    }
                    let change = zip(widths, next).map { abs($0 - $1) }.max() ?? 0
                    widths = next
                    if change < 1e-5 { break }
                }
                let width = widths.reduce(0, +)
                if width + alternative * Float(count) > 2 * .pi + 0.001 { return 0 }
                var edge = -(width + alternative * Float(count - 1)) / 2
                return widths.count { width in
                    defer { edge += width + alternative }
                    return edge > -SpatialTurntableController.tileRowFront - slack
                        && edge + width < SpatialTurntableController.tileRowFront + slack
                }
            }
            let actual = edges.count {
                $0.left > -SpatialTurntableController.tileRowFront - 0.001 && $0.right < SpatialTurntableController.tileRowFront + 0.001
            }
            let possible = stride(from: smallest, through: full, by: 0.0005)
            XCTAssertGreaterThanOrEqual(actual, possible.map { frontCount(at: $0, slack: 0) }.max() ?? 0, "\(name): more fit in front")
            for wider in possible where wider > gap + 0.002 {
                XCTAssertLessThan(frontCount(at: wider, slack: -0.001), actual, "\(name): squeezed for nothing")
            }
            squeezed += gap > smallest + 0.002 && gap < full - 0.002 ? 1 : 0

            // Once more changes nothing.
            controller.tileRow(headTransform: head)
            for window in tiled {
                XCTAssertLessThan(simd_distance(try home(controller, window.agentID).localPosition, window.localPosition), 0.001, name)
            }
        }
        XCTAssertGreaterThan(squeezed, 2, "Too few rows were squeezed part of the way")
    }

    /// The gap in rows of like windows: full, squeezed as far as brings two more in front, full where no
    /// squeezing would, and what the full circle leaves.
    func testEdgeMarkersUseTheDominantSectorAndTileOnlyTheAddressedRow() throws {
        func sectors(_ degrees: [Float]) -> [RowCircle.Gap] {
            degrees.map { .init(start: 0, end: $0 * (.pi / 180)) }
        }
        let exactThreshold = [Float.pi / 9, .pi / 4].map { RowCircle.Gap(start: 0, end: $0) }
        XCTAssertNil(RowCircle.openSector(in: exactThreshold))
        XCTAssertNil(RowCircle.openSector(in: sectors([30, 60])))
        XCTAssertEqual(RowCircle.openSector(in: sectors([30, 61])), 1)
        XCTAssertNil(RowCircle.openSector(in: sectors([38, 41, 43, 44, 46, 47])))

        let head = self.head()
        let ids = ["current", "left", "middle", "right"]
        let controller = workspace(ids, head: head, scaling: false)
        place(controller, "current", azimuth: 0, distance: 1.55, head: head)
        for (id, angle) in zip(ids.dropFirst(), [-55, -27, 25] as [Float]) {
            place(controller, id, azimuth: angle, elevation: 23, distance: 1.7, head: head)
        }
        settle(controller, head: head)
        let eye = self.eye(controller, head)
        XCTAssertEqual(controller.currentRow(eye: eye)?.agentIDs, ["current"])
        let edges = controller.rowMarkers().filter { if case .edge = $0 { return true }; return false }
        XCTAssertEqual(Set(edges.map(\.id)), [.edge("left"), .edge("right")])
        let edge = try XCTUnwrap(edges.first { $0.id == .edge("right") })
        let surface = edge.surface
        func ray(_ angle: Float) -> SIMD3<Float> {
            surface.center + SpatialTurntableController.arcPosition(azimuth: angle, radius: surface.radius, height: 0) - eye
        }
        XCTAssertNotNil(surface.hitDistance(from: eye, along: ray((surface.border.start + surface.border.end) / 2)))
        let justOutside = surface.border.end + 0.04 / surface.radius
        XCTAssertNil(surface.hitDistance(from: eye, along: ray(justOutside)))
        XCTAssertNotNil(surface.hitDistance(from: eye, along: ray(justOutside), padding: 0.08))
        let untouched = try home(controller, "current").localPosition
        let previous = try home(controller, "right").localPosition
        controller.tileRow(headTransform: head, windowInRow: edge.id.rowWindow)
        XCTAssertEqual(try home(controller, "current").localPosition, untouched)
        XCTAssertNotEqual(try home(controller, "right").localPosition, previous)
    }

    func testRowMarkerPressCannotCloseAfterGrowthOrConsumeAnotherRow() {
        let pair = WindowPair("a", "b"), marker = SpatialTurntableController.RowMarker.ID.gap(pair)
        var press = RowMarkerPress(marker: marker, began: 0)
        XCTAssertEqual(press.release(at: 0.10, matching: marker), .close(pair))

        press = RowMarkerPress(marker: marker, began: 0)
        XCTAssertNotNil(press.growth(at: 0.30))
        XCTAssertNil(press.release(at: 0.35, matching: marker))
        XCTAssertNil(press.advance(at: 0.6, matching: marker))

        press = RowMarkerPress(marker: marker, began: 0)
        XCTAssertEqual(press.advance(at: 0.50, matching: marker), .tile(marker))
        XCTAssertNil(press.advance(at: 0.6, matching: marker))
        XCTAssertNil(press.release(at: 0.7, matching: marker))

        press = RowMarkerPress(marker: marker, began: 0)
        XCTAssertNil(press.advance(at: 0.21, matching: .edge("other")))
        XCTAssertNil(press.release(at: 0.22, matching: marker))
        let edge = SpatialTurntableController.RowMarker.ID.edge("b")
        press = RowMarkerPress(marker: edge, began: 0)
        XCTAssertEqual(press.release(at: 0.1, matching: edge), .tile(edge))
    }

    func testGapPlansSettleSmallFullCirclesInOneTap() throws {
        func gaps(_ degrees: [Float]) -> [RowCircle.Gap] {
            degrees.map { RowCircle.Gap(start: 0, end: $0 * .pi / 180) }
        }
        for (before, expected) in [([170 as Float, 190], 180 as Float), ([100, 100, 160], 120)] {
            let original = gaps(before)
            let plans = RowCircle.gapPlans(original)
            XCTAssertEqual(plans.count, 1)
            let plan = try XCTUnwrap(plans.first)
            XCTAssertNil(plan.openSector)
            let after = original.indices.map { index in
                index == plan.index ? plan.target : original[index].width + plan.share
            }
            for width in after {
                XCTAssertEqual(width * 180 / .pi, expected, accuracy: 0.001)
            }
            XCTAssertTrue(RowCircle.gapPlans(after.map { RowCircle.Gap(start: 0, end: $0) }).isEmpty)
        }
    }

    func testGapHeadRayRequiresExactEntryBeforeRetention() {
        let gap = RowCircle.Gap(start: -0.24, end: 0.26)
        let marker = SpatialTurntableController.GapCloser(
            pair: WindowPair("left", "right"), gap: gap, border: RowCircle.Gap(start: -0.19, end: 0.21),
            center: .zero, radius: 1.5, halfHeight: 0.22,
            plan: RowCircle.GapPlan(index: 0, openSector: nil, reference: 0.2, share: 0.1),
            moving: [], closingGap: nil
        )
        func look(_ angle: Float, height: Float = 0, retaining: WindowPair? = nil) -> WindowPair? {
            let ray = SpatialTurntableController.arcPosition(azimuth: angle, radius: marker.radius, height: height)
            return SpatialTurntableController.headDirectedGap(
                in: [marker], from: .zero, along: ray, retaining: retaining
            )?.pair
        }
        XCTAssertEqual(look(0), marker.pair)
        XCTAssertNil(look(0.20, height: 0.21), "The rounded corner is outside the marker")
        XCTAssertNil(look(0.23), "The space reserved beside a handle does not reveal the marker")
        XCTAssertEqual(look(0.23, retaining: marker.pair), marker.pair)
        XCTAssertNil(look(0.28, retaining: marker.pair))
    }

    func testGapBorderStaysOnSavedRowAndYieldsToADrawnPeek() throws {
        let head = self.head()
        let ids = ["a", "b", "c"]
        let controller = workspace(ids, head: head, scaling: false)
        controller.depthEnabled = false
        for (id, angle) in zip(ids, [-46.0, -20.0, 20.0] as [Float]) {
            place(controller, id, CGSize(width: 680, height: 420), azimuth: angle, distance: 1.55, head: head)
        }
        settle(controller, head: head)
        let marker = try XCTUnwrap(controller.headDirectedGap(retaining: nil))
        XCTAssertEqual(marker.pair, WindowPair("b", "c"))
        XCTAssertEqual(marker.radius, 1.55, accuracy: 0.001)
        let clearance = 2 * ChatWindowControlLayout.controlGap + ChatWindowControlLayout.strokeWidth
        XCTAssertEqual((marker.border.start - marker.gap.start) * marker.radius, clearance, accuracy: 0.001)
        XCTAssertEqual((marker.gap.end - marker.border.end) * marker.radius, clearance, accuracy: 0.001)

        // Put the drawn neighbour beyond the marker on the ray, with independent Depth travel.
        // No saved position or size is changed by this injected presentation.
        let position = eye(controller, head) + SIMD3(0, 0, -1.9)
        controller.drawn["b"]?.position = position
        controller.drawn["b"]?.angles = .zero
        controller.drawn["b"]?.viewEffects = SIMD2(1, 0.15)
        controller.temporaryPlaces["b"] = TemporaryPlace(peek: WindowPeek(way: .right, angle: .pi / 9), position: position)
        let peeking = try XCTUnwrap(controller.gapMarkerPeeks().first)
        let ray = controller.headRay
        let peekDistance = try XCTUnwrap(peeking.hitDistance(from: ray.eye, along: ray.direction))
        XCTAssertGreaterThan(peekDistance, try XCTUnwrap(marker.hitDistance(from: ray.eye, along: ray.direction)))
        XCTAssertEqual(controller.gapClosers().first, marker)
        XCTAssertNil(controller.headDirectedGap(retaining: marker.pair), "A visible peek wins even with Depth disabled")
    }

    func testGapLabelFitsTheBorderAndKeepsItsExistingTapTargetsBehindPeeks() throws {
        func gap(_ halfWidth: Float, halfHeight: Float = 0.28) -> SpatialTurntableController.GapCloser {
            let arc = RowCircle.Gap(start: -halfWidth / 1.55, end: halfWidth / 1.55)
            return SpatialTurntableController.GapCloser(
                pair: WindowPair("a", "b"), gap: arc, border: arc, center: .zero, radius: 1.55, halfHeight: halfHeight,
                plan: RowCircle.GapPlan(index: 0, openSector: nil, reference: 0.2, share: 0.1),
                moving: [], closingGap: nil
            )
        }
        let entities = GapCloserEntities()
        let wide = gap(0.45)
        entities.apply([wide])
        let label = try XCTUnwrap(entities.root.findEntity(named: "gap-closer-label"))
        let bounds = label.visualBounds(relativeTo: entities.root)
        XCTAssertEqual(bounds.center.x, 0, accuracy: 0.001)
        XCTAssertEqual(bounds.center.y, 0, accuracy: 0.001)
        XCTAssertGreaterThan(bounds.extents.y, 0.10)
        XCTAssertLessThan(bounds.extents.x, 0.9)
        XCTAssertFalse(label.components.has(InputTargetComponent.self))
        XCTAssertFalse(label.components.has(CollisionComponent.self))
        let targets = try XCTUnwrap(entities.root.children.first).children.filter {
            $0.components.has(GapCloserTarget.self)
        }
        XCTAssertFalse(targets.isEmpty)

        // Off-axis so the gap can stay selected even though the peek overlaps the text.
        let peek = WindowQuad(center: SIMD3(0.3, 0, -2), right: SIMD3(1, 0, 0), up: SIMD3(0, 1, 0),
                              halfWidth: 0.12, halfHeight: 0.10)
        entities.apply([wide], peeks: [peek])
        XCTAssertFalse(label.isEnabled)
        XCTAssertEqual(entities.visiblePair, wide.pair)
        XCTAssertTrue(targets.allSatisfy(\.isEnabled))
        entities.apply([wide])
        XCTAssertTrue(label.isEnabled)

        entities.apply([gap(0.21)])
        let medium = try XCTUnwrap(entities.root.findEntity(named: "gap-closer-label"))
        XCTAssertLessThan(medium.visualBounds(relativeTo: entities.root).extents.y, bounds.extents.y)
        for small in [gap(0.07), gap(0.45, halfHeight: 0.05)] {
            entities.apply([small])
            XCTAssertNil(entities.root.findEntity(named: "gap-closer-label"))
            XCTAssertEqual(entities.visiblePair, small.pair)
        }
    }

    func testGapUsesTheSharedHeadStabilityRayWithDepthOff() {
        let controller = SpatialTurntableController()
        controller.depthEnabled = false
        controller.headStabilityZone = 0.10
        controller.headStabilityRamp = 0.08
        controller.step(deltaTime: 1 / 90, headTransform: head())
        let marker = SpatialTurntableController.GapCloser(
            pair: WindowPair("left", "right"), gap: RowCircle.Gap(start: -0.08, end: 0.08),
            border: RowCircle.Gap(start: -0.05, end: 0.05), center: controller.headRay.eye, radius: 1.5, halfHeight: 0.25,
            plan: RowCircle.GapPlan(index: 0, openSector: nil, reference: 0.06, share: 0.01),
            moving: [], closingGap: nil
        )
        let jitter = head(yaw: 0.08)
        controller.step(deltaTime: 1 / 90, headTransform: jitter)
        func hit() -> WindowPair? {
            let (eye, direction) = controller.headRay
            return SpatialTurntableController.headDirectedGap(in: [marker], from: eye, along: direction, retaining: nil)?.pair
        }
        XCTAssertEqual(hit(), marker.pair)
        controller.headStabilityZone = 0
        controller.step(deltaTime: 1 / 90, headTransform: jitter)
        XCTAssertNil(hit())
    }

    func testTileRowSqueezesOnlyToKeepMoreWindowsInFront() {
        func gap(_ count: Int, _ width: Float) -> Float {
            SpatialTurntableController.tileRowGap(between: Array(repeating: width / 2 * .pi / 180, count: count)) * 180 / .pi
        }
        for (count, width, expected) in [
            (1, 120, 5), (2, 30, 5), (3, 20, 5), (4, 18, 5), (4, 20, 10.0 / 3), (6, 20, 10.0 / 3), (4, 21, 5), (5, 20, 5),
            (5, 15.5, 3.125), (15, 20, 4), (17, 20, 2.5), (20, 20, 2.5),
        ] as [(Int, Float, Float)] {
            XCTAssertEqual(gap(count, width), expected, accuracy: 0.001, "\(count) windows \(width)° wide")
        }
    }
}

extension SpatialTurntableController {
    /// Which way round the user a window is from straight ahead in the room, to the right.
    func bearing(_ agentID: String, from head: simd_float4x4) -> Float {
        guard let window = window(for: agentID) else { return .nan }
        return Self.horizontalAzimuth(of: worldPosition(for: window) - Self.eyePoint(from: head))
    }

    /// How fast a row that the fists turned still coasts round, in radians per second.
    var coastAngularVelocity: Float { rowTurns.first { $0.remaining == nil }?.velocity ?? 0 }
}
