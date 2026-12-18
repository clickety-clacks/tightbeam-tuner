import simd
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
    private func workspace(_ ids: [String], head: simd_float4x4) -> SpatialTurntableController {
        let controller = SpatialTurntableController()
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

    /// Puts `id` where it is held by its bar, as a drag does.
    private func drag(_ controller: SpatialTurntableController, _ id: String, to position: SIMD3<Float>, head: simd_float4x4) {
        controller.beginDrag(agentID: id)
        controller.moveWindow(agentID: id, toLocalPosition: position, headTransform: head)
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

        controller.step(deltaTime: 1.0 / 90, headTransform: head)
        let peek = try XCTUnwrap(controller.peekTurns["b"], "b is all but hidden, so it peeks")
        XCTAssertLessThan(simd_distance(try drawn(controller, "b").localPosition, homeBefore.localPosition),
                          0.3 * abs(peek) * simd_length(homeBefore.localPosition), "it springs, it does not jump")
        settle(controller, head: head)
        let peeking = try drawn(controller, "b")
        let eye = self.eye(controller, head)
        XCTAssertTrue(WindowOcclusion.isPeekStripClear(
            of: SpatialTurntableController.quad(of: peeking), side: peek > 0 ? 1 : -1,
            past: [SpatialTurntableController.quad(of: try home(controller, "a"))], from: eye
        ), "its edge strip shows past the dragged window")
        XCTAssertEqual(try home(controller, "b"), homeBefore, "where it really is has not changed")
        XCTAssertEqual(try home(controller, "a").localPosition, held, "the dragged window goes only where the hand puts it")

        // The drag moves off.
        drag(controller, "a", to: SIMD3(-1.5, 1.4, -0.5), head: head)
        settle(controller, head: head)
        XCTAssertEqual(try drawn(controller, "b").localPosition, homeBefore.localPosition, "b is back exactly home")
        XCTAssertNil(controller.peekTurns["b"])
    }

    func testAWindowInFrontOfTheDraggedOneMovesUntilItIsClear() throws {
        let head = self.head()
        let controller = workspace(["a", "b"], head: head)
        let eye = self.eye(controller, head)
        let front = try home(controller, "b").localPosition
        // a is dragged behind b, seen partly past it.
        drag(controller, "a", to: eye + (front - eye) * 1.6, head: head)
        settle(controller, head: head)
        let dragged = SpatialTurntableController.quad(of: try home(controller, "a"))
        XCTAssertNotNil(controller.peekTurns["b"])
        XCTAssertFalse(WindowOcclusion.covers(SpatialTurntableController.quad(of: try drawn(controller, "b")), dragged, from: eye),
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
        let turn = try XCTUnwrap(controller.peekTurns["b"])
        XCTAssertTrue(WindowOcclusion.isPeekStripClear(
            of: SpatialTurntableController.quad(of: try drawn(controller, "b")), side: turn > 0 ? 1 : -1,
            past: [SpatialTurntableController.quad(of: try home(controller, "a"))], from: eye
        ))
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
        // The new one opens right in front, over the window straight ahead.
        controller.moveWindow(agentID: "new", toLocalPosition: before["a"]!.localPosition * SIMD3(1, 1, 0.98), headTransform: head)
        XCTAssertEqual(controller.drawnOpacity("new"), 0)
        XCTAssertEqual(controller.drawnScale("new"), SpatialTurntableController.popInStartScale, accuracy: 1e-5)
        controller.step(deltaTime: 1.0 / 90, headTransform: head)
        XCTAssertTrue(controller.takeLayoutChange(), "moved windows are saved")
        settle(controller, head: head)
        XCTAssertEqual(controller.drawnOpacity("new"), 1)
        XCTAssertEqual(controller.drawnScale("new"), 1)

        let new = SpatialTurntableController.quad(of: try home(controller, "new"))
        for id in ["a", "b", "c"] {
            let now = try home(controller, id)
            XCTAssertFalse(SpatialTurntableController.overlap(SpatialTurntableController.quad(of: now), new, from: eye), "\(id) is clear of the new window")
            let moved = simd_distance(now.localPosition, before[id]!.localPosition) > 1e-4
            let wasCovered = SpatialTurntableController.overlap(SpatialTurntableController.quad(of: before[id]!), new, from: eye)
            if !wasCovered { XCTAssertFalse(moved, "\(id) was not in the way and stays put") }
            // Same distance and height around the user, still facing them.
            XCTAssertEqual(simd_distance(now.localPosition, eye), simd_distance(before[id]!.localPosition, eye), accuracy: 1e-3)
        }
        // No new overlaps among the others.
        for (x, y) in [("a", "b"), ("a", "c"), ("b", "c")] {
            XCTAssertFalse(SpatialTurntableController.overlap(
                SpatialTurntableController.quad(of: try home(controller, x)), SpatialTurntableController.quad(of: try home(controller, y)), from: eye
            ), "\(x) and \(y)")
        }
    }

    func testWithNoRoomAroundTheUserTheTurntableGrowsOutward() throws {
        let head = self.head()
        // Enough wide windows around the user that nothing can turn aside far enough.
        let ids = (0..<9).map { "w\($0)" }
        let controller = workspace(ids, head: head)
        let eye = self.eye(controller, head)
        for (index, id) in ids.enumerated() {
            controller.setSize(CGSize(width: 1500, height: 760), for: id)
            let azimuth = Float(index) * 2 * .pi / Float(ids.count)
            controller.moveWindow(agentID: id, toLocalPosition: eye + 1.55 * SIMD3(sin(azimuth), 0, -cos(azimuth)), headTransform: head)
        }
        settle(controller, seconds: 1, head: head)
        controller.syncOpenWindows(agentIDs: ids + ["new"], headTransform: head)
        controller.setSize(CGSize(width: 1500, height: 760), for: "new")
        controller.moveWindow(agentID: "new", toLocalPosition: eye + SIMD3(0, 0, -1.5), headTransform: head)
        settle(controller, head: head)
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
            let facing = simd_quatf(angle: controller.turntableYaw, axis: SIMD3(0, 1, 0)) * SpatialTurntableController.orientation(of: window)
            let toEye = simd_normalize(SpatialTurntableController.eyePoint(from: walked) - position)
            XCTAssertGreaterThan(simd_dot(facing.act(SIMD3(0, 0, 1)), toEye), 0.999, "\(id) faces the user")
        }
        controller.endTwoHandGrab()
    }
}
