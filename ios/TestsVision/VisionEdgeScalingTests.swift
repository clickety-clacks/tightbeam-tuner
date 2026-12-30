import simd
import XCTest
@testable import TightbeamTunerVision

extension SpatialTurntableController {
    /// Depth on, drawing the window on the head ray `target` meters from the head, or off for nil.
    /// Most windows here stand 1.55 m away, as chats open, so `1.55 - pull` brings one `pull` nearer.
    func setDepth(_ target: Float?) {
        depthEnabled = target != nil
        if let target { depthTargetDistance = target }
    }
}

/// What a quick move of the hand toward or away from the eye did to a window taken while Depth had
/// it, against the same window held still: measured each frame along the raw eye's ray to the grip.
struct RadialDrag {
    /// The hand's own move and how much farther the drawn grip went than the still one's, in meters.
    var moves: [(hand: Float, drawn: Float)] = []
    var pickupError: Float = 0
    /// How far the drawn grip moved on the frame the hand let go.
    var releaseJump: Float = 0
    /// Depth progress at release, and the most it rose on any frame while held.
    var progressAtRelease: Float = 0
    var progressRise: Float = 0
    var targetWhileHeld = false

    var worstError: Float { moves.map { abs($0.drawn - $0.hand) }.max() ?? 0 }
}

extension SpatialTurntableController {
    /// The grip `spot` of `id`, in its own space at full size, where it is drawn.
    func drawnSpot(_ spot: SIMD3<Float>, of id: String) throws -> SIMD3<Float> {
        let window = try XCTUnwrap(self.window(for: id))
        return drawnWindow(window).localPosition + drawnOrientation(window).act(spot * drawnScale(id))
    }

    /// Takes `id` at `spot`, moves the hand `radial` meters along the raw eye's ray through the grip,
    /// out for positive, over `seconds`, and lets go still after `releaseAfter` seconds, while `still`
    /// (the same setup) is held without moving. Both step at 90 Hz under `head`.
    static func radialDrag(
        _ make: () throws -> SpatialTurntableController, id: String, spot: SIMD3<Float>, radial: Float,
        seconds: Float, releaseAfter: Float, head: simd_float4x4
    ) throws -> (moved: SpatialTurntableController, result: RadialDrag) {
        let moved = try make(), still = try make()
        var result = RadialDrag()
        var rays: [SIMD3<Float>] = [], grips: [SIMD3<Float>] = []
        for controller in [moved, still] {
            let grip = try controller.drawnSpot(spot, of: id)
            XCTAssertTrue(controller.beginDrag(agentID: id, at: grip))
            controller.moveHand(to: grip)
            result.pickupError = max(result.pickupError, simd_distance(try controller.drawnSpot(spot, of: id), grip))
            rays.append(simd_normalize(grip - controller.localEyePoint(from: controller.latestHeadTransform)))
            grips.append(grip)
        }
        let frames = Int((releaseAfter * 90).rounded()), moving = max(seconds * 90, 1)
        var progress = moved.drawn[id]?.viewEffects?.y ?? 0
        for frame in 1...frames {
            let hand = radial * min(Float(frame) / moving, 1)
            moved.moveHand(to: grips[0] + rays[0] * hand)
            still.moveHand(to: grips[1])
            for controller in [moved, still] { controller.step(deltaTime: 1 / 90, headTransform: head) }
            func radius(_ controller: SpatialTurntableController) throws -> Float {
                simd_distance(try controller.drawnSpot(spot, of: id), controller.localEyePoint(from: controller.latestHeadTransform))
            }
            result.moves.append((hand, try radius(moved) - radius(still)))
            let now = moved.drawn[id]?.viewEffects?.y ?? 0
            result.progressRise = max(result.progressRise, now - progress)
            progress = now
            if moved.depthTargetID != nil { result.targetWhileHeld = true }
        }
        result.progressAtRelease = progress
        let before = try moved.drawnSpot(spot, of: id)
        moved.endHandMoves(release: .init(agentID: id, velocity: .zero))
        result.releaseJump = simd_distance(try moved.drawnSpot(spot, of: id), before)
        return (moved, result)
    }
}

/// Windows drawn smaller the further they are from where the head points (V6): how much, that it is
/// only how they are drawn, and that what a hand holds of a window stays under the hand.
@MainActor
final class VisionEdgeScalingTests: XCTestCase {
    private let degree: Float = .pi / 180
    private let eye = SIMD3<Float>(0, 1.4, 0)

    /// A head at `eye`, turned to the left, then tilted up, then leaning to its left, in degrees.
    private func head(turned: Float = 0, up: Float = 0, leaning: Float = 0, at position: SIMD3<Float>? = nil) -> simd_float4x4 {
        var matrix = simd_float4x4(
            simd_quatf(angle: turned * degree, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: up * degree, axis: SIMD3(1, 0, 0))
                * simd_quatf(angle: leaning * degree, axis: SIMD3(0, 0, 1))
        )
        matrix.columns.3 = SIMD4(position ?? eye, 1)
        return matrix
    }

    /// A place to the right and up from straight ahead, in degrees, as far from the eye as windows open.
    private func place(_ right: Float, _ up: Float = 0, distance: Float = 1.55) -> SIMD3<Float> {
        eye + HeadSpace.point(at: SIMD2(right, up) * degree, distance: distance)
    }

    /// Windows resting at these places, each as large as a chat opens.
    private func workspace(_ places: [String: SIMD3<Float>], head: simd_float4x4) -> SpatialTurntableController {
        let controller = SpatialTurntableController()
        controller.arrangeAroundHead(agentIDs: places.keys.sorted(), headTransform: head)
        for (id, place) in places { controller.moveWindow(agentID: id, toLocalPosition: place, headTransform: head) }
        settle(controller, head: head)
        return controller
    }

    private func settle(_ controller: SpatialTurntableController, seconds: Float = 3, head: simd_float4x4) {
        for _ in 0..<Int(seconds * 90) { controller.step(deltaTime: 1.0 / 90, headTransform: head) }
    }

    /// The panel of a window where and as large as it is drawn.
    private func seen(_ window: SpatialChatWindow, in controller: SpatialTurntableController) -> WindowQuad {
        var shown = controller.drawnWindow(window)
        let scale = CGFloat(controller.drawnScale(window.agentID))
        shown.size = CGSize(width: window.size.width * scale, height: window.size.height * scale)
        return SpatialTurntableController.quad(of: shown)
    }

    /// Where a spot of a window, in its own space at its full size, is drawn.
    private func drawn(_ spot: SIMD3<Float>, of id: String, in controller: SpatialTurntableController) throws -> SIMD3<Float> {
        let window = try XCTUnwrap(controller.window(for: id)), shown = controller.drawnWindow(window)
        return shown.localPosition + controller.drawnOrientation(window).act(spot * controller.drawnScale(id))
    }

    func testDepthEasesOutForTheBarDragAndCoastWithoutReacquiring() throws {
        let controller = workspace(["held": place(0), "side": place(50)], head: head())
        controller.holdTime = .infinity
        controller.setDepth(1.15)
        settle(controller, head: head())
        let window = try XCTUnwrap(controller.window(for: "held"))
        let bar = SIMD3<Float>(
            0, -Float(window.size.height) / 2 / WindowOcclusion.pointsPerMeter - ChatWindowControlLayout.controlGap,
            ChatWindowControlLayout.frontOffset
        )
        func depth(_ id: String = "held") throws -> Float {
            let own = try XCTUnwrap(controller.window(for: id))
            return simd_distance(own.localPosition, eye) - simd_distance(seen(own, in: controller).center, eye)
        }
        XCTAssertEqual(controller.depthTargetID, "held")
        XCTAssertEqual(try depth(), 0.4, accuracy: 1e-4)
        let grip = try drawn(bar, of: "held", in: controller)
        XCTAssertTrue(controller.beginDrag(agentID: "held", at: grip))
        controller.moveHand(to: grip)
        XCTAssertEqual(try depth(), 0.4, accuracy: 1e-4, "Taking hold cannot snap the visible depth")
        controller.step(deltaTime: 1 / 90, headTransform: head())
        let first = try depth()
        XCTAssertNil(controller.depthTargetID)
        XCTAssertGreaterThan(first, 0.3)
        XCTAssertLessThan(first, 0.4)
        controller.moveHand(to: grip + SIMD3(0.025, 0, 0))
        settle(controller, seconds: 0.8, head: head(turned: -50))
        XCTAssertNil(controller.depthTargetID, "A different window cannot acquire Depth during the drag")
        XCTAssertEqual(try depth(), 0, accuracy: 1e-4)
        XCTAssertEqual(try depth("side"), 0, accuracy: 1e-4)

        controller.endHandMoves(release: .init(agentID: "held", velocity: SIMD3(0.2, 0, 0)))
        XCTAssertNotNil(controller.windowCoasts["held"])
        var frames = 0
        while controller.windowCoasts["held"] != nil && frames < 400 {
            controller.step(deltaTime: 1 / 90, headTransform: head())
            XCTAssertNil(controller.depthTargetID, "The final coast frame must also stay suppressed")
            XCTAssertEqual(try depth(), 0, accuracy: 0.025)
            frames += 1
        }
        XCTAssertGreaterThan(frames, 10)
        XCTAssertNil(controller.windowCoasts["held"])
        let settled = try XCTUnwrap(controller.window(for: "held"))
        let look = head(toward: settled.localPosition)
        // Depth comes back from where its spring was held, a little below zero, during the coast: it
        // can take a few frames to show, and must then begin small rather than jump.
        var resumed: Float = 0, resuming = 0
        while resumed == 0 && resuming < 10 {
            controller.step(deltaTime: 1 / 90, headTransform: look)
            XCTAssertEqual(controller.depthTargetID, "held")
            resumed = try depth()
            resuming += 1
        }
        XCTAssertGreaterThan(resumed, 0)
        XCTAssertLessThan(resumed, 0.1)
        settle(controller, head: look)
        // The coast changed how far away the window stands; Depth still draws it at its distance.
        let coasted = try XCTUnwrap(controller.window(for: "held"))
        XCTAssertEqual(simd_distance(seen(coasted, in: controller).center, eye), 1.15, accuracy: 1e-4)
        print("DEPTH_MOTION bar pickup 0.4, first \(first), coast \(frames) frames, first resumed \(resumed) m after \(resuming) frames")
    }

    /// A window taken while Depth pulled it in is drawn with its grip on the hand's sight ray as Depth
    /// eases out. Letting go must leave it where it is drawn, net of the Depth still applied: no spring
    /// back toward the pose its middle had at pickup, which for a bar below the panel is upward. Depth
    /// coming back afterward pulls the middle straight toward the eye, which keeps its elevation as seen
    /// from there, so that elevation is what the release must not change.
    func testReleasingADragTakenWithDepthLeavesTheWindowWhereItIsDrawn() throws {
        struct Case { let name: String; let depth: Float; let below: Bool; var fling = SIMD3<Float>.zero; var hole = false }
        let cases = [
            Case(name: "bar 40 cm still", depth: 0.4, below: true),
            Case(name: "bar 100 cm still", depth: 1.0, below: true),
            Case(name: "bar 40 cm fling", depth: 0.4, below: true, fling: SIMD3(0.2, 0, 0)),
            Case(name: "bar 40 cm hole drop", depth: 0.4, below: true, hole: true),
            Case(name: "surface above middle 40 cm still", depth: 0.4, below: false),
            Case(name: "bar Depth off still", depth: 0, below: true),
        ]
        for test in cases {
            var places = ["held": place(0, -8)]
            if test.hole { places["side"] = place(36, -8) }
            let controller = workspace(places, head: head())
            controller.holdTime = test.hole ? 1.5 : .infinity
            (controller.edgeScaling.sideways.endpointPercent, controller.edgeScaling.upDown.endpointPercent) = (100, 100)
            controller.setDepth(test.depth > 0 ? 1.55 - test.depth : nil)
            settle(controller, head: head())
            let window = try XCTUnwrap(controller.window(for: "held"))
            let anchorDistance = simd_distance(window.localPosition, eye)
            let half = Float(window.size.height) / 2 / WindowOcclusion.pointsPerMeter
            let spot = test.below
                ? SIMD3<Float>(0, -half - ChatWindowControlLayout.controlGap, ChatWindowControlLayout.frontOffset)
                : SIMD3<Float>(0.05, half * 0.6, 0.008)
            func elevation() throws -> Float {
                let shown = controller.drawnWindow(try XCTUnwrap(controller.window(for: "held"))).localPosition - controller.effectEye
                return atan2(shown.y, hypot(shown.x, shown.z)) / degree
            }
            XCTAssertEqual(controller.depthTargetID, test.depth > 0 ? "held" : nil, test.name)
            let grip = try drawn(spot, of: "held", in: controller)
            XCTAssertTrue(controller.beginDrag(agentID: "held", at: grip), test.name)
            controller.moveHand(to: grip + SIMD3(0.025, 0, 0))
            settle(controller, seconds: test.hole ? 2 : 0.8, head: head())
            if test.hole { XCTAssertNotNil(controller.hold?.openedAt, "\(test.name): the hold opened room") }
            let heldGrip = try drawn(spot, of: "held", in: controller), held = try elevation()

            controller.endHandMoves(release: .init(agentID: "held", velocity: test.fling))
            XCTAssertLessThan(simd_distance(try drawn(spot, of: "held", in: controller), heldGrip), 1e-4,
                              "\(test.name): the release frame cannot jump")
            var rise: Float = 0, fall: Float = 0
            for _ in 0..<360 {
                controller.step(deltaTime: 1 / 90, headTransform: head())
                let change = try elevation() - held
                (rise, fall) = (max(rise, change), min(fall, change))
            }
            let put = try XCTUnwrap(controller.window(for: "held"))
            let settledDistance = simd_distance(put.localPosition, eye)
            let lift = (put.localPosition.y - window.localPosition.y) * 1000
            print(String(format: "PLACE_POP %@: drawn middle elevation %.3f deg held, rose %.3f deg, fell %.3f deg; real place y %+.2f mm, distance %.4f -> %.4f m, Depth %.3f m",
                         test.name, held, rise, fall, lift, anchorDistance, settledDistance,
                         settledDistance - simd_distance(controller.drawnWindow(put).localPosition, eye)))
            XCTAssertLessThan(rise, 0.05, "\(test.name): the window popped up after release")
            XCTAssertGreaterThan(fall, -0.05, "\(test.name): the window dropped after release")
            // The real place keeps its Depth-free distance: no Depth is saved by putting it down.
            XCTAssertEqual(settledDistance, anchorDistance, accuracy: 0.01, test.name)
        }
    }

    func testDepthEasesOutForTwoHandGrabAndRowCoast() throws {
        let controller = workspace(["front": place(0)], head: head())
        controller.setDepth(1.15)
        settle(controller, head: head())
        func depth() throws -> Float {
            let own = try XCTUnwrap(controller.window(for: "front"))
            return simd_distance(own.localPosition, eye) - simd_distance(seen(own, in: controller).center, eye)
        }
        XCTAssertEqual(try depth(), 0.4, accuracy: 1e-4)
        controller.beginTwoHandGrab(headTransform: head())
        XCTAssertEqual(try depth(), 0.4, accuracy: 1e-4)
        controller.step(deltaTime: 1 / 90, headTransform: head())
        let first = try depth()
        XCTAssertNil(controller.depthTargetID)
        XCTAssertGreaterThan(first, 0.3)
        XCTAssertLessThan(first, 0.4)
        settle(controller, seconds: 0.6, head: head())
        XCTAssertEqual(try depth(), 0, accuracy: 1e-4)
        controller.updateTwoHandGrab(rotation: 0.15, separationScale: 1, headTransform: head())
        settle(controller, seconds: 0.08, head: head())
        controller.endTwoHandGrab()
        XCTAssertTrue(controller.rowTurns.contains { $0.remaining == nil })
        var frames = 0
        while controller.isTurntableManipulated && frames < 600 {
            controller.step(deltaTime: 1 / 90, headTransform: head())
            XCTAssertNil(controller.depthTargetID)
            XCTAssertEqual(try depth(), 0, accuracy: 0.025)
            frames += 1
        }
        XCTAssertGreaterThan(frames, 10)
        XCTAssertFalse(controller.isTurntableManipulated)
        let window = try XCTUnwrap(controller.window(for: "front"))
        let look = head(toward: window.localPosition)
        controller.step(deltaTime: 1 / 90, headTransform: look)
        XCTAssertEqual(controller.depthTargetID, "front")
        XCTAssertLessThan(abs(try depth()), 0.02)
        settle(controller, seconds: 0.15, head: look)
        let resumed = try depth()
        XCTAssertGreaterThan(resumed, 0.01)
        XCTAssertLessThan(resumed, 0.4)
        settle(controller, head: look)
        XCTAssertEqual(try depth(), 0.4, accuracy: 1e-4)
        print("DEPTH_MOTION carousel pickup 0.4, first \(first), coast \(frames) frames, resumed after 150 ms \(resumed) m")
    }

    func testDepthStaysOffThroughLiftSettlingButNotARowLevelChange() throws {
        let controller = workspace(["front": place(0)], head: head())
        controller.setDepth(1.3)
        settle(controller, head: head())
        controller.beginTwoHandGrab(headTransform: head())
        controller.updateTwoHandGrab(rotation: 0, separationScale: 1, lift: 0.18, headTransform: head())
        settle(controller, seconds: 0.2, head: head())
        controller.endTwoHandGrab()
        XCTAssertTrue(controller.rowTurns.isEmpty)
        XCTAssertEqual(controller.pushCoast, 0)
        XCTAssertEqual(controller.paging?.followsGrab, true)
        controller.step(deltaTime: 1 / 90, headTransform: head())
        XCTAssertNil(controller.depthTargetID)
        settle(controller, seconds: 5, head: head())
        XCTAssertNil(controller.paging)

        let window = try XCTUnwrap(controller.window(for: "front"))
        let towardWindow = head(toward: window.localPosition)
        controller.setRowLevel(controller.rowLevel + 0.04)
        XCTAssertEqual(controller.paging?.followsGrab, false)
        controller.step(deltaTime: 1 / 90, headTransform: towardWindow)
        XCTAssertEqual(controller.depthTargetID, "front", "An idle row-level change does not disable Depth")
    }

    func testDepthRequiresPanelEntryAndRetainsAllPaddedEdgesAndControls() throws {
        let controller = workspace(["panel": place(0)], head: head())
        controller.setDepth(0.55)
        let panel = try XCTUnwrap(controller.window(for: "panel"))
        let half = SIMD2(Float(panel.size.width), Float(panel.size.height)) / (2 * WindowOcclusion.pointsPerMeter)
        let face = ChatWindowControlLayout.frontOffset
        let gap = ChatWindowControlLayout.controlGap
        let samples: [(String, SIMD3<Float>)] = [
            ("left", SIMD3(-half.x - 0.024, 0, 0)),
            ("right", SIMD3(half.x + 0.024, 0, 0)),
            ("top", SIMD3(0, half.y + 0.03, 0)),
            ("bottom", SIMD3(0, -half.y - 0.024, 0)),
            ("title", SIMD3(0, half.y + 0.09, face)),
            ("bar", SIMD3(0, -half.y - gap, face)),
            ("left resize handle", SIMD3(-half.x - gap, -half.y - gap, face)),
            ("right resize handle", SIMD3(half.x + gap, -half.y - gap, face)),
        ]
        func hit(_ spot: SIMD3<Float>) throws -> String? {
            controller.latestHeadTransform = head(toward: try drawn(spot, of: "panel", in: controller))
            return controller.stepViewEffects(deltaTime: 0)
        }
        for (name, spot) in samples {
            XCTAssertNil(try hit(spot), "\(name) cannot acquire Depth")
            XCTAssertEqual(try hit(.zero), "panel")
            XCTAssertEqual(try hit(spot), "panel", "\(name) retains Depth")
            XCTAssertNil(try hit(SIMD3(half.x + 0.04, 0, 0)), "Looking beyond the padding clears Depth")
        }

        let bar = SIMD3<Float>(0, -half.y - gap, face)
        XCTAssertTrue(controller.beginDrag(agentID: "panel", at: try drawn(bar, of: "panel", in: controller)))
        XCTAssertNil(try hit(bar))
        controller.endHandMoves(release: .init(agentID: "panel", velocity: SIMD3(0.12, 0, 0)))
        XCTAssertNotNil(controller.windowCoasts["panel"])
        XCTAssertNil(try hit(bar), "The bar alone cannot start Depth during a coast")

        XCTAssertEqual(try hit(.zero), "panel")
        controller.setDepth(nil)
        XCTAssertNil(try hit(bar))
        controller.setDepth(0.55)
        XCTAssertNil(try hit(bar), "Re-enabling Depth cannot reuse a stale target")
    }

    func testDepthTransfersToAnotherPanelInsideTheOldPadding() throws {
        let first = eye + SIMD3<Float>(0, 0, -1.55)
        let second = eye + SIMD3<Float>(0.326, 0, -1.55)
        let controller = workspace(["first": first, "second": second], head: head())
        controller.setSize(CGSize(width: 180, height: 400), for: "second")
        for (id, position) in [("first", first), ("second", second)] {
            var shown = try XCTUnwrap(controller.window(for: id))
            shown.localPosition = position
            SpatialTurntableController.aim(&shown, at: eye)
            controller.drawn[id]?.snapPose(to: shown)
            controller.drawn[id]?.viewEffects = SIMD2(1, 0)
        }
        controller.setDepth(0.55)
        controller.latestHeadTransform = head(toward: first)
        XCTAssertEqual(controller.stepViewEffects(deltaTime: 0), "first")
        let overlapWithPadding = eye + SIMD3<Float>(0.267, 0, -1.55)
        controller.latestHeadTransform = head(toward: overlapWithPadding)
        XCTAssertEqual(controller.stepViewEffects(deltaTime: 0), "second", "A precise new hit wins over retention")
        controller.syncOpenWindows(agentIDs: ["first"], headTransform: head(toward: overlapWithPadding))
        XCTAssertNil(controller.depthTargetID)
        XCTAssertNil(controller.stepViewEffects(deltaTime: 0), "An old padding hit cannot reacquire focus")
    }

    func testNearestDepthClearsTheHeadAndUnwindsWhileHeld() throws {
        // A controller input below the settings range must still respect head clearance.
        do {
            let controller = workspace(["near": place(0, distance: 0.4)], head: head())
            for target in [DepthSetting.targetRange.lowerBound / 100, 0.2] {
                controller.setDepth(target)
                settle(controller, head: head())
                let window = try XCTUnwrap(controller.window(for: "near"))
                XCTAssertEqual(simd_distance(seen(window, in: controller).center, eye), SpatialTurntableController.headClearance, accuracy: 1e-4)
                XCTAssertEqual(simd_distance(window.localPosition, eye), 0.4, accuracy: 1e-4)
            }
        }

        let controller = workspace(["held": place(0, distance: 0.47)], head: head())
        let window = try XCTUnwrap(controller.window(for: "held"))
        controller.setDepth(DepthSetting.targetRange.lowerBound / 100)
        settle(controller, head: head())
        let hand = seen(window, in: controller).center
        XCTAssertEqual(simd_distance(hand, eye), 0.35, accuracy: 1e-4)
        XCTAssertTrue(controller.beginDrag(agentID: "held", at: hand))
        let moved = hand + SIMD3<Float>(0.025, 0, 0.02)
        controller.moveHand(to: moved)
        settle(controller, head: head())
        let near = try XCTUnwrap(controller.window(for: "held"))
        XCTAssertNil(controller.depthTargetID)
        XCTAssertGreaterThan(simd_distance(seen(near, in: controller).center, eye), 0.35)
        XCTAssertEqual(simd_distance(seen(near, in: controller).center, eye), simd_distance(near.localPosition, eye), accuracy: 1e-4)
        let before = near.localPosition

        let away = head(turned: 70)
        controller.step(deltaTime: 1.0 / 90, headTransform: away)
        let returning = simd_distance(seen(near, in: controller).center, eye)
        XCTAssertLessThanOrEqual(returning, simd_distance(before, eye))
        settle(controller, head: away)
        let off = try XCTUnwrap(controller.window(for: "held"))
        XCTAssertEqual(simd_distance(seen(off, in: controller).center, eye), simd_distance(before, eye), accuracy: 1e-4)
        XCTAssertEqual(controller.savedCustomPlacements["held"], before)
        controller.endHandMoves()
        XCTAssertNil(controller.windowCoasts["held"])
    }

    func testDepthTargetsTheRenderedCenterAndClearsTheVacatedAnchor() throws {
        for sign: Float in [-1, 1] {
            let controller = workspace(["panel": place(0)], head: head())
            let real = try XCTUnwrap(controller.window(for: "panel"))
            var shown = real
            shown.localPosition = place(24 * sign)
            SpatialTurntableController.aim(&shown, at: eye)
            controller.drawn["panel"]?.snapPose(to: shown)
            controller.setDepth(1.15)
            // This ray is in the unscaled outline, outside the smaller panel being drawn.
            controller.drawn["panel"]?.viewEffects = SIMD2(0.6, 0)
            let outline = SpatialTurntableController.quad(of: shown)
            let outside = outline.center + outline.right * (outline.halfWidth * 0.8)
            controller.latestHeadTransform = head(toward: outside)
            controller.stepViewEffects(deltaTime: 1.0 / 90)
            XCTAssertEqual(controller.drawn["panel"]?.viewEffects?.y, 0)
            func stepView(toward position: SIMD3<Float>) throws -> Float {
                controller.latestHeadTransform = head(toward: position)
                for _ in 0..<240 { controller.stepViewEffects(deltaTime: 1.0 / 90) }
                return try XCTUnwrap(controller.drawn["panel"]?.viewEffects?.y)
            }
            let atCenter = try stepView(toward: shown.localPosition)
            let atAnchor = try stepView(toward: real.localPosition)
            print("DEPTH_TARGET shifted center \(24 * sign) degrees: progress \(atCenter), vacated anchor: \(atAnchor)")
            XCTAssertEqual(atCenter, 1, accuracy: 1e-4)
            XCTAssertEqual(atAnchor, 0, accuracy: 1e-4)
            XCTAssertEqual(controller.savedCustomPlacements["panel"], real.localPosition)
        }
    }

    func testDepthTargetsAVisiblePeekWithoutCyclingWhenItPassesTheFrontWindow() throws {
        for sign: Float in [-1, 1] {
            let controller = workspace(["front": place(5 * sign, 39, distance: 1.1),
                                        "rear": place(0, 39, distance: 1.9)], head: head(up: 39))
            controller.setSize(CGSize(width: 1000, height: 690), for: "front")
            controller.setSize(CGSize(width: 420, height: 380), for: "rear")
            settle(controller, head: head(up: 39))
            XCTAssertNotNil(controller.peeks["rear"])
            let front = try XCTUnwrap(controller.window(for: "front"))
            let rear = try XCTUnwrap(controller.window(for: "rear"))
            let a = seen(front, in: controller), b = seen(rear, in: controller)
            let home = SpatialTurntableController.quad(of: rear)
            // Use the center if exposed, otherwise a point in the visible side strip.
            let points: [Float] = [0, -0.4, 0.4, -0.7, 0.7, -0.95, 0.95]
            let aim = try XCTUnwrap(points.map { b.center + b.right * (b.halfWidth * $0) }.first { point in
                let ray = simd_normalize(point - eye)
                guard let hit = b.hitDistance(from: eye, along: ray) else { return false }
                return home.hitDistance(from: eye, along: ray) == nil
                    && (a.hitDistance(from: eye, along: ray) ?? .infinity) > hit
            })
            let gaze = head(toward: aim)
            let anchors = controller.savedCustomPlacements
            // The rear window, 1.9 m away, is drawn 1 m nearer.
            controller.setDepth(0.9)
            var travel: [Float] = []
            for frame in 0..<540 {
                controller.step(deltaTime: 1.0 / 90, headTransform: gaze)
                if frame >= 90 { travel.append(controller.drawn["rear"]?.viewEffects?.y ?? 0) }
            }
            print("DEPTH_TARGET peek \(sign): ray \(aim), settled progress \(travel.min()!)…\(travel.max()!)")
            XCTAssertGreaterThan(travel.min()!, 0.99, "Focus repeatedly left a visible peek")
            XCTAssertEqual(controller.drawn["front"]?.viewEffects?.y, 0)
            XCTAssertEqual(controller.savedCustomPlacements, anchors)
            XCTAssertGreaterThanOrEqual(simd_distance(seen(rear, in: controller).center, eye), 0.35 - 1e-5)

            // Let the windows return to their original depth and find a ray that hits both
            // rendered panels. The covered part of the rear panel cannot win that ray.
            settle(controller, head: head(turned: 150))
            XCTAssertEqual(controller.drawn["front"]?.viewEffects?.y, 0)
            XCTAssertEqual(controller.drawn["rear"]?.viewEffects?.y, 0)
            let frontAgain = seen(front, in: controller), rearAgain = seen(rear, in: controller)
            let occluded = try XCTUnwrap(points.map { rearAgain.center + rearAgain.right * (rearAgain.halfWidth * $0) }.first { point in
                let ray = simd_normalize(point - eye)
                guard let near = frontAgain.hitDistance(from: eye, along: ray),
                      let far = rearAgain.hitDistance(from: eye, along: ray) else { return false }
                return near < far
            })
            controller.setDepth(0.7)
            settle(controller, head: head(toward: occluded))
            XCTAssertEqual(controller.drawn["front"]?.viewEffects?.y, 1)
            XCTAssertEqual(controller.drawn["rear"]?.viewEffects?.y, 0)
            controller.moveWindow(agentID: "front", toLocalPosition: place(75), headTransform: head(turned: 150))
            settle(controller, head: head(turned: 150))
            XCTAssertNil(controller.peeks["rear"], "The peek returns when its obstruction and gaze leave")
            XCTAssertEqual(controller.savedCustomPlacements["rear"], anchors["rear"])
        }
    }

    private func head(toward point: SIMD3<Float>) -> simd_float4x4 {
        let ray = point - eye
        return head(turned: -atan2(ray.x, -ray.z) / degree, up: atan2(ray.y, hypot(ray.x, ray.z)) / degree)
    }

    func testFocusCentersTheVisibleRowWithDepthAndKeepsRealAnchors() throws {
        let stationary = head(at: SIMD3(0, 1.35, 0))
        let bearings: [(Float, Float)] = [(15, 36), (60, 81)]
        for (first, second) in bearings {
            for side: Float in [-1, 1] {
                for depth: Float in [0, 0.4, 1] {
                    let controller = SpatialTurntableController()
                    let ids = ["front", "neighbor"]
                    controller.setDepth(depth > 0 ? 1.55 - depth : nil)
                    controller.arrangeAroundHead(agentIDs: ids, headTransform: stationary)
                    for (id, angle) in zip(ids, [first, second]) {
                        controller.moveWindow(
                            agentID: id, toLocalPosition: SpatialTurntableController.arcPosition(
                                azimuth: side * angle * degree, radius: 1.55, height: 1.2
                            ), headTransform: stationary
                        )
                    }
                    controller.restoreOverlaps([:])
                    settle(controller, head: stationary)
                    XCTAssertNotNil(controller.focusWindow(agentID: "front", headTransform: stationary))
                    settle(controller, seconds: 6, head: stationary)
                    let target = try XCTUnwrap(controller.window(for: "front"))
                    let rendered = controller.worldPosition(for: controller.drawnWindow(target))
                    let relative = SpatialTurntableController.localPoint(rendered, in: stationary)
                    let azimuth = SpatialTurntableController.horizontalAzimuth(of: relative) / degree
                    print("DEPTH_CENTER \(side * first)°, setting \(depth) m: drawn bearing \(azimuth)°, center \(relative)")
                    XCTAssertEqual(azimuth, 0, accuracy: 0.05)
                    XCTAssertNil(controller.peeks["front"])
                    XCTAssertFalse(controller.isAnimatingFocus)
                    XCTAssertEqual(hypot(target.localPosition.x, target.localPosition.z), 1.55, accuracy: 0.002)
                    XCTAssertGreaterThanOrEqual(simd_length(relative), 0.35 - 1e-5)
                    XCTAssertEqual(try XCTUnwrap(controller.drawn["front"]?.viewEffects?.y), depth > 0 ? 1 : 0, accuracy: 0.001)

                    let anchors = controller.savedCustomPlacements
                    controller.setDepth(nil)
                    settle(controller, head: stationary)
                    XCTAssertEqual(controller.savedCustomPlacements, anchors)
                    for window in controller.windows { XCTAssertEqual(window.localPosition, anchors[window.agentID]) }
                }
            }
        }
    }

    func testFocusKeepsAnOccludedWindowPeeking() throws {
        let stationary = head(at: SIMD3(0, 1.35, 0))
        for side: Float in [-1, 1] {
            let controller = SpatialTurntableController()
            controller.arrangeAroundHead(agentIDs: ["target", "occluder"], headTransform: stationary)
            controller.moveWindow(agentID: "target", toLocalPosition: SpatialTurntableController.arcPosition(
                azimuth: side * 15 * degree, radius: 1.55, height: 1.2
            ), headTransform: stationary)
            controller.moveWindow(agentID: "occluder", toLocalPosition: SpatialTurntableController.arcPosition(
                azimuth: side * 16 * degree, radius: 1, height: 1.2
            ), headTransform: stationary)
            controller.restoreOverlaps([:])
            settle(controller, head: stationary)
            XCTAssertNotNil(controller.focusWindow(agentID: "target", headTransform: stationary))
            settle(controller, seconds: 6, head: stationary)
            let target = try XCTUnwrap(controller.window(for: "target"))
            let angle = controller.standingAzimuth(of: target) / degree
            XCTAssertEqual(angle, 0, accuracy: 0.05)
            XCTAssertNotNil(controller.peeks["target"])
            XCTAssertEqual(controller.savedCustomPlacements["target"], target.localPosition)
        }
    }

    // MARK: - The Falloffs

    func testWindowsShrinkSidewaysAndUpAndDownApart() {
        let scaling = EdgeScaling()
        func scale(_ right: Float, _ up: Float = 0) -> Float { scaling.scale(ofWindowAt: place(right, up), from: eye, head: head()) }
        for (right, up) in [(Float(0), Float(0)), (9.9, 0), (-9.9, 0), (0, 9.9), (0, -9.9), (7, -7)] {
            XCTAssertEqual(scale(right, up), 1, accuracy: 1e-5, "Not full size in the center, at \(right), \(up)")
        }
        for far: Float in [90, 120, 179, -90, -150] { XCTAssertEqual(scale(far), 0.6, accuracy: 1e-4, "\(far) to the side") }
        for far: Float in [90, -90] { XCTAssertEqual(scale(0, far), 0.75, accuracy: 1e-4, "\(far) up") }
        XCTAssertEqual(scale(90, 45), 0.6 * 0.9, accuracy: 1e-4)
        XCTAssertEqual(scale(9, 9), 1, accuracy: 1e-5)
        XCTAssertEqual(scale(40, 30), scale(40) * scale(0, 30), accuracy: 1e-5)
        for elevation: Float in [-89.9, 89.9] {
            XCTAssertEqual(scale(179, elevation), scale(0, elevation), accuracy: 0.001)
        }
        let out = stride(from: Float(10), through: 90, by: 2).map { scale($0) }
        XCTAssertTrue(zip(out, out.dropFirst()).allSatisfy { $0 > $1 }, "It does not shrink all the way out: \(out)")
    }

    func testTheHeadsDirectionIsWhatCounts() {
        let scaling = EdgeScaling()
        func scale(_ place: SIMD3<Float>, _ head: simd_float4x4) -> Float { scaling.scale(ofWindowAt: place, from: eye, head: head) }
        XCTAssertEqual(scale(place(-90), head(turned: 90)), 1, accuracy: 1e-5)
        XCTAssertEqual(scale(place(0, 40), head(up: 40)), 1, accuracy: 1e-5)
        XCTAssertEqual(scale(place(0), head(turned: 90)), 0.6, accuracy: 1e-4)
        XCTAssertEqual(scale(place(50, 20), head(leaning: 35)), scale(place(50, 20), head()), accuracy: 1e-5, "Leaning the head changes it")
        XCTAssertEqual(scale(place(50, distance: 4), head()), scale(place(50), head()), accuracy: 1e-5, "Distance changes it")
    }

    func testFarOffAxisWindowsKeepTheirMinorAxisFalloff() {
        let scaling = EdgeScaling()
        func scale(_ right: Float, _ up: Float) -> Float {
            scaling.scale(ofWindowAt: place(right, up), from: eye, head: head())
        }
        for tilt: Float in [-10, 10] {
            XCTAssertEqual(scale(120, tilt), 0.6, accuracy: 1e-4)
            XCTAssertEqual(scale(tilt, -50), scale(0, -50), accuracy: 1e-4)
        }
        XCTAssertLessThan(scale(120, 16), 0.6)
    }

    func testRampMatchesThePreviewAndKeepsAContinuousShrinkRate() {
        let response = WindowScalingResponse(zoneDegrees: 15, rampDegrees: 10, endpointPercent: 50)
        XCTAssertEqual(response.scale(atDegrees: 15), 1)
        XCTAssertEqual(response.scale(atDegrees: -15), 1)
        XCTAssertEqual(response.scale(atDegrees: 20), 1 - 0.5 * 1.25 / 70, accuracy: 1e-5)
        XCTAssertEqual(response.scale(atDegrees: -25), 1 - 0.5 * 5 / 70, accuracy: 1e-5)
        XCTAssertEqual(response.scale(atDegrees: 35), 1 - 0.5 * 15 / 70, accuracy: 1e-5)
        XCTAssertEqual(response.scale(atDegrees: 90), 0.5)
        XCTAssertEqual(response.scale(atDegrees: 170), 0.5)

        let epsilon: Float = 0.01
        func slope(after angle: Float) -> Float {
            (response.scale(atDegrees: angle + epsilon) - response.scale(atDegrees: angle)) / epsilon
        }
        XCTAssertEqual(slope(after: 15), 0, accuracy: 1e-4)
        XCTAssertEqual(slope(after: 25 - epsilon), slope(after: 25), accuracy: 1e-4)
        XCTAssertEqual(slope(after: 25), slope(after: 60), accuracy: 1e-4)
    }

    func testShapeDelaysShrinkWithoutMovingTheDeadZoneOrEndpoint() {
        var response = WindowScalingResponse(zoneDegrees: 15, rampDegrees: 10, endpointPercent: 60)
        let neutral = response.scale(atDegrees: 45)
        let step: Float = 0.02
        for shape: Float in [0, 25, 50, 75, 100] {
            response.shape = shape
            let scales = (0...100).map { response.scale(atDegrees: Float($0)) }
            XCTAssertTrue(zip(scales, scales.dropFirst()).allSatisfy { $0 >= $1 })
            XCTAssertEqual(response.scale(atDegrees: -15), 1)
            XCTAssertEqual(response.scale(atDegrees: 90), 0.6, accuracy: 1e-6)
            XCTAssertEqual(response.scale(atDegrees: -160), 0.6, accuracy: 1e-6)
            XCTAssertEqual(response.scale(atDegrees: 15 + step), 1, accuracy: 1e-5)
            let atJoin = response.scale(atDegrees: 25)
            let incoming = (atJoin - response.scale(atDegrees: 25 - step)) / step
            let outgoing = (response.scale(atDegrees: 25 + step) - atJoin) / step
            XCTAssertEqual(incoming, outgoing, accuracy: 1e-4)
            if shape < 50 { XCTAssertLessThan(response.scale(atDegrees: 45), neutral) }
            if shape > 50 { XCTAssertGreaterThan(response.scale(atDegrees: 45), neutral) }
        }
    }

    func testEachAxisKeepsItsOwnZoneRampAndEndpoint() {
        let scaling = EdgeScaling(
            sideways: WindowScalingResponse(zoneDegrees: 40, rampDegrees: 30, endpointPercent: 20),
            upDown: WindowScalingResponse(zoneDegrees: 0, rampDegrees: 1, endpointPercent: 85)
        )
        func scale(_ right: Float, _ up: Float) -> Float {
            scaling.scale(ofWindowAt: place(right, up), from: eye, head: head())
        }
        XCTAssertEqual(scale(40, 0), 1, accuracy: 1e-5)
        XCTAssertLessThan(scale(0, 1), 1)
        XCTAssertEqual(scale(90, 0), 0.2, accuracy: 1e-5)
        XCTAssertEqual(scale(0, 90), 0.85, accuracy: 1e-5)
        XCTAssertEqual(scale(65, 30), scale(65, 0) * scale(0, 30), accuracy: 1e-5)
        XCTAssertEqual(scale(130, 80), scale(90, 80), accuracy: 1e-5)
        XCTAssertEqual(scale(179, 90), scale(0, 90), accuracy: 1e-5)
        var fullSize = scaling.sideways
        fullSize.endpointPercent = 100
        XCTAssertEqual(fullSize.scale(atDegrees: 90), 1)
    }

    func testEachGraphAxisMatchesTheRealWindowResponseAtTheSameAngle() {
        var scaling = EdgeScaling()
        scaling.sideways.shape = 81
        scaling.upDown.shape = 17
        for angle: Float in [-90, -46, -18, 0, 12, 26, 53, 90] {
            XCTAssertEqual(scaling.scale(ofWindowAt: place(angle), from: eye, head: head()),
                           scaling.sideways.scale(atDegrees: angle), accuracy: 1e-5)
            XCTAssertEqual(scaling.scale(ofWindowAt: place(0, angle), from: eye, head: head()),
                           scaling.upDown.scale(atDegrees: angle), accuracy: 1e-5)
        }
    }

    // MARK: - Only How They Are Drawn

    /// The head turns past five windows and looks up: each is drawn at its scale, smoothly, and no
    /// window moves or changes its own size.
    func testWindowsScaleAsTheHeadTurnsAndStayWhereTheyAre() throws {
        let places = ["a": place(0), "b": place(40), "c": place(-40), "d": place(85), "e": place(5, 38)]
        let controller = workspace(places, head: head())
        let before = controller.windows, drawnBefore = before.map(controller.drawnWindow)
        var last = Dictionary(uniqueKeysWithValues: places.keys.map { ($0, controller.drawnScale($0)) })
        var steepest: Float = 0, up: Float = 0, turned: Float = 0
        for frame in 0..<540 {
            // 60 degrees a second to the right, then up.
            if frame < 135 { turned -= 60.0 / 90 } else if frame >= 270, frame < 315 { up += 60.0 / 90 }
            controller.step(deltaTime: 1.0 / 90, headTransform: head(turned: turned, up: up))
            for id in places.keys {
                let scale = controller.drawnScale(id)
                steepest = max(steepest, abs(scale - last[id]!))
                last[id] = scale
            }
        }
        for (id, place) in places {
            let expected = EdgeScaling().scale(ofWindowAt: place, from: eye, head: head(turned: turned, up: up))
            XCTAssertEqual(controller.drawnScale(id), expected, accuracy: 1e-3, id)
        }
        XCTAssertLessThan(steepest, 0.02, "A window's size jumped between two frames")
        XCTAssertEqual(controller.windows, before, "Turning the head changed a window's own place or size")
        for (now, was) in zip(controller.windows.map(controller.drawnWindow), drawnBefore) {
            XCTAssertLessThan(simd_distance(now.localPosition, was.localPosition), 1e-4, "\(now.agentID) slid as the head turned")
        }
    }

    /// Reading the window in front moves the head a little all the time.
    func testChangingSizeKeepsRealAndDrawnRadiiInIsolatedAndCrowdedRows() throws {
        for count in [1, 9] {
            let positions = Dictionary(uniqueKeysWithValues: (0..<count).map {
                ("w\($0)", place(70 + Float($0) * 360 / Float(count), distance: 0.6))
            })
            let controller = workspace(positions, head: head())
            controller.overlaps = [:]
            controller.edgeScaling.sideways.endpointPercent = 20
            settle(controller, head: head())
            let homes = controller.windows.map(\.localPosition), saved = controller.savedCustomPlacements
            let before = controller.windows.map(controller.drawnWindow).map { simd_distance($0.localPosition, eye) }
            let scale = controller.drawnScale("w0")
            controller.edgeScaling.sideways.endpointPercent = 100
            for _ in 0..<270 {
                controller.step(deltaTime: 1.0 / 90, headTransform: head())
                for (window, radius) in zip(controller.windows.map(controller.drawnWindow), before) {
                    XCTAssertEqual(simd_distance(window.localPosition, eye), radius, accuracy: 1e-4, window.agentID)
                }
            }
            XCTAssertEqual(controller.windows.map(\.localPosition), homes)
            XCTAssertEqual(controller.savedCustomPlacements, saved)
            XCTAssertGreaterThan(controller.drawnScale("w0"), scale + 0.1)
        }
    }

    func testDepthBringsEachFarWindowToTheSameDistanceAndLeavesANearerOneAlone() throws {
        let controller = workspace(["front": place(0), "side": place(120, distance: 2), "near": place(-120, distance: 0.8),
                                    "level": place(180, distance: 1.25)], head: head())
        let homes = controller.windows
        let saved = controller.savedCustomPlacements
        let scales = homes.map { controller.drawnScale($0.agentID) }
        func radius(_ id: String) throws -> Float {
            simd_distance(seen(try XCTUnwrap(controller.window(for: id)), in: controller).center, controller.effectEye)
        }
        func check(_ expected: [String: Float], _ message: String) throws {
            for (id, distance) in expected.sorted(by: { $0.key < $1.key }) {
                XCTAssertEqual(try radius(id), distance, accuracy: 1e-4, "\(message): \(id)")
            }
        }

        controller.setDepth(1.25)
        settle(controller, head: head())
        XCTAssertEqual(controller.depthTargetID, "front")
        try check(["front": 1.25, "side": 2, "near": 0.8, "level": 1.25], "Looking at the front window")
        XCTAssertEqual(homes.map { controller.drawnScale($0.agentID) }, scales)

        let toSide = head(turned: -120)
        controller.step(deltaTime: 1.0 / 90, headTransform: toSide)
        XCTAssertGreaterThan(try radius("front"), 1.25)
        XCTAssertLessThan(try radius("front"), 1.55)
        XCTAssertGreaterThan(try radius("side"), 1.25)
        XCTAssertLessThan(try radius("side"), 2)
        settle(controller, head: toSide)
        XCTAssertEqual(controller.depthTargetID, "side")
        try check(["front": 1.55, "side": 1.25, "near": 0.8, "level": 1.25], "A farther window comes to the same distance")

        for (id, look) in [("near", head(turned: 120)), ("level", head(turned: 180))] {
            settle(controller, head: look)
            XCTAssertEqual(controller.depthTargetID, id)
            try check(["front": 1.55, "side": 2, "near": 0.8, "level": 1.25], "A window already that near stays put")
        }

        // The distance is from the head as it is now, and follows the slider live.
        let leaning = head(turned: -120, at: eye + SIMD3(0.1, 0, -0.1))
        settle(controller, head: leaning)
        XCTAssertEqual(controller.depthTargetID, "side")
        XCTAssertEqual(try radius("side"), 1.25, accuracy: 1e-4)
        controller.setDepth(0.9)
        controller.step(deltaTime: 1.0 / 90, headTransform: leaning)
        XCTAssertEqual(try radius("side"), 0.9, accuracy: 1e-4)
        print("DEPTH_FIXED far windows 1.55 m and 2 m both drawn at 1.25 m; 0.8 m and 1.25 m windows unmoved; 0.9 m after the slider moved")

        controller.setDepth(nil)
        controller.step(deltaTime: 1.0 / 90, headTransform: leaning)
        XCTAssertGreaterThan(try radius("side"), 0.9)
        settle(controller, head: leaning)
        XCTAssertNil(controller.depthTargetID)
        settle(controller, head: head())
        try check(["front": 1.55, "side": 2, "near": 0.8, "level": 1.25], "Off puts every window back")
        XCTAssertEqual(controller.windows, homes)
        XCTAssertEqual(controller.savedCustomPlacements, saved)
    }

    func testDepthDoesNotChangeTheRealFitOfACrowdedRow() throws {
        let positions = Dictionary(uniqueKeysWithValues: (0..<8).map {
            ("w\($0)", place(Float($0) * 45, distance: 0.6))
        })
        let controller = workspace(positions, head: head())
        controller.overlaps = [:]
        (controller.edgeScaling.sideways.endpointPercent, controller.edgeScaling.upDown.endpointPercent) = (100, 100)
        settle(controller, head: head())
        let homes = controller.windows.map(\.localPosition)
        let saved = controller.savedCustomPlacements
        let pull = controller.nearestPull()
        let radii = Dictionary(uniqueKeysWithValues: controller.windows.map {
            ($0.agentID, simd_distance(controller.drawnWindow($0).localPosition, eye))
        })
        func recordDrops() -> [String: [String: Float]] {
            controller.overlaps = [:]
            controller.putDown = Dictionary(uniqueKeysWithValues: controller.windows.map { ($0.agentID, .released) })
            controller.settlePutDown()
            return controller.savedOverlaps
        }
        let overlaps = recordDrops()
        XCTAssertFalse(overlaps["w0", default: [:]].isEmpty, "The fixture must record a real overlap")

        controller.setDepth(0.4)
        for (target, yaw) in [("w0", Float(0)), ("w2", -90)] {
            controller.overlaps = [:]
            settle(controller, head: head(turned: yaw))
            XCTAssertEqual(controller.nearestPull(), pull, accuracy: 1e-5)
            for window in controller.windows {
                let radius = simd_distance(controller.drawnWindow(window).localPosition, eye)
                let standing = try XCTUnwrap(radii[window.agentID])
                let expected = window.agentID == target ? min(standing, 0.4) : standing
                XCTAssertEqual(radius, expected, accuracy: 1e-4, window.agentID)
            }
            XCTAssertEqual(recordDrops(), overlaps)
            XCTAssertEqual(controller.windows.map(\.localPosition), homes)
            XCTAssertEqual(controller.savedCustomPlacements, saved)
        }
    }

    func testDraggingThroughDepthKeepsTheGripOnTheHandRay() throws {
        let controller = workspace(["held": place(0)], head: head())
        (controller.edgeScaling.sideways.endpointPercent, controller.edgeScaling.upDown.endpointPercent) = (100, 100)
        controller.setDepth(1.2)
        settle(controller, head: head())
        let grip = SIMD3<Float>(0.12, -0.2, 0.008)
        let hand = try drawn(grip, of: "held", in: controller)
        XCTAssertTrue(controller.beginDrag(agentID: "held", at: hand))
        let quarterTurn = simd_quatf(angle: .pi / 2, axis: SIMD3<Float>(0, 1, 0))
        let moved = eye + quarterTurn.act(hand - eye)
        controller.moveHand(to: moved)
        settle(controller, head: head())
        let shownGrip = try drawn(grip, of: "held", in: controller)
        XCTAssertEqual(simd_dot(simd_normalize(shownGrip - eye), simd_normalize(moved - eye)), 1, accuracy: 1e-6)
        let real = try XCTUnwrap(controller.window(for: "held"))
        XCTAssertEqual(simd_distance(real.localPosition, eye), 1.55, accuracy: 1e-4)

        controller.endHandMoves()
        let put = try XCTUnwrap(controller.window(for: "held"))
        XCTAssertLessThan(simd_distance(try drawn(grip, of: "held", in: controller), shownGrip), 1e-4)
        // Put down where it is seen, at its Depth-free distance: no Depth is saved.
        XCTAssertEqual(simd_distance(put.localPosition, eye), simd_distance(real.localPosition, eye), accuracy: 1e-3)
        settle(controller, head: head())
        XCTAssertLessThan(simd_distance(try drawn(grip, of: "held", in: controller), shownGrip), 1e-3,
                          "The released window stays where it was let go")
    }

    /// A quick push or pull right after taking a window that Depth had brought in moves it as far as
    /// the hand, as without Depth, while that Depth eases out. Letting go part way through the ease
    /// leaves it where it is drawn, and looking at it brings it on to the Depth distance.
    func testAQuickPushOrPullWhileDepthEasesOutMovesTheWindowWithTheHand() throws {
        let barHeight = 760 / 2 / WindowOcclusion.pointsPerMeter + ChatWindowControlLayout.controlGap
        let spots: [(String, SIMD3<Float>)] = [
            ("bar", SIMD3(0, -barHeight, ChatWindowControlLayout.frontOffset)),
            ("surface", SIMD3(0.05, 0.12, 0.008)),
        ]
        for (name, spot) in spots {
            for (move, radial, seconds) in [("pull 20 cm in 0.2 s", Float(-0.2), Float(0.2)), ("push 30 cm in 0.15 s", 0.3, 0.15)] {
                let label = "\(name), \(move)"
                let (controller, drag) = try SpatialTurntableController.radialDrag({
                    let controller = workspace(["held": place(0, -8)], head: head())
                    (controller.edgeScaling.sideways.endpointPercent, controller.edgeScaling.upDown.endpointPercent) = (100, 100)
                    controller.setSize(CGSize(width: 680, height: 760), for: "held")
                    controller.setDepth(1.15)
                    settle(controller, head: head())
                    XCTAssertEqual(controller.depthTargetID, "held")
                    return controller
                }, id: "held", spot: spot, radial: radial, seconds: seconds, releaseAfter: 0.2, head: head())
                print(String(format: "DEPTH_RADIAL %@: pickup %.5f m, worst radial error %.4f m of %.2f m, release at progress %.2f jumped %.5f m",
                             label, drag.pickupError, drag.worstError, abs(radial), drag.progressAtRelease, drag.releaseJump))
                XCTAssertLessThan(drag.pickupError, 1e-4, label)
                for (frame, step) in drag.moves.enumerated() {
                    XCTAssertEqual(step.drawn, step.hand, accuracy: 0.03 * abs(step.hand) + 0.001, "\(label): frame \(frame + 1)")
                }
                XCTAssertFalse(drag.targetWhileHeld, "\(label): Depth came back while held")
                XCTAssertLessThanOrEqual(drag.progressRise, 0, "\(label): Depth pulled in while held")
                XCTAssertGreaterThan(drag.progressAtRelease, 0.3, "\(label): let go part way through the ease")
                XCTAssertLessThan(drag.releaseJump, 1e-4, "\(label): the release frame cannot jump")

                func elevation() throws -> Float {
                    let shown = controller.drawnWindow(try XCTUnwrap(controller.window(for: "held"))).localPosition - controller.effectEye
                    return atan2(shown.y, hypot(shown.x, shown.z)) / degree
                }
                let held = try elevation()
                // Look at the window where it was let go, so Depth may take it again.
                let look = head(toward: seen(try XCTUnwrap(controller.window(for: "held")), in: controller).center)
                var rise: Float = 0, fall: Float = 0
                for _ in 0..<360 {
                    controller.step(deltaTime: 1 / 90, headTransform: look)
                    let change = try elevation() - held
                    (rise, fall) = (max(rise, change), min(fall, change))
                }
                XCTAssertLessThan(rise, 0.05, "\(label): popped up after release")
                XCTAssertGreaterThan(fall, -0.05, "\(label): dropped after release")
                let put = try XCTUnwrap(controller.window(for: "held"))
                XCTAssertEqual(controller.depthTargetID, "held")
                XCTAssertNil(controller.drawn["held"]?.depthReach)
                XCTAssertEqual(simd_distance(seen(put, in: controller).center, controller.effectEye), 1.15, accuracy: 1e-4,
                               "\(label): back at the Depth distance")
                print(String(format: "DEPTH_RADIAL %@ after release: rose %.3f deg, fell %.3f deg, settled %.4f m from the eye, standing %.4f m",
                             label, rise, fall, simd_distance(seen(put, in: controller).center, controller.effectEye),
                             simd_distance(put.localPosition, controller.effectEye)))
            }
        }
    }

    func testPickingUpAndResizingUseTheDrawnDepthWithoutSavingIt() throws {
        let controller = workspace(["front": place(0)], head: head())
        let real = try XCTUnwrap(controller.window(for: "front"))
        controller.setDepth(1.2)
        settle(controller, head: head())
        let grip = SIMD3<Float>(0.12, -0.2, 0.008)
        let hand = try drawn(grip, of: "front", in: controller)

        XCTAssertTrue(controller.beginDrag(agentID: "front", at: hand))
        controller.moveHand(to: hand)
        XCTAssertLessThan(simd_distance(try drawn(grip, of: "front", in: controller), hand), 1e-4)
        let farther = head(turned: -120)
        let rangeBefore = simd_distance(seen(real, in: controller).center, eye)
        settle(controller, head: farther)
        let held = try XCTUnwrap(controller.window(for: "front"))
        XCTAssertGreaterThan(simd_distance(seen(held, in: controller).center, eye), rangeBefore + 0.3)
        // A size change while holding an off-center spot can shift the center. Turn size scaling
        // off before measuring the effect of changing depth alone.
        controller.edgeScaling.sideways.endpointPercent = 100
        settle(controller, head: farther)
        let before = try XCTUnwrap(controller.window(for: "front")).localPosition
        controller.setDepth(nil)
        settle(controller, head: farther)
        XCTAssertEqual(controller.window(for: "front")?.localPosition, before)
        controller.endHandMoves()
        settle(controller, head: head())

        (controller.edgeScaling.sideways.endpointPercent, controller.edgeScaling.upDown.endpointPercent) = (100, 100)
        controller.setDepth(1.2)
        settle(controller, head: head())
        let corner = try drawn(SIMD3(Float(real.size.width), -Float(real.size.height), 0) / 2 / WindowOcclusion.pointsPerMeter,
                               of: "front", in: controller)
        let beforeResize = try XCTUnwrap(controller.window(for: "front"))
        XCTAssertTrue(controller.beginResize(agentID: "front", corner: .bottomTrailing, at: corner))
        controller.setDepth(nil)
        settle(controller, head: head(at: eye + SIMD3(0.1, -0.09, 0.07)))
        let size = try XCTUnwrap(controller.sizeInHand).size
        XCTAssertEqual(size.width, real.size.width, accuracy: 0.01)
        XCTAssertEqual(size.height, real.size.height, accuracy: 0.01)
        XCTAssertEqual(controller.window(for: "front")?.localPosition, beforeResize.localPosition)
    }

    func testScalingInheritsCompatiblePreferencesAndKeepsNewValuesIndependent() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: #function))
        defaults.removePersistentDomain(forName: #function)
        defer { defaults.removePersistentDomain(forName: #function) }
        XCTAssertEqual(EdgeScaling.current(in: defaults), EdgeScaling())
        defaults.set(0.25, forKey: "immersiveEdgeScaling.depth")
        defaults.set(22, forKey: "immersiveEdgeScaling.deadZone")
        defaults.set(0.375, forKey: "immersiveEdgeScaling.sidewaysAmount")
        defaults.set(0.5, forKey: "immersiveEdgeScaling.upDownAmount")
        defaults.set(0, forKey: "immersiveEdgeScaling.sidewaysCurve")
        defaults.set(1, forKey: "immersiveEdgeScaling.upDownCurve")
        XCTAssertEqual(WindowScalingAxis.sideways.response(in: defaults),
                       WindowScalingResponse(zoneDegrees: 22, rampDegrees: 10, endpointPercent: 62.5))
        XCTAssertEqual(WindowScalingAxis.upDown.response(in: defaults),
                       WindowScalingResponse(zoneDegrees: 22, rampDegrees: 10, endpointPercent: 50))

        defaults.set(40, forKey: ImmersiveEdgeSetting.sidewaysZone.defaultsKey)
        defaults.set(30, forKey: ImmersiveEdgeSetting.sidewaysRamp.defaultsKey)
        defaults.set(86, forKey: ImmersiveEdgeSetting.sidewaysShape.defaultsKey)
        defaults.set(20, forKey: ImmersiveEdgeSetting.sidewaysEndpoint.defaultsKey)
        let edited = EdgeScaling.current(in: defaults)
        XCTAssertEqual(edited.sideways, WindowScalingResponse(zoneDegrees: 40, rampDegrees: 30, endpointPercent: 20, shape: 86))
        XCTAssertEqual(edited.upDown, WindowScalingResponse(zoneDegrees: 22, rampDegrees: 10, endpointPercent: 50))
    }

    /// The earlier Depth was a relative pull, which no one distance from the head matches for every
    /// window: it only carries over whether Depth was on, at the 100 cm default. New choices win.
    func testDepthCarriesOverWhetherItWasOnAndKeepsItsTwoChoicesApart() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: #function))
        func fresh() {
            for key in [DepthSetting.enabledKey, DepthSetting.targetKey, DepthSetting.legacyRelativeKey, "immersiveEdgeScaling.depth"] {
                defaults.removeObject(forKey: key)
            }
            defaults.removePersistentDomain(forName: #function)
        }
        defer { fresh() }
        func reading() -> (Bool, Float) { (DepthSetting.isEnabled(in: defaults), DepthSetting.targetCentimeters(in: defaults)) }

        fresh()
        XCTAssertTrue(reading() == (false, 100), "A new user starts with Depth off at 100 cm")
        defaults.set(0.25, forKey: "immersiveEdgeScaling.depth")
        XCTAssertTrue(reading() == (false, 100), "The oldest Depth key was never carried over")
        defaults.set(0, forKey: DepthSetting.legacyRelativeKey)
        XCTAssertTrue(reading() == (false, 100), "An earlier Depth of zero stays off")
        defaults.set(0.4, forKey: DepthSetting.legacyRelativeKey)
        XCTAssertTrue(reading() == (true, 100), "An earlier Depth stays on, at 100 cm")

        defaults.set(false, forKey: DepthSetting.enabledKey)
        XCTAssertTrue(reading() == (false, 100), "Turning Depth off wins over the earlier setting")
        defaults.set(62, forKey: DepthSetting.targetKey)
        XCTAssertTrue(reading() == (false, 62), "The distance is kept while Depth is off")
        defaults.set(true, forKey: DepthSetting.enabledKey)
        XCTAssertTrue(reading() == (true, 62))
        defaults.set(0, forKey: DepthSetting.legacyRelativeKey)
        XCTAssertTrue(reading() == (true, 62), "A new choice no longer depends on the earlier setting")
        XCTAssertEqual(defaults.double(forKey: DepthSetting.legacyRelativeKey), 0, "Reading writes nothing back")

        fresh()
        defaults.set(true, forKey: DepthSetting.enabledKey)
        XCTAssertTrue(reading() == (true, 100), "Turning Depth on first uses 100 cm")
        for (saved, read) in [(10.0, Float(35)), (35, 35), (200, 200), (500, 200)] {
            defaults.set(saved, forKey: DepthSetting.targetKey)
            XCTAssertEqual(DepthSetting.targetCentimeters(in: defaults), read)
        }
        XCTAssertNil(defaults.object(forKey: ImmersiveEdgeSetting.sidewaysZone.defaultsKey), "Depth leaves Window Scaling alone")
    }

    func testDeadZoneStillShapesSizeAndLeavesFocusedDepthAlone() throws {
        let controller = workspace(["window": place(7, 7)], head: head())
        controller.setDepth(1.3)
        settle(controller, head: head())
        let window = try XCTUnwrap(controller.window(for: "window"))
        XCTAssertEqual(controller.drawnScale("window"), 1)
        XCTAssertEqual(simd_distance(seen(window, in: controller).center, eye), 1.3, accuracy: 1e-4)

        controller.edgeScaling.sideways.zoneDegrees = 0
        controller.edgeScaling.upDown.zoneDegrees = 0
        settle(controller, head: head())
        XCTAssertLessThan(controller.drawnScale("window"), 0.999)
        XCTAssertEqual(simd_distance(seen(window, in: controller).center, eye), 1.3, accuracy: 1e-4)
        XCTAssertEqual(controller.window(for: "window"), window)
    }

    func testSmallHeadMovementsDoNotPulse() {
        let controller = workspace(["reading": place(0), "beside": place(40)], head: head())
        var seen: [String: ClosedRange<Float>] = [:]
        for frame in 0..<900 {
            let time = Float(frame) / 90
            controller.step(deltaTime: 1.0 / 90, headTransform: head(turned: 6 * sin(1.5 * time) + sin(9 * time), up: 4 * sin(2 * time)))
            for id in ["reading", "beside"] {
                let scale = controller.drawnScale(id), range = seen[id] ?? scale...scale
                seen[id] = min(range.lowerBound, scale)...max(range.upperBound, scale)
            }
        }
        XCTAssertEqual(seen["reading"], 1...1, "The window being read changed size")
        let beside = seen["beside"]!
        print("Beside, a window went between \(beside.lowerBound) and \(beside.upperBound) of its size")
        XCTAssertLessThan(beside.upperBound - beside.lowerBound, 0.08)
    }

    /// A row tiled by the sizes it has from its middle fits more in front. As the head turns along it, a
    /// window that grows pushes its neighbours aside only once the room between them is used up, all in
    /// one pass: what is drawn aside is as large as its own place says. Then they settle back.
    func testATiledRowMakesRoomForTheWindowsTheHeadTurnsTo() throws {
        let ids = (0..<6).map { "w\($0)" }
        let controller = workspace(Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, place(Float($0) * 30 - 75, -5)) }), head: head())
        // Use enough falloff for growth to exhaust the five-degree gap. At the default setting
        // the gap already absorbs the growth in this fixture.
        controller.edgeScaling.sideways.endpointPercent = 20
        controller.edgeScaling.sideways.rampDegrees = 1
        controller.tileRow(headTransform: head())
        settle(controller, head: head())
        let homes = controller.windows
        func edges(_ controller: SpatialTurntableController) -> [(left: Float, right: Float)] {
            controller.windows.map { window in
                let quad = seen(window, in: controller), middle = SpatialTurntableController.horizontalAzimuth(of: quad.center - eye)
                let corners = quad.corners.map {
                    SpatialTurntableController.shortestAngleDelta(from: middle, to: SpatialTurntableController.horizontalAzimuth(of: $0 - eye))
                }
                return (middle + corners.min()!, middle + corners.max()!)
            }
        }
        func gaps() -> [Float] { let edges = edges(controller); return zip(edges, edges.dropFirst()).map { $1.left - $0.right } }
        let tiled = gaps()
        XCTAssertLessThan(tiled.max()! - tiled.min()!, 0.002, "Not evenly tiled at the sizes seen: \(tiled)")
        XCTAssertTrue(controller.windows.map(controller.drawnWindow) == homes, "Tiled, a window is aside already")
        let flat = SpatialTurntableController()
        (flat.edgeScaling.sideways.endpointPercent, flat.edgeScaling.upDown.endpointPercent) = (100, 100)
        flat.arrangeAroundHead(agentIDs: ids, headTransform: head())
        for window in homes { flat.moveWindow(agentID: window.agentID, toLocalPosition: window.localPosition, headTransform: head()) }
        flat.tileRow(headTransform: head())
        settle(flat, head: head())
        XCTAssertGreaterThan(edges(controller)[0].left, edges(flat)[0].left + 0.05, "It takes no less room than at full sizes")

        // Along the row and back, quickly, stopping at each end.
        var narrowest = Float.infinity, farthest: Float = 0, last = controller.windows.map(controller.drawnWindow), fastest: Float = 0
        for frame in 0..<900 {
            let turned: Float = switch frame {
            case ..<120: -60 * Float(frame) / 120
            case ..<300: -60
            case ..<540: -60 + 120 * Float(frame - 300) / 240
            case ..<700: 60
            case ..<820: 60 * Float(820 - frame) / 120
            default: 0
            }
            controller.step(deltaTime: 1.0 / 90, headTransform: head(turned: turned))
            narrowest = min(narrowest, gaps().min()!)
            let drawn = controller.windows.map(controller.drawnWindow)
            for (now, (was, home)) in zip(drawn, zip(last, homes)) {
                farthest = max(farthest, simd_distance(now.localPosition, home.localPosition))
                fastest = max(fastest, simd_distance(now.localPosition, was.localPosition) * 90)
            }
            last = drawn
            if frame == 299 || frame == 699 {
                for window in controller.windows {
                    let own = controller.edgeScaling.scale(ofWindowAt: window.localPosition, from: eye, head: head(turned: turned))
                    XCTAssertEqual(controller.drawnScale(window.agentID), own, accuracy: 1e-3, "\(window.agentID) is sized by where it was moved aside to")
                }
            }
        }
        print("Tiled with gaps of \(tiled[0] / degree) degrees; as the head turned, \(narrowest / degree) at least, and at most \(farthest) m aside, \(fastest) m/s")
        XCTAssertGreaterThan(narrowest, 0, "A window grew over its neighbour while its position sprang aside")
        XCTAssertGreaterThan(farthest, 0.02, "Nothing made room")
        XCTAssertLessThan(fastest, 0.6, "They jostle")
        XCTAssertEqual(controller.windows.map(\.localPosition), homes.map(\.localPosition), "An own place changed")
        settle(controller, head: head())
        for (now, home) in zip(controller.windows.map(controller.drawnWindow), homes) {
            XCTAssertLessThan(simd_distance(now.localPosition, home.localPosition), 1e-4, "\(now.agentID) did not settle back")
        }

        // Reading the window at one end, the head is never quite still.
        settle(controller, head: head(turned: -50))
        let resting = controller.windows.map(controller.drawnWindow)
        var jostle: Float = 0
        for frame in 0..<900 {
            let time = Float(frame) / 90
            controller.step(deltaTime: 1.0 / 90, headTransform: head(turned: -50 + 2 * sin(1.5 * time) + 0.5 * sin(9 * time), up: 2 * sin(2 * time)))
            for (now, was) in zip(controller.windows.map(controller.drawnWindow), resting) {
                jostle = max(jostle, simd_distance(now.localPosition, was.localPosition))
            }
        }
        print("While reading at one end, the farthest a window strayed was \(jostle) m")
        XCTAssertLessThan(jostle, 0.012)
    }

    /// Room for a new window is what the others need at the sizes they are drawn.
    func testANewWindowMovesTheOthersOnlyAsFarAsTheirSizesNeed() throws {
        func moved(_ size: Float) throws -> Float {
            let controller = SpatialTurntableController()
            controller.edgeScaling.sideways.endpointPercent = size
            controller.edgeScaling.sideways.rampDegrees = 1
            controller.arrangeAroundHead(agentIDs: ["a"], headTransform: head())
            controller.moveWindow(agentID: "a", toLocalPosition: place(17, -5), headTransform: head())
            controller.setSize(CGSize(width: 1000, height: 760), for: "a")
            settle(controller, head: head())
            controller.syncOpenWindows(agentIDs: ["a", "new"], headTransform: head())
            settle(controller, head: head())
            let a = try XCTUnwrap(controller.window(for: "a")), new = try XCTUnwrap(controller.window(for: "new"))
            XCTAssertFalse(SpatialTurntableController.overlap(seen(a, in: controller), seen(new, in: controller), from: eye))
            return simd_distance(a.localPosition, place(17, -5))
        }
        let scaled = try moved(20), full = try moved(100)
        XCTAssertGreaterThan(full, 0.05)
        XCTAssertLessThan(scaled, full - 0.005)
    }

    /// V1 at the size windows are drawn, wherever the head turns, as much as Settings allows.
    func testNoWindowIsAllHiddenAtTheSizeItIsDrawn() {
        for (size, ramp) in [(Float(60), Float(10)), (20, 1), (20, 30)] {
            let controller = workspace([
                "near": place(50, distance: 1), "far": place(52, 2), "farther": place(48, distance: 2.2), "side": place(95, 20, distance: 1.3),
            ], head: head())
            (controller.edgeScaling.sideways.endpointPercent, controller.edgeScaling.sideways.rampDegrees) = (size, ramp)
            (controller.edgeScaling.upDown.endpointPercent, controller.edgeScaling.upDown.rampDegrees) = (size, ramp)
            for turned in stride(from: Float(-180), to: 180, by: 15) {
                let head = head(turned: turned, up: 15)
                settle(controller, seconds: 2, head: head)
                let quads = controller.windows.map { ($0.agentID, seen($0, in: controller)) }
                for (id, quad) in quads {
                    let seen = WindowOcclusion.visibleArea(of: quad, past: quads.filter { $0.0 != id }.map(\.1), from: eye)
                    XCTAssertGreaterThan(
                        seen / WindowOcclusion.peekArea(of: quad, from: eye), 0.3, "\(id) is hidden with the head at \(turned), endpoint \(size), ramp \(ramp)"
                    )
                }
            }
        }
    }

    /// A window coming out of its indicator is as large as the indicator at first, and ends as small as
    /// any window there.
    func testAWindowGrowsOutOfItsIndicatorToTheSizeItIsDrawnThere() throws {
        let controller = workspace(["a": place(0), "b": place(80)], head: head())
        let flag = CGSize(width: 150, height: 46), hand = place(60)
        XCTAssertTrue(controller.beginCarry(agentID: "b", flagSize: flag, grabOffset: .zero, hand: hand))
        XCTAssertEqual(controller.drawnScale("b") * Float(SpatialTurntableController.defaultWindowSize.width), 150, accuracy: 0.5)
        settle(controller, head: head())
        let there = EdgeScaling().scale(ofWindowAt: hand, from: eye, head: head())
        XCTAssertEqual(controller.drawnScale("b"), there, accuracy: 1e-3)
        controller.releaseCarry(agentID: "b")
        settle(controller, head: head())
        XCTAssertEqual(controller.drawnScale("b"), there, accuracy: 1e-3)
    }

    // MARK: - In the Hand

    /// Windows taken by the bar and from near a corner go out to the side, up, down, nearer and back,
    /// and then the hand stays while the head turns and leans away: the spot stays under the hand in
    /// every frame, the window faces the head and shrinks as it goes, and its own size stays.
    func testTheGrabbedSpotStaysUnderTheHand() throws {
        for (start, spot) in [(place(0), SIMD3<Float>(0, -0.291, 0.008)), (place(-40, 20), SIMD3(0.2, 0.22, 0.002)), (place(30), SIMD3(-0.24, -0.1, 0))] {
            let controller = workspace(["held": start, "other": place(130)], head: head())
            let taken = try drawn(spot, of: "held", in: controller), size = try XCTUnwrap(controller.window(for: "held")).size
            XCTAssertTrue(controller.beginDrag(agentID: "held", at: taken))
            let startScale = controller.drawnScale("held")
            var smallest = startScale, farthest: Float = 0
            let ways = [taken, place(85, distance: 1.3), place(70, 40), place(60, -35), place(0, 0, distance: 0.8), place(-100, 10)]
            var heads = head()
            func check(_ hand: SIMD3<Float>) throws {
                farthest = max(farthest, simd_distance(try drawn(spot, of: "held", in: controller), hand))
                let window = try XCTUnwrap(controller.window(for: "held")), eye = controller.localEyePoint(from: heads)
                XCTAssertGreaterThan(simd_dot(controller.drawnOrientation(window).act(SIMD3(0, 0, 1)), simd_normalize(eye - window.localPosition)), 0.99999)
                smallest = min(smallest, controller.drawnScale("held"))
            }
            for (from, to) in zip(ways, ways.dropFirst()) {
                for frame in 1...90 {
                    let share = Float(frame) / 90, distance = simd_mix(simd_distance(from, eye), simd_distance(to, eye), share)
                    let turn = simd_quatf(from: simd_normalize(from - eye), to: simd_normalize(to - eye))
                    let hand = eye + simd_slerp(simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)), turn, share).act(simd_normalize(from - eye)) * distance
                    controller.step(deltaTime: 1.0 / 90, headTransform: heads)
                    controller.moveHand(to: hand)
                    try check(hand)
                }
            }
            XCTAssertLessThan(smallest, startScale - 0.15, "It did not shrink as it was dragged aside")
            for frame in 1...180 {
                heads = head(turned: Float(frame), at: eye + SIMD3(0.1, 0.05, 0.1) * Float(frame) / 180)
                controller.step(deltaTime: 1.0 / 90, headTransform: heads)
                try check(ways.last!)
            }
            XCTAssertLessThan(farthest, 1e-4, "The spot slid out from under the hand")

            // Let go, it stays there at its own size.
            let held = try XCTUnwrap(controller.window(for: "held"))
            controller.endHandMoves()
            settle(controller, head: heads)
            let put = try XCTUnwrap(controller.window(for: "held"))
            XCTAssertLessThan(simd_distance(put.localPosition, held.localPosition), 1e-5)
            XCTAssertEqual(put.size, size)
        }
    }

    /// The corner of a window off to the side, drawn small, stays under the hand as it moves and as the
    /// head turns, and the window's own size is what has it there.
    func testTheCornerStaysUnderTheHandAndTheRealSizeIsRight() throws {
        for corner in [ChatResizeCorner.bottomLeading, .bottomTrailing] {
            let controller = workspace(["a": place(70, 25), "b": place(-60)], head: head())
            let start = try XCTUnwrap(controller.window(for: "a")), scale = controller.drawnScale("a")
            XCTAssertLessThan(scale, 0.75)
            func cornerOffset(of size: CGSize) -> SIMD3<Float> {
                SIMD3(corner.outward * Float(size.width), -Float(size.height), 0) / 2 / WindowOcclusion.pointsPerMeter
            }
            let taken = try drawn(cornerOffset(of: start.size), of: "a", in: controller)
            XCTAssertTrue(controller.beginResize(agentID: "a", corner: corner, at: taken))
            XCTAssertEqual(try XCTUnwrap(controller.sizeInHand).size.width, start.size.width, accuracy: 0.1)

            // 6 cm out and 4 cm down as it is drawn, which is more of its own size.
            let moved = controller.drawnOrientation(start).act(SIMD3(corner.outward * 0.06, -0.04, 0)), hand = taken + moved
            controller.moveHand(to: hand)
            var size = try XCTUnwrap(controller.sizeInHand).size
            XCTAssertEqual(size.width, start.size.width + CGFloat(2 * 0.06 / scale * 1360), accuracy: 0.5)
            XCTAssertEqual(size.height, start.size.height + CGFloat(2 * 0.04 / scale * 1360), accuracy: 0.5)
            for frame in 1...180 {
                controller.step(deltaTime: 1.0 / 90, headTransform: head(turned: -Float(min(frame, 90)) * 70 / 90))
                size = try XCTUnwrap(controller.sizeInHand).size
                controller.setSize(size, for: "a")
                XCTAssertLessThan(simd_distance(try drawn(cornerOffset(of: size), of: "a", in: controller), hand), 1e-4)
            }
            controller.endHandMoves()
            XCTAssertNil(controller.sizeInHand)
            XCTAssertEqual(controller.window(for: "a")?.size, size)
            XCTAssertEqual(try XCTUnwrap(controller.window(for: "a")).localPosition, start.localPosition, "Resizing moved it")
        }
    }
}
