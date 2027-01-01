import CoreGraphics
import Foundation
import XCTest
import RealityKit
import simd
@testable import TightbeamTunerVision

final class VisionSpatialTests: XCTestCase {

    // MARK: - Hand Fixture Helpers

    private func makeOpenPalm(
        wrist: SIMD3<Float>,
        scale: Float = 0.09
    ) -> HandJointSample {
        let palm = wrist + SIMD3<Float>(0, scale * 0.55, 0)
        return HandJointSample(
            wrist: wrist,
            palmCenter: palm,
            indexKnuckle: wrist + SIMD3<Float>(-scale * 0.30, scale * 0.98, 0),
            indexTip: wrist + SIMD3<Float>(-scale * 0.32, scale * 1.92, 0),
            middleKnuckle: wrist + SIMD3<Float>(0, scale, 0),
            middleTip: wrist + SIMD3<Float>(0, scale * 2.02, 0),
            ringKnuckle: wrist + SIMD3<Float>(scale * 0.28, scale * 0.95, 0),
            ringTip: wrist + SIMD3<Float>(scale * 0.30, scale * 1.88, 0),
            littleKnuckle: wrist + SIMD3<Float>(scale * 0.52, scale * 0.85, 0),
            littleTip: wrist + SIMD3<Float>(scale * 0.55, scale * 1.65, 0)
        )
    }

    private func makeClosedFist(
        wrist: SIMD3<Float>,
        scale: Float = 0.09,
        looseness: Float = 1.0
    ) -> HandJointSample {
        let palm = wrist + SIMD3<Float>(0, scale * 0.55, 0)
        let zCurl = scale * 0.32 * looseness
        return HandJointSample(
            wrist: wrist,
            palmCenter: palm,
            indexKnuckle: wrist + SIMD3<Float>(-scale * 0.30, scale * 0.98, 0),
            indexTip: palm + SIMD3<Float>(-scale * 0.22 * looseness, scale * 0.12 * looseness, zCurl),
            middleKnuckle: wrist + SIMD3<Float>(0, scale, 0),
            middleTip: palm + SIMD3<Float>(0, scale * 0.10 * looseness, zCurl),
            ringKnuckle: wrist + SIMD3<Float>(scale * 0.28, scale * 0.95, 0),
            ringTip: palm + SIMD3<Float>(scale * 0.20 * looseness, scale * 0.08 * looseness, zCurl),
            littleKnuckle: wrist + SIMD3<Float>(scale * 0.52, scale * 0.85, 0),
            littleTip: palm + SIMD3<Float>(scale * 0.36 * looseness, scale * 0.04 * looseness, zCurl)
        )
    }

    private func makePinch(
        wrist: SIMD3<Float>,
        scale: Float = 0.09,
        othersCurled: Bool = false
    ) -> HandJointSample {
        let palm = wrist + SIMD3<Float>(0, scale * 0.55, 0)
        let others = othersCurled ? makeClosedFist(wrist: wrist, scale: scale) : makeOpenPalm(wrist: wrist, scale: scale)
        let pinchPoint = wrist + SIMD3<Float>(-scale * 0.26, scale * 1.35, scale * 0.25)
        return HandJointSample(
            wrist: wrist,
            palmCenter: palm,
            indexKnuckle: wrist + SIMD3<Float>(-scale * 0.30, scale * 0.98, 0),
            indexTip: pinchPoint + SIMD3<Float>(0.004, 0.004, 0),
            middleKnuckle: wrist + SIMD3<Float>(0, scale, 0),
            middleTip: others.middleTip,
            ringKnuckle: wrist + SIMD3<Float>(scale * 0.28, scale * 0.95, 0),
            ringTip: others.ringTip,
            littleKnuckle: wrist + SIMD3<Float>(scale * 0.52, scale * 0.85, 0),
            littleTip: others.littleTip
        )
    }

    /// Fingers half curled, as they hang when the hand rests.
    private func makeRestingHand(wrist: SIMD3<Float>, scale: Float = 0.09) -> HandJointSample {
        let palm = wrist + SIMD3<Float>(0, scale * 0.55, 0)
        let open = makeOpenPalm(wrist: wrist, scale: scale)
        let tips = [-0.26, 0, 0.22, 0.42].map { (x: Float) in palm + SIMD3(scale * x, scale * 0.45, scale * 0.6) }
        return HandJointSample(
            wrist: wrist, palmCenter: palm,
            indexKnuckle: open.indexKnuckle, indexTip: tips[0],
            middleKnuckle: open.middleKnuckle, middleTip: tips[1],
            ringKnuckle: open.ringKnuckle, ringTip: tips[2],
            littleKnuckle: open.littleKnuckle, littleTip: tips[3]
        )
    }

    private func makeHeadTransform(
        position: SIMD3<Float> = .zero,
        yawRadians: Float = 0
    ) -> simd_float4x4 {
        var matrix = simd_float4x4(simd_quatf(angle: yawRadians, axis: SIMD3<Float>(0, 1, 0)))
        matrix.columns.3 = SIMD4<Float>(position.x, position.y, position.z, 1.0)
        return matrix
    }

    // MARK: - FistDetector Tests

    func testFistDetectorClassifiesClosedFistOpenPalmAndPinch() {
        let detector = FistDetector()
        let wrist = SIMD3<Float>(0, 1.1, -0.45)

        let fist = makeClosedFist(wrist: wrist)
        let relaxedFist = makeClosedFist(wrist: wrist, looseness: 1.25)
        let palm = makeOpenPalm(wrist: wrist)
        let pinch = makePinch(wrist: wrist)

        XCTAssertTrue(detector.isClosedFist(fist), "Standard closed fist must be detected")
        XCTAssertTrue(detector.isClosedFist(relaxedFist), "Natural slightly relaxed fist must still be detected")
        XCTAssertFalse(detector.isClosedFist(palm), "Open palm must not be classified as a fist")
        XCTAssertFalse(detector.isClosedFist(pinch), "Pinch gesture must not trigger fist detection")
    }

    func testFistDetectorIsScaleInvariantAndRejectsSingleCurledFinger() {
        let detector = FistDetector()
        let wrist = SIMD3<Float>(0.2, 1.0, -0.5)

        XCTAssertTrue(detector.isClosedFist(makeClosedFist(wrist: wrist, scale: 0.065)))
        XCTAssertTrue(detector.isClosedFist(makeClosedFist(wrist: wrist, scale: 0.125)))
        XCTAssertFalse(detector.isClosedFist(makeOpenPalm(wrist: wrist, scale: 0.065)))

        let palm = makeOpenPalm(wrist: wrist)
        let oneCurledFinger = HandJointSample(
            wrist: palm.wrist,
            palmCenter: palm.palmCenter,
            indexKnuckle: palm.indexKnuckle,
            indexTip: palm.palmCenter + SIMD3<Float>(0, 0.01, 0.01),
            middleKnuckle: palm.middleKnuckle,
            middleTip: palm.middleTip,
            ringKnuckle: palm.ringKnuckle,
            ringTip: palm.ringTip,
            littleKnuckle: palm.littleKnuckle,
            littleTip: palm.littleTip
        )
        XCTAssertFalse(detector.isClosedFist(oneCurledFinger))
    }

    // MARK: - TwoHandTurntableGesture Tests

    /// Both fists at the given points, as the gesture sees them.
    private func fists(_ left: SIMD3<Float>, _ right: SIMD3<Float>) -> TwoHandInput {
        TwoHandInput(leftHand: makeClosedFist(wrist: left), rightHand: makeClosedFist(wrist: right))
    }

    /// The pair of fists turned by `angle` about +Y around the point between them.
    private func turned(
        _ pair: (left: SIMD3<Float>, right: SIMD3<Float>),
        by angle: Float
    ) -> (left: SIMD3<Float>, right: SIMD3<Float>) {
        let center = (pair.left + pair.right) * 0.5
        let turn = simd_quatf(angle: angle, axis: SIMD3<Float>(0, 1, 0))
        return (center + turn.act(pair.left - center), center + turn.act(pair.right - center))
    }

    private let grabPair = (left: SIMD3<Float>(-0.2, 1.1, -0.45), right: SIMD3<Float>(0.2, 1.1, -0.45))

    func testTwoHandTurntableNeedsBothFistsAndStartsWithoutAJump() {
        var gesture = TwoHandTurntableGesture()

        let singleLeft = gesture.update(TwoHandInput(
            leftHand: makeClosedFist(wrist: grabPair.left),
            rightHand: makeOpenPalm(wrist: grabPair.right)
        ))
        XCTAssertEqual(singleLeft, .released)

        let engage = gesture.update(fists(grabPair.left, grabPair.right))
        XCTAssertEqual(engage, TurntableGestureUpdate(isEngaged: true, rotation: 0, separationScale: 1))

        let release = gesture.update(TwoHandInput(
            leftHand: makeClosedFist(wrist: grabPair.left),
            rightHand: makeOpenPalm(wrist: grabPair.right)
        ))
        XCTAssertEqual(release, .released)
    }

    func testTwistingTheFistsTurnsTheTurntableOneToOneInTheSameDirection() {
        for angleDegrees: Float in [20, -35] {
            var gesture = TwoHandTurntableGesture()
            _ = gesture.update(fists(grabPair.left, grabPair.right))
            // In small steps, as tracking reports it.
            var update = TurntableGestureUpdate.released
            for step in 1...10 {
                let pair = turned(grabPair, by: angleDegrees * .pi / 180 * Float(step) / 10)
                update = gesture.update(fists(pair.left, pair.right))
            }
            XCTAssertTrue(update.isEngaged)
            XCTAssertEqual(update.rotation, angleDegrees * .pi / 180, accuracy: 1e-4)
            XCTAssertEqual(update.separationScale, 1, accuracy: 1e-4)
        }

        // The spindle is the point between the fists wherever they are: twisting off to one side
        // of the head and low down turns the table just the same.
        var gesture = TwoHandTurntableGesture()
        let offside = (left: SIMD3<Float>(0.3, 0.8, -0.2), right: SIMD3<Float>(0.6, 0.8, -0.5))
        _ = gesture.update(fists(offside.left, offside.right))
        let pair = turned(offside, by: 0.4)
        XCTAssertEqual(gesture.update(fists(pair.left, pair.right)).rotation, 0.4, accuracy: 1e-4)
    }

    func testTheTurnKeepsCountingPastHalfATurn() {
        var gesture = TwoHandTurntableGesture()
        _ = gesture.update(fists(grabPair.left, grabPair.right))
        var update = TurntableGestureUpdate.released
        for step in 1...24 {
            let pair = turned(grabPair, by: 240 * .pi / 180 * Float(step) / 24)
            update = gesture.update(fists(pair.left, pair.right))
        }
        XCTAssertEqual(update.rotation, 240 * .pi / 180, accuracy: 1e-3)
    }

    func testMovingTheFistsWithoutTwistingDoesNotTurn() {
        let moves: [SIMD3<Float>] = [
            SIMD3(0.3, 0, 0),      // sideways
            SIMD3(0, 0.25, 0),     // raised
            SIMD3(0, -0.3, 0),     // lowered
            SIMD3(0, 0, -0.2),     // pushed forward
            SIMD3(-0.25, 0.1, 0.15) // all at once
        ]
        for move in moves {
            var gesture = TwoHandTurntableGesture()
            _ = gesture.update(fists(grabPair.left, grabPair.right))
            var update = TurntableGestureUpdate.released
            for step in 1...5 {
                let offset = move * Float(step) / 5
                update = gesture.update(fists(grabPair.left + offset, grabPair.right + offset))
            }
            XCTAssertTrue(update.isEngaged)
            XCTAssertEqual(update.rotation, 0, accuracy: 1e-5, "move \(move)")
            XCTAssertEqual(update.separationScale, 1, accuracy: 1e-5, "move \(move)")
        }

        // Raising one fist above the other is not a turn about a vertical axis either.
        var gesture = TwoHandTurntableGesture()
        _ = gesture.update(fists(grabPair.left, grabPair.right))
        let tilted = gesture.update(fists(grabPair.left, grabPair.right + SIMD3(0, 0.15, 0)))
        XCTAssertEqual(tilted.rotation, 0, accuracy: 1e-5)
    }

    func testSpreadingTheFistsScalesByTheSeparationSinceTheGrab() {
        var gesture = TwoHandTurntableGesture()
        _ = gesture.update(fists(grabPair.left, grabPair.right)) // 0.4 m apart
        let apart = gesture.update(fists(grabPair.left - SIMD3(0.1, 0, 0), grabPair.right + SIMD3(0.1, 0, 0)))
        XCTAssertEqual(apart.separationScale, 1.5, accuracy: 1e-4)
        XCTAssertEqual(apart.rotation, 0, accuracy: 1e-5)
        let together = gesture.update(fists(grabPair.left + SIMD3(0.1, 0, 0), grabPair.right - SIMD3(0.1, 0, 0)))
        XCTAssertEqual(together.separationScale, 0.5, accuracy: 1e-4)

        // Twisting and spreading at once gives both.
        let pair = turned((grabPair.left - SIMD3(0.05, 0, 0), grabPair.right + SIMD3(0.05, 0, 0)), by: -0.3)
        let both = gesture.update(fists(pair.left, pair.right))
        XCTAssertEqual(both.rotation, -0.3, accuracy: 1e-4)
        XCTAssertEqual(both.separationScale, 1.25, accuracy: 1e-4)

        // Opening a hand and grabbing again starts a new grab from the new spread.
        _ = gesture.update(TwoHandInput(leftHand: makeOpenPalm(wrist: pair.left), rightHand: makeClosedFist(wrist: pair.right)))
        let regrab = gesture.update(fists(pair.left, pair.right))
        XCTAssertEqual(regrab, TurntableGestureUpdate(isEngaged: true, rotation: 0, separationScale: 1))
    }

    @MainActor
    func testGrabTurnsAndScalesEveryWindowAboutTheUser() throws {
        /// How far round from the vertical line through the middle of the level.
        func across(_ point: SIMD3<Float>, _ level: SIMD3<Float>) -> Float { hypot(point.x - level.x, point.z - level.z) }
        let controller = SpatialTurntableController()
        let head = makeHeadTransform(position: SIMD3(0.3, 1.4, -0.2), yawRadians: 0.5)
        // The middle of the level rows rest at.
        let level = controller.levelPoint(around: SIMD3(0.3, 1.4, -0.2))
        controller.arrangeAroundHead(agentIDs: ["a", "b", "c"], headTransform: head)
        controller.applyManualTurntableDelta(0.7, headTransform: head)
        settle(controller)
        let before = Dictionary(uniqueKeysWithValues: controller.windows.map { ($0.agentID, controller.worldPosition(for: $0)) })

        XCTAssertFalse(controller.isTurntableGrabbed)
        controller.beginTwoHandGrab(headTransform: head)
        XCTAssertTrue(controller.isTurntableGrabbed)

        let angle: Float = 25 * .pi / 180
        let turn = simd_quatf(angle: angle, axis: SIMD3<Float>(0, 1, 0))
        controller.updateTwoHandGrab(rotation: angle, separationScale: 1.6, headTransform: head)
        settle(controller)
        for window in controller.windows {
            let start = try XCTUnwrap(before[window.agentID])
            let expected = SpatialTurntableController.pushed(level + turn.act(start - level), by: 1.6, about: level)
            let now = controller.worldPosition(for: window)
            XCTAssertEqual(simd_distance(now, expected), 0, accuracy: 1e-4)
            XCTAssertEqual(across(now, level), across(start, level) * 1.6, accuracy: 1e-4)
            XCTAssertEqual(now.y, start.y, accuracy: 1e-4, "The zoom moved a window up or down")
        }

        // Back to where the grab began puts every window back exactly.
        controller.updateTwoHandGrab(rotation: 0, separationScale: 1, headTransform: head)
        settle(controller)
        for window in controller.windows {
            XCTAssertEqual(simd_distance(controller.worldPosition(for: window), try XCTUnwrap(before[window.agentID])), 0, accuracy: 1e-4)
        }

        // Pulling in hard stops each window at the head clearance, giving a little while the fists hold
        // it there, and spreading again from there restores the proportions from the grab at once.
        controller.updateTwoHandGrab(rotation: 0, separationScale: 0.05, headTransform: head)
        settle(controller)
        let given = controller.windows.map { across(controller.worldPosition(for: $0), level) }
        XCTAssertGreaterThan(given.min()!, 0.95 * SpatialTurntableController.headClearance)
        controller.updateTwoHandGrab(rotation: 0, separationScale: 0.05 * exp(SpatialTurntableController.longestOverpull), headTransform: head)
        settle(controller)
        for window in controller.windows {
            XCTAssertEqual(
                across(controller.worldPosition(for: window), level),
                SpatialTurntableController.headClearance,
                accuracy: 1e-4
            )
            XCTAssertEqual(controller.worldPosition(for: window).y, try XCTUnwrap(before[window.agentID]).y, accuracy: 1e-4)
        }
        controller.updateTwoHandGrab(rotation: 0, separationScale: 0.05 * exp(SpatialTurntableController.longestOverpull) * 2, headTransform: head)
        settle(controller)
        for window in controller.windows {
            let start = try XCTUnwrap(before[window.agentID])
            let out = 2 * SpatialTurntableController.headClearance / across(start, level)
            let expected = SpatialTurntableController.pushed(start, by: out, about: level)
            XCTAssertEqual(simd_distance(controller.worldPosition(for: window), expected), 0, accuracy: 1e-4)
        }

        // Letting go leaves everything where it is; a later grab starts from there.
        let released = controller.windows.map { controller.worldPosition(for: $0) }
        controller.endTwoHandGrab()
        XCTAssertFalse(controller.isTurntableGrabbed)
        XCTAssertEqual(controller.windows.map { controller.worldPosition(for: $0) }, released)
        controller.beginTwoHandGrab(headTransform: head)
        controller.updateTwoHandGrab(rotation: 0, separationScale: 1, headTransform: head)
        settle(controller)
        for (window, position) in zip(controller.windows, released) {
            XCTAssertEqual(simd_distance(controller.worldPosition(for: window), position), 0, accuracy: 1e-4)
        }
    }

    @MainActor
    func testTwistingTheFistsTurnsTheWindowsTheSameWayAsTheFists() throws {
        // Seen from above, turning the fists clockwise (right fist toward the user, left fist away)
        // carries the window in front of the user to the right, like the far side of a turntable.
        var gesture = TwoHandTurntableGesture()
        _ = gesture.update(fists(grabPair.left, grabPair.right))
        let clockwise = gesture.update(fists(
            grabPair.left + SIMD3(0, 0, -0.05),
            grabPair.right + SIMD3(0, 0, 0.05)
        ))
        XCTAssertLessThan(clockwise.rotation, 0)

        let controller = SpatialTurntableController()
        let head = makeHeadTransform(position: SIMD3(0, 1.4, 0))
        controller.arrangeAroundHead(agentIDs: ["front"], headTransform: head)
        let front = try XCTUnwrap(controller.window(for: "front"))
        XCTAssertEqual(controller.worldPosition(for: front).x, 0, accuracy: 1e-4)
        controller.beginTwoHandGrab(headTransform: head)
        controller.updateTwoHandGrab(rotation: clockwise.rotation, separationScale: 1, headTransform: head)
        settle(controller)
        XCTAssertGreaterThan(controller.worldPosition(for: try XCTUnwrap(controller.window(for: "front"))).x, 0.1)
    }

    /// Turns the fists at `speed` radians per second for `duration` seconds at 90 frames a second,
    /// optionally holds them still, then opens the right hand. Returns the release update.
    private func flick(speed: Float, duration: Double, holdStill: Double = 0) -> TurntableGestureUpdate {
        var gesture = TwoHandTurntableGesture()
        let frame = 1.0 / 90
        var time = 0.0
        _ = gesture.update(TwoHandInput(leftHand: makeClosedFist(wrist: grabPair.left), rightHand: makeClosedFist(wrist: grabPair.right), timestamp: time))
        var angle: Float = 0
        while time < duration + holdStill - frame / 2 {
            time += frame
            if time <= duration + frame / 2 { angle = speed * Float(time) }
            let pair = turned(grabPair, by: angle)
            _ = gesture.update(TwoHandInput(leftHand: makeClosedFist(wrist: pair.left), rightHand: makeClosedFist(wrist: pair.right), timestamp: time))
        }
        let pair = turned(grabPair, by: angle)
        return gesture.update(TwoHandInput(leftHand: makeClosedFist(wrist: pair.left), rightHand: makeOpenPalm(wrist: pair.right), timestamp: time + frame))
    }

    func testOpeningTheFistsWhileTurningReportsTheTurningSpeed() {
        let release = flick(speed: 2.0, duration: 0.4)
        XCTAssertFalse(release.isEngaged)
        XCTAssertEqual(release.releaseAngularVelocity, 2.0, accuracy: 0.02)
        XCTAssertEqual(flick(speed: -1.2, duration: 0.3).releaseAngularVelocity, -1.2, accuracy: 0.02)
        // Fists that stopped before opening do not throw the turntable.
        XCTAssertEqual(flick(speed: 2.0, duration: 0.4, holdStill: 0.2).releaseAngularVelocity, 0, accuracy: 1e-5)
    }

    /// Turns the fists steadily at `speed` radians per second for `seconds`, at 90 frames a second,
    /// with the fists `scale` times as far apart as at the grab, stepping the turntable each frame.
    @MainActor
    private func turnFists(_ controller: SpatialTurntableController, head: simd_float4x4, speed: Float, seconds: Float, scale: Float = 1) {
        var time: Float = 0
        while time < seconds - 1e-4 {
            time += 1.0 / 90
            controller.updateTwoHandGrab(rotation: speed * time, separationScale: scale, headTransform: head)
            controller.step(deltaTime: 1.0 / 90)
        }
    }

    /// Runs the turntable for `seconds` at 90 frames a second with nothing new from the fists.
    @MainActor
    private func settle(_ controller: SpatialTurntableController, seconds: Float = 3) {
        for _ in 0..<Int(seconds * 90) { controller.step(deltaTime: 1.0 / 90) }
    }

    @MainActor
    func testTurntableChasesTheFistsOnASpringAndSettles() throws {
        let controller = SpatialTurntableController()
        XCTAssertEqual(controller.grabSpringStiffness, ImmersiveFollowSpring.turntable.defaultStiffness)
        let head = makeHeadTransform(position: SIMD3(0.2, 1.4, -0.1))
        let level = controller.levelPoint(around: SIMD3(0.2, 1.4, -0.1))
        controller.arrangeAroundHead(agentIDs: ["a", "b", "c"], headTransform: head)
        let startBearing = controller.bearing("a", from: head)
        func turned() -> Float { startBearing - controller.bearing("a", from: head) }
        let startDistances = controller.windows.map { simd_distance(controller.worldPosition(for: $0), level) }

        // The fists jump a quarter turn and twice as far apart: nothing moves until the spring steps,
        // then the turntable swings after them.
        controller.beginTwoHandGrab(headTransform: head)
        controller.updateTwoHandGrab(rotation: 0.5, separationScale: 2, headTransform: head)
        XCTAssertEqual(turned(), 0)
        controller.step(deltaTime: 1.0 / 90)
        XCTAssertGreaterThan(turned(), 0)
        XCTAssertLessThan(turned(), 0.05, "the turntable lags the fists")

        // It overshoots only slightly, as the search field's spring does, then settles on the fists.
        var most: Float = 0
        for _ in 0..<270 {
            controller.step(deltaTime: 1.0 / 90)
            most = max(most, turned())
        }
        XCTAssertGreaterThan(most, 0.5)
        XCTAssertLessThan(most, 0.5 * 1.08)
        XCTAssertEqual(turned(), 0.5, accuracy: 1e-4)
        // Every window moved with it: twice as far out, turned about the head together.
        for (window, distance) in zip(controller.windows, startDistances) {
            XCTAssertEqual(simd_distance(controller.worldPosition(for: window), level), distance * 2, accuracy: 1e-3)
        }

        // A tighter setting catches up sooner.
        let loose = SpatialTurntableController(), tight = SpatialTurntableController()
        for (c, stiffness) in [(loose, Float(6)), (tight, Float(24))] {
            c.grabSpringStiffness = stiffness
            c.arrangeAroundHead(agentIDs: ["a"], headTransform: head)
            c.beginTwoHandGrab(headTransform: head)
            c.updateTwoHandGrab(rotation: 0.5, separationScale: 1, headTransform: head)
            for _ in 0..<9 { c.step(deltaTime: 1.0 / 90) }
        }
        XCTAssertLessThan(tight.bearing("a", from: head), loose.bearing("a", from: head))
    }

    @MainActor
    func testReleasedTurnHandsTheSpringsSpeedToTheCoastWithoutAJump() throws {
        let controller = SpatialTurntableController()
        let head = makeHeadTransform(position: SIMD3(0.2, 1.4, -0.1))
        /// How far over the floor each window is from the user.
        func distances() -> [Float] { controller.windows.map { hypot(controller.worldPosition(for: $0).x - 0.2, controller.worldPosition(for: $0).z + 0.1) } }
        controller.arrangeAroundHead(agentIDs: ["a", "b"], headTransform: head)
        let startDistances = distances()
        let startBearing = controller.bearing("a", from: head)
        func turned() -> Float { startBearing - controller.bearing("a", from: head) }
        controller.beginTwoHandGrab(headTransform: head)
        // The fists turn steadily and spread; the turntable follows a little behind.
        turnFists(controller, head: head, speed: 1.5, seconds: 0.6, scale: 1.4)
        XCTAssertLessThan(turned(), 1.5 * 0.6, "still behind the fists")
        let yawAtRelease = turned()
        let positionsAtRelease = controller.windows.map { controller.worldPosition(for: $0) }

        controller.endTwoHandGrab()
        XCTAssertFalse(controller.isTurntableGrabbed)
        // The coast takes over at the spring's own speed, which had caught up with the fists'.
        XCTAssertEqual(controller.coastAngularVelocity, 1.5, accuracy: 0.05)
        // Nothing jumps at the hand-off.
        XCTAssertEqual(turned(), yawAtRelease)
        XCTAssertEqual(controller.windows.map { controller.worldPosition(for: $0) }, positionsAtRelease)
        controller.step(deltaTime: 1.0 / 90)
        XCTAssertEqual(turned() - yawAtRelease, controller.coastAngularVelocity / 90, accuracy: 0.003)

        // Speed falls by iOS's 0.998 per millisecond until it rests.
        let releaseSpeed = controller.coastAngularVelocity
        controller.step(deltaTime: 0.1)
        XCTAssertEqual(controller.coastAngularVelocity, releaseSpeed * Float(pow(0.998, 100.0)), accuracy: 1e-3)
        var previousSpeed = controller.coastAngularVelocity
        var seconds: Float = 0.1
        while controller.coastAngularVelocity != 0 && seconds < 10 {
            controller.step(deltaTime: 1.0 / 90)
            seconds += 1.0 / 90
            XCTAssertLessThan(abs(controller.coastAngularVelocity), abs(previousSpeed) + 1e-6)
            previousSpeed = controller.coastAngularVelocity
        }
        XCTAssertEqual(controller.coastAngularVelocity, 0, "the coast comes to rest")
        XCTAssertLessThan(seconds, 5)
        // A coast covers about half a second's worth of its release speed, in the turn's direction.
        XCTAssertEqual(turned() - yawAtRelease, 0.75, accuracy: 0.05)
        // The push had all but caught up with the still spread, so it hardly coasts, and the
        // windows kept moving together.
        XCTAssertFalse(controller.isTurntableManipulated)
        let scales = zip(distances(), startDistances).map { $0 / $1 }
        for scale in scales {
            XCTAssertEqual(scale, 1.4, accuracy: 0.02)
            XCTAssertEqual(scale, scales[0], accuracy: 1e-4)
        }
    }

    @MainActor
    func testStillFistsLetGoWithoutACoast() {
        let controller = SpatialTurntableController()
        let head = makeHeadTransform(position: SIMD3(0, 1.4, 0))
        controller.arrangeAroundHead(agentIDs: ["a"], headTransform: head)
        func bearing() -> Float { controller.bearing("a", from: head) }
        controller.beginTwoHandGrab(headTransform: head)
        turnFists(controller, head: head, speed: 1, seconds: 0.4)
        settle(controller, seconds: 2) // the fists hold still and the turntable catches up
        let held = bearing()
        controller.endTwoHandGrab()
        XCTAssertEqual(controller.coastAngularVelocity, 0)
        settle(controller, seconds: 1)
        XCTAssertEqual(bearing(), held)
    }

    @MainActor
    func testGrabbingAgainCatchesTheCoast() {
        let controller = SpatialTurntableController()
        let head = makeHeadTransform(position: SIMD3(0, 1.4, 0))
        controller.arrangeAroundHead(agentIDs: ["a"], headTransform: head)
        func bearing() -> Float { controller.bearing("a", from: head) }
        controller.beginTwoHandGrab(headTransform: head)
        turnFists(controller, head: head, speed: -2, seconds: 0.4)
        controller.endTwoHandGrab()
        controller.step(deltaTime: 0.05)
        XCTAssertNotEqual(controller.coastAngularVelocity, 0)
        controller.beginTwoHandGrab(headTransform: head)
        XCTAssertEqual(controller.coastAngularVelocity, 0)
        let caught = bearing()
        controller.step(deltaTime: 0.05)
        XCTAssertEqual(bearing(), caught)
        // Letting go with still fists leaves it there.
        controller.endTwoHandGrab()
        controller.step(deltaTime: 0.05)
        XCTAssertEqual(bearing(), caught)

        // A tap on an edge indicator, or a rotate button, takes over from a coast too.
        controller.beginTwoHandGrab(headTransform: head)
        turnFists(controller, head: head, speed: 2, seconds: 0.4)
        controller.endTwoHandGrab()
        XCTAssertNotEqual(controller.coastAngularVelocity, 0)
        controller.applyManualTurntableDelta(0.1, headTransform: head)
        XCTAssertEqual(controller.coastAngularVelocity, 0)
    }

    func testTwoHandTurntableInhibitedWhileDraggingIndividualWindow() {
        var gesture = TwoHandTurntableGesture()
        let left = makeClosedFist(wrist: SIMD3<Float>(-0.22, 1.1, -0.45))
        let right = makeClosedFist(wrist: SIMD3<Float>(0.22, 1.1, -0.45))

        let engaged = gesture.update(TwoHandInput(leftHand: left, rightHand: right))
        XCTAssertTrue(engaged.isEngaged)

        let inhibited = gesture.update(TwoHandInput(
            leftHand: left,
            rightHand: right,
            isDraggingIndividualWindow: true
        ))
        XCTAssertFalse(inhibited.isEngaged)
        XCTAssertEqual(inhibited, .released)
    }

    func testOnlyTwoClosedFistsGrabTheTurntable() {
        let raised = (left: SIMD3<Float>(-0.2, 0.95, -0.4), right: SIMD3<Float>(0.2, 0.95, -0.4))
        let low = (left: SIMD3<Float>(-0.12, 0.62, -0.25), right: SIMD3<Float>(0.12, 0.62, -0.25))

        func grabs(_ left: HandJointSample, _ right: HandJointSample) -> Bool {
            var gesture = TwoHandTurntableGesture()
            return gesture.update(TwoHandInput(leftHand: left, rightHand: right)).isEngaged
        }
        for curled in [false, true] {
            XCTAssertFalse(grabs(
                makePinch(wrist: raised.left, othersCurled: curled),
                makePinch(wrist: raised.right, othersCurled: curled)
            ))
        }
        XCTAssertFalse(grabs(makeRestingHand(wrist: raised.left), makeRestingHand(wrist: raised.right)))
        // An open hand, as held up for the arm list, never grabs, alone or with a fist.
        XCTAssertFalse(grabs(makeOpenPalm(wrist: raised.left), makeOpenPalm(wrist: raised.right)))
        XCTAssertFalse(grabs(makeOpenPalm(wrist: raised.left), makeClosedFist(wrist: raised.right)))
        XCTAssertFalse(grabs(makeClosedFist(wrist: raised.left), makeOpenPalm(wrist: raised.right)))
        XCTAssertTrue(grabs(makeClosedFist(wrist: low.left), makeClosedFist(wrist: low.right)))
        XCTAssertTrue(grabs(makeClosedFist(wrist: raised.left), makeClosedFist(wrist: raised.right)))
    }

    // MARK: - SpatialTurntableController Tests

    @MainActor
    func testArcPlacementAlternatesRightAndLeftAndFacesCenter() {
        let controller = SpatialTurntableController()
        controller.arrangeAroundHead(agentIDs: ["a0", "a1", "a2", "a3", "a4"], headTransform: matrix_identity_float4x4)

        XCTAssertEqual(controller.windows.count, 5)
        let expectedDegrees: [Float] = [0, 36, -36, 72, -72]

        for (index, window) in controller.windows.enumerated() {
            let expectedAzimuth = expectedDegrees[index] * .pi / 180.0
            let actualAzimuth = SpatialTurntableController.horizontalAzimuth(of: window.localPosition)
            let radius = hypot(window.localPosition.x, window.localPosition.z)

            XCTAssertEqual(radius, SpatialTurntableController.defaultArcRadius, accuracy: 0.001)
            XCTAssertEqual(window.localPosition.y, SpatialTurntableController.defaultEyeHeight - 0.15, accuracy: 0.001)
            XCTAssertEqual(actualAzimuth, expectedAzimuth, accuracy: 0.001)

            // Front face (+Z rotated by localYaw) must point directly back toward the head, here
            // above the turntable's center.
            let frontDir = simd_quatf(angle: window.localYaw, axis: SIMD3<Float>(0, 1, 0))
                .act(SIMD3<Float>(0, 0, 1))
            let toCenter = simd_normalize(SIMD3<Float>(-window.localPosition.x, 0, -window.localPosition.z))
            XCTAssertEqual(simd_dot(frontDir, toCenter), 1.0, accuracy: 0.001)
        }
    }

    @MainActor
    func testIndividualPlacementPreservedAcrossSyncAndMovesWithTurntableRotation() throws {
        let controller = SpatialTurntableController()
        controller.arrangeAroundHead(agentIDs: ["alpha", "beta"], headTransform: matrix_identity_float4x4)

        let originalBeta = try XCTUnwrap(controller.window(for: "beta"))
        // In one row with the others, so that they turn together.
        let customPos = SIMD3<Float>(1.20, 1.47, -0.95)
        controller.moveWindow(agentID: "alpha", toLocalPosition: customPos, headTransform: makeHeadTransform(position: SIMD3(0, 1.35, 0)))

        // Sibling window stays untouched.
        XCTAssertEqual(controller.window(for: "beta")?.localPosition, originalBeta.localPosition)

        // Adding a third window preserves alpha's custom position.
        controller.syncOpenWindows(agentIDs: ["alpha", "beta", "gamma"])
        let alpha = try XCTUnwrap(controller.window(for: "alpha"))
        XCTAssertTrue(alpha.hasCustomPlacement)
        XCTAssertEqual(alpha.localPosition.x, customPos.x, accuracy: 0.001)
        XCTAssertEqual(alpha.localPosition.y, customPos.y, accuracy: 0.001)
        XCTAssertEqual(alpha.localPosition.z, customPos.z, accuracy: 0.001)

        // Rotating turntable by +90 deg swings alpha's world position rigidly around Y.
        controller.applyManualTurntableDelta(.pi / 2.0)
        settle(controller)
        let rotatedWorld = controller.worldPosition(for: try XCTUnwrap(controller.window(for: "alpha")))
        // R_y(+pi/2) maps (x, y, z) -> (z, y, -x).
        XCTAssertEqual(rotatedWorld.x, customPos.z, accuracy: 0.002)
        XCTAssertEqual(rotatedWorld.y, customPos.y, accuracy: 0.002)
        XCTAssertEqual(rotatedWorld.z, -customPos.x, accuracy: 0.002)
    }

    @MainActor
    func testFocusWindowUsesShortestPathWraparoundAndCentersInFrontOfGaze() throws {
        let controller = SpatialTurntableController()
        controller.arrangeAroundHead(agentIDs: ["target"], headTransform: matrix_identity_float4x4)

        // Place target at -170 degrees azimuth while the user looks to +170 degrees.
        let targetAzimuth: Float = -170.0 * .pi / 180.0
        let pos = SpatialTurntableController.arcPosition(
            azimuth: targetAzimuth,
            radius: 1.55,
            height: 1.35
        )
        controller.moveWindow(agentID: "target", toLocalPosition: pos, headTransform: makeHeadTransform(position: SIMD3(0, 1.35, 0)))

        let lookingBack = makeHeadTransform(position: SIMD3(0, 1.35, 0), yawRadians: -170.0 * .pi / 180.0)
        let delta = try XCTUnwrap(controller.focusWindow(agentID: "target", headTransform: lookingBack))
        // Shortest delta from +170° to -170° is +20° (not -340°).
        XCTAssertEqual(delta, 20.0 * .pi / 180.0, accuracy: 0.002)

        // Step smooth damped animation until settled.
        for _ in 0..<180 {
            controller.step(deltaTime: 1.0 / 60.0)
        }
        XCTAssertFalse(controller.isAnimatingFocus)
        XCTAssertEqual(controller.bearing("target", from: lookingBack), 170.0 * .pi / 180.0, accuracy: 0.002)

        // Now turn user head 90 degrees to the right (looking toward +X, yaw = -pi/2) and re-focus.
        let headLookingRight = makeHeadTransform(position: SIMD3<Float>(0, 1.35, 0), yawRadians: -.pi / 2.0)
        _ = controller.focusWindow(agentID: "target", headTransform: headLookingRight)
        for _ in 0..<180 {
            controller.step(deltaTime: 1.0 / 60.0)
        }
        let worldForRightGaze = controller.worldPosition(for: try XCTUnwrap(controller.window(for: "target")))
        XCTAssertEqual(worldForRightGaze.x, 1.55, accuracy: 0.01)
        XCTAssertEqual(worldForRightGaze.z, 0, accuracy: 0.01)
    }

    @MainActor
    func testPanelsGoWhereverTheyAreDraggedExceptOntoTheHead() throws {
        let controller = SpatialTurntableController()
        let head = makeHeadTransform(position: SIMD3<Float>(0, 1.35, 0))
        controller.arrangeAroundHead(agentIDs: ["a"], headTransform: matrix_identity_float4x4)

        for far in [SIMD3<Float>(7, 4, -9), SIMD3<Float>(-0.4, -1, 0.6)] {
            controller.moveWindow(agentID: "a", toLocalPosition: far, headTransform: head)
            XCTAssertEqual(controller.window(for: "a")?.localPosition, far)
        }
        for far in [SIMD3<Float>(7, 4, -9), SIMD3<Float>(-0.4, 0.3, 0.6)] {
            controller.setSpotlightHUDOffset(far)
            XCTAssertEqual(controller.spotlightHUDOffset, far)
        }

        controller.moveWindow(agentID: "a", toLocalPosition: SIMD3(0, 1.35, 0), headTransform: head)
        let window = try XCTUnwrap(controller.window(for: "a"))
        let clearance = SpatialTurntableController.headClearance
        XCTAssertEqual(simd_distance(window.localPosition, SIMD3(0, 1.35, 0)), clearance, accuracy: 1e-4)
        XCTAssertTrue(window.localYaw.isFinite)
        controller.setSpotlightHUDOffset(.zero)
        XCTAssertEqual(simd_length(controller.spotlightHUDOffset), clearance, accuracy: 1e-4)
    }

    @MainActor
    func testEntryPutsTheFirstChatAheadOfTheUserAndFansTheRest() {
        let controller = SpatialTurntableController()
        let head = makeHeadTransform(position: SIMD3<Float>(0.8, 1.2, -0.5), yawRadians: 1.1)
        controller.arrangeAroundHead(agentIDs: ["recent", "second", "third"], headTransform: head)

        let azimuths = controller.windows.map { window in
            let local = head.inverse * SIMD4(controller.worldPosition(for: window), 1)
            return HeadSpace.angles(of: SIMD3(local.x, local.y, local.z)).x * 180 / .pi
        }
        for (azimuth, expected) in zip(azimuths, [Float(0), 36, -36]) {
            XCTAssertEqual(azimuth, expected, accuracy: 0.1)
        }
    }

    @MainActor
    func testFocusCentersTheWindowAfterTheUserWalksAwayFromTheCenter() throws {
        let controller = SpatialTurntableController()
        controller.arrangeAroundHead(agentIDs: ["a", "b", "c"], headTransform: makeHeadTransform(position: SIMD3(0, 1.35, 0)))
        let head = makeHeadTransform(position: SIMD3<Float>(0.9, 1.35, 0.4), yawRadians: -0.7)

        controller.focusWindow(agentID: "c", headTransform: head)
        for _ in 0..<180 { controller.step(deltaTime: 1.0 / 60.0) }

        let window = try XCTUnwrap(controller.window(for: "c"))
        let local = head.inverse * SIMD4(controller.worldPosition(for: window), 1)
        XCTAssertEqual(HeadSpace.angles(of: SIMD3(local.x, local.y, local.z)).x, 0, accuracy: 0.01)
        XCTAssertEqual(local.z, -SpatialTurntableController.defaultArcRadius, accuracy: 0.01)

        // The two-fist grab also turns the windows around where the user is now.
        let distances = controller.windows.map { simd_distance(controller.worldPosition(for: $0), SIMD3(2, 0, 1)) }
        controller.applyManualTurntableDelta(0.8, headTransform: makeHeadTransform(position: SIMD3(2, 0, 1)))
        settle(controller)
        for (window, distance) in zip(controller.windows, distances) {
            XCTAssertEqual(simd_distance(controller.worldPosition(for: window), SIMD3(2, 0, 1)), distance, accuracy: 1e-3)
        }
    }

    // MARK: - Windows Face the Head

    /// The head's horizontal forward direction.
    private func forward(of head: simd_float4x4) -> SIMD3<Float> {
        simd_normalize(SIMD3(-head.columns.2.x, 0, -head.columns.2.z))
    }

    private func eye(of head: simd_float4x4) -> SIMD3<Float> {
        SIMD3(head.columns.3.x, head.columns.3.y, head.columns.3.z)
    }

    /// How far the window's front is turned (yaw) and tilted (pitch) from pointing straight at
    /// `eye`, in radians, and how far its sideways edge leans off level.
    @MainActor
    private func facingError(
        _ controller: SpatialTurntableController, _ agentID: String, eye: SIMD3<Float>
    ) throws -> (yaw: Float, pitch: Float, roll: Float) {
        let window = try XCTUnwrap(controller.window(for: agentID))
        let rotation = SpatialTurntableController.orientation(of: window)
        let normal = rotation.act(SIMD3(0, 0, 1))
        let toEye = simd_normalize(eye - controller.worldPosition(for: window))
        let yaw = SpatialTurntableController.shortestAngleDelta(from: atan2(toEye.x, toEye.z), to: atan2(normal.x, normal.z))
        return (yaw, asin(normal.y) - asin(toEye.y), rotation.act(SIMD3(1, 0, 0)).y)
    }

    @MainActor
    private func assertFaces(
        _ controller: SpatialTurntableController, _ agentID: String, eye: SIMD3<Float>,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let error = try facingError(controller, agentID, eye: eye)
        XCTAssertEqual(error.yaw, 0, accuracy: 1e-3, "\(agentID) yaw", file: file, line: line)
        XCTAssertEqual(error.pitch, 0, accuracy: 1e-3, "\(agentID) pitch", file: file, line: line)
        XCTAssertEqual(error.roll, 0, accuracy: 1e-4, "\(agentID) roll", file: file, line: line)
    }

    /// Opens windows, has the user shift aside and turn them with both fists about where they now
    /// are, and then step sideways again, leaving the turntable's center well off to one side.
    @MainActor
    private func turntableLeftBesideTheUser(agentIDs: [String]) -> (SpatialTurntableController, simd_float4x4) {
        let controller = SpatialTurntableController()
        controller.arrangeAroundHead(agentIDs: agentIDs, headTransform: makeHeadTransform(position: SIMD3(0, 1.35, 0)))
        let shifted = makeHeadTransform(position: SIMD3(0.25, 1.35, 0.1), yawRadians: 0.3)
        controller.beginTwoHandGrab(headTransform: shifted)
        turnFists(controller, head: shifted, speed: 1.2, seconds: 0.5)
        controller.endTwoHandGrab()
        settle(controller)
        XCTAssertEqual(controller.coastAngularVelocity, 0)
        let head = makeHeadTransform(position: SIMD3(-0.35, 1.3, 0.2), yawRadians: -0.4)
        return (controller, head)
    }

    @MainActor
    func testAWindowPlacedStraightAheadFacesTheHeadAfterAnOffCentreTurnAndASidestep() throws {
        let (controller, head) = turntableLeftBesideTheUser(agentIDs: ["a", "b"])
        let centre = controller.turntableOrigin
        XCTAssertGreaterThan(simd_distance(SIMD2(centre.x, centre.z), SIMD2(head.columns.3.x, head.columns.3.z)), 0.4,
                             "the turntable's center is beside the user")

        // Straight ahead at eye level, and straight ahead but above the eyes.
        for (index, world) in [eye(of: head) + forward(of: head) * 1.3,
                               eye(of: head) + forward(of: head) * 1.1 + SIMD3(0, 0.45, 0)].enumerated() {
            let local = controller.turntableWorldTransform.inverse * SIMD4(world, 1)
            controller.moveWindow(agentID: "a", toLocalPosition: SIMD3(local.x, local.y, local.z), headTransform: head)
            try assertFaces(controller, "a", eye: eye(of: head))
            let window = try XCTUnwrap(controller.window(for: "a"))
            // Facing the turntable's center instead, as windows used to, misses the head.
            let centreYaw = atan2(-window.localPosition.x, -window.localPosition.z)
            XCTAssertGreaterThan(abs(SpatialTurntableController.shortestAngleDelta(from: centreYaw, to: window.localYaw)),
                                 5 * .pi / 180)
            if index == 1 { XCTAssertGreaterThan(window.localPitch, 0.2, "tilted down toward the eyes") }
        }

        // Dragged off to the side and low, it still turns and tilts toward the head.
        let aside = eye(of: head) + simd_quatf(angle: 1.2, axis: SIMD3(0, 1, 0)).act(forward(of: head)) * 0.9 - SIMD3(0, 0.5, 0)
        let local = controller.turntableWorldTransform.inverse * SIMD4(aside, 1)
        controller.moveWindow(agentID: "b", toLocalPosition: SIMD3(local.x, local.y, local.z), headTransform: head)
        try assertFaces(controller, "b", eye: eye(of: head))
    }

    @MainActor
    func testANewWindowAppearsAFixedDistanceStraightWhereTheHeadPoints() throws {
        let (controller, head) = turntableLeftBesideTheUser(agentIDs: ["a"])
        // Looking somewhat down, too, from well off the turntable's center.
        let tilted = head * simd_float4x4(simd_quatf(angle: -0.35, axis: SIMD3(1, 0, 0)))
        controller.syncOpenWindows(agentIDs: ["a", "new"], headTransform: tilted)
        // Asking for it in front as it opens, as opening does, does not move it or the turntable.
        controller.focusWindow(agentID: "new", headTransform: tilted)
        XCTAssertFalse(controller.isTurntableManipulated)
        settle(controller)
        let window = try XCTUnwrap(controller.window(for: "new"))
        let inHead = tilted.inverse * SIMD4(controller.worldPosition(for: window), 1)
        XCTAssertEqual(simd_distance(SIMD3(inHead.x, inHead.y, inHead.z), SIMD3(0, 0, -SpatialTurntableController.defaultArcRadius)), 0, accuracy: 1e-3)
        try assertFaces(controller, "new", eye: eye(of: tilted))
    }

    @MainActor
    func testSwingToFrontPutsTheWindowOnTheHeadsForwardRayFacingIt() throws {
        let (controller, placedFrom) = turntableLeftBesideTheUser(agentIDs: ["a", "b", "c"])
        // "c" was put down from where the user stood then.
        let spot = eye(of: placedFrom) + simd_quatf(angle: 2.2, axis: SIMD3(0, 1, 0)).act(forward(of: placedFrom)) * 1.4
            + SIMD3(0, 0.3, 0)
        let local = controller.turntableWorldTransform.inverse * SIMD4(spot, 1)
        controller.moveWindow(agentID: "c", toLocalPosition: SIMD3(local.x, local.y, local.z), headTransform: placedFrom)

        // The user moves again, turned another way, and taps its indicator.
        let head = makeHeadTransform(position: SIMD3(0.6, 1.4, -0.3), yawRadians: 1.3)
        controller.focusWindow(agentID: "c", headTransform: head)
        settle(controller)
        XCTAssertFalse(controller.isAnimatingFocus)

        let window = try XCTUnwrap(controller.window(for: "c"))
        let offset = controller.worldPosition(for: window) - eye(of: head)
        let ahead = simd_normalize(SIMD3(offset.x, 0, offset.z))
        XCTAssertEqual(simd_dot(ahead, forward(of: head)), 1, accuracy: 1e-5, "on the head's forward ray")
        // Every window has turned to face the user where they now are.
        for agentID in ["a", "b", "c"] {
            try assertFaces(controller, agentID, eye: eye(of: head))
        }
    }

    @MainActor
    func testRestoredWindowsFaceTheHeadWhereverTheUserNowIs() throws {
        let (controller, head) = turntableLeftBesideTheUser(agentIDs: ["a", "b"])
        // A window dragged somewhere, closed, and opened again appears in front like any new one.
        let spot = eye(of: head) + forward(of: head) * 1.2 + SIMD3(0.4, -0.2, 0)
        let local = controller.turntableWorldTransform.inverse * SIMD4(spot, 1)
        controller.moveWindow(agentID: "b", toLocalPosition: SIMD3(local.x, local.y, local.z), headTransform: head)
        controller.syncOpenWindows(agentIDs: ["a"], headTransform: head)
        let movedHead = makeHeadTransform(position: SIMD3(0.1, 1.45, 0.5), yawRadians: 0.2)
        controller.syncOpenWindows(agentIDs: ["a", "b"], headTransform: movedHead)
        let restored = try XCTUnwrap(controller.window(for: "b"))
        XCTAssertEqual(simd_distance(controller.worldPosition(for: restored), eye(of: movedHead) + forward(of: movedHead) * SpatialTurntableController.defaultArcRadius), 0, accuracy: 1e-4)
        try assertFaces(controller, "b", eye: eye(of: movedHead))

        // A window left on an earlier visit goes back to its saved place in the space, facing the
        // user, as the Immersive Space puts it back.
        let saved = SIMD3<Float>(-1.1, 1.7, -0.6)
        let savedLocal = controller.turntableWorldTransform.inverse * SIMD4(saved, 1)
        controller.moveWindow(agentID: "a", toLocalPosition: SIMD3(savedLocal.x, savedLocal.y, savedLocal.z), headTransform: movedHead)
        XCTAssertEqual(simd_distance(controller.worldPosition(for: try XCTUnwrap(controller.window(for: "a"))), saved), 0, accuracy: 1e-4)
        try assertFaces(controller, "a", eye: eye(of: movedHead))
    }

    @MainActor
    func testEntryArrangementFacesTheHead() throws {
        let controller = SpatialTurntableController()
        let head = makeHeadTransform(position: SIMD3(0.8, 1.2, -0.5), yawRadians: 1.1)
        controller.arrangeAroundHead(agentIDs: ["recent", "second", "third"], headTransform: head)
        for agentID in ["recent", "second", "third"] {
            try assertFaces(controller, agentID, eye: eye(of: head))
        }
    }

    // MARK: - Off-Screen Indicators

    private let head = simd_float4x4(1)

    /// A chat-window-sized panel `degrees` around the head, facing it.
    private func window(
        _ id: String, at degrees: Float, elevation: Float = 0, distance: Float = 1.55
    ) -> PeripheralWindowInput {
        let azimuth = degrees * .pi / 180
        var transform = simd_float4x4(simd_quatf(angle: -azimuth, axis: SIMD3(0, 1, 0)))
        transform.columns.3 = SIMD4(HeadSpace.point(at: SIMD2(azimuth, elevation * .pi / 180), distance: distance), 1)
        return PeripheralWindowInput(
            agentID: id,
            panel: SpatialPanel(transform: transform, lower: SIMD2(-0.31, -0.36), upper: SIMD2(0.31, 0.34))
        )
    }

    private func agentList(atAzimuth degrees: Float) -> SpatialPanel {
        let azimuth = degrees * .pi / 180
        var transform = simd_float4x4(simd_quatf(angle: -azimuth, axis: SIMD3(0, 1, 0)))
        transform.columns.3 = SIMD4(HeadSpace.point(at: SIMD2(azimuth, 0), distance: 1.17), 1)
        // The immersive agent finder: its field, with the list under it.
        return SpatialPanel(transform: transform, lower: SIMD2(-0.125, -0.206), upper: SIMD2(0.125, 0.016))
    }

    private func indicatorRect(_ target: PeripheralIndicatorTarget) -> AngularRect {
        AngularRect(center: target.angles, halfSize: PeripheralIndicatorLayout.indicatorHalfAngles)
    }

    private func assertNoIndicatorsOverlap(_ targets: [PeripheralIndicatorTarget], file: StaticString = #filePath, line: UInt = #line) {
        for (index, target) in targets.enumerated() {
            for other in targets[(index + 1)...] {
                XCTAssertEqual(indicatorRect(target).overlapArea(with: indicatorRect(other)), 0, accuracy: 1e-6,
                               "\(target.agentID) overlaps \(other.agentID)", file: file, line: line)
            }
        }
    }

    func testIndicatorAppearsGraduallyAsItsWindowLeavesTheView() {
        func opacity(_ degrees: Float) -> Float {
            PeripheralIndicatorLayout.layout(windows: [window("a", at: degrees)], agentList: nil, headTransform: head)
                .first?.opacity ?? 0
        }
        XCTAssertEqual(opacity(0), 0)
        XCTAssertEqual(opacity(36), 0)
        XCTAssertEqual(opacity(49), 0.286774, accuracy: 1e-5)
        XCTAssertLessThan(opacity(49), opacity(52))
        XCTAssertEqual(opacity(60), 1)
        XCTAssertEqual(opacity(180), 1)
        XCTAssertEqual(opacity(-60), 1)
    }

    func testAppearanceMovesOnlyTheFadeBoundary() throws {
        let panel = window("high", at: 0, elevation: 34)
        func layout(_ halfAngles: SIMD2<Float>) -> PeripheralIndicatorTarget? {
            PeripheralIndicatorLayout.layout(
                windows: [panel], agentList: nil, headTransform: head, appearanceHalfAngles: halfAngles
            ).first
        }

        let shipped = try XCTUnwrap(layout(PeripheralIndicatorLayout.viewHalfAngles))
        XCTAssertEqual(shipped.opacity, 0.234332, accuracy: 1e-5)
        let sooner = try XCTUnwrap(layout(SIMD2(45, 25) * (.pi / 180)))
        XCTAssertGreaterThan(sooner.opacity, shipped.opacity)
        XCTAssertEqual(sooner.heading, shipped.heading)
        XCTAssertEqual(sooner.angles, shipped.angles)
        XCTAssertNil(layout(SIMD2(45, 36) * (.pi / 180)))
    }

    /// Windows all round and at every height, some behind: each indicator stands at the edge of view in
    /// the direction of its window.
    func testIndicatorsStandAtTheEdgeOfViewTowardTheirWindow() {
        let degree = Float.pi / 180
        let edge = SIMD2(ViewSafeArea.standard.right, ViewSafeArea.standard.top)
        func place(_ azimuth: Float, _ elevation: Float) -> PeripheralIndicatorTarget? {
            PeripheralIndicatorLayout.layout(
                windows: [window("a", at: azimuth, elevation: elevation)], agentList: nil, headTransform: head
            ).first
        }
        for (name, azimuth, elevation, across, up) in [
            ("right", 80, 0, 1, 0), ("up and right", 48, 42, 1, 1), ("up", 0, 60, 0, 1), ("up and left", -48, 42, -1, 1),
            ("left", -80, 0, -1, 0), ("down and left", -48, -42, -1, -1), ("down", 0, -60, 0, -1), ("down and right", 48, -42, 1, -1),
            ("behind on the right", 170, 0, 1, 0), ("behind and above on the left", -170, 45, -1, 1),
        ] as [(String, Float, Float, Float, Float)] {
            let target = place(azimuth, elevation)
            XCTAssertNotNil(target, name)
            guard let target else { continue }
            for (along, wanted, limit) in [(target.angles.x, across, edge.x), (target.angles.y, up, edge.y)] {
                if wanted == 0 {
                    XCTAssertEqual(along, 0, accuracy: degree, name)
                } else {
                    XCTAssertGreaterThan(along * wanted, limit * 0.45, name)
                    XCTAssertLessThanOrEqual(along * wanted, limit + 1e-4, name)
                }
            }
        }
        // A window behind is pointed to by its height, however nearly straight behind it is.
        for azimuth in [95, 140, 179] as [Float] {
            XCTAssertLessThan(simd_distance(place(azimuth, 30)?.angles ?? .zero, place(91, 30)?.angles ?? .zero), 0.5 * degree)
        }
    }

    /// From the smallest to the largest, with top and bottom, or left and right, alike or not, and the
    /// first four those the slower tests go through.
    private static let safeAreas = [ViewSafeArea.standard, .init(top: 8, bottom: 8, sides: 15), .init(top: 30, bottom: 30, sides: 45), .init(top: 8, bottom: 30, sides: 45)]
        + [Float(8), 13, 30].flatMap { top in
            [Float(8), 20, 30].flatMap { bottom in [Float(15), 24, 45].map { ViewSafeArea(top: top, bottom: bottom, sides: $0) } }
        }
        + [ViewSafeArea(top: 18, bottom: 18, left: 15, right: 45), ViewSafeArea(top: 8, bottom: 30, left: 40, right: 20)]

    /// The line round every safe area goes up to its top, bottom and sides and bends nowhere sharply,
    /// and an indicator with the line to itself stands on it right in its window's direction.
    func testTheEdgeLineFollowsTheSafeAreaWithSmoothCorners() {
        let degree = Float.pi / 180
        for area in Self.safeAreas {
            let line = PeripheralEdgeLine(area)
            for step in 0..<720 {
                let direction = SIMD2(cos(Float(step) * .pi / 360), sin(Float(step) * .pi / 360))
                let angles = line.angles(at: line.place(toward: direction))
                XCTAssertLessThan(simd_distance(simd_normalize(angles), direction), 1e-3, "\(area), \(step)")
            }
            let step = line.length / 720, points = (0..<722).map { line.angles(at: Float($0) * step) }
            XCTAssertEqual(points.map(\.x).max()!, area.right, accuracy: 1e-3, "\(area)")
            XCTAssertEqual(points.map(\.x).min()!, -area.left, accuracy: 1e-3, "\(area)")
            XCTAssertEqual(points.map(\.y).max()!, area.top, accuracy: 1e-3, "\(area)")
            XCTAssertEqual(points.map(\.y).min()!, -area.bottom, accuracy: 1e-3, "\(area)")
            for index in 1...720 {
                let before = points[index] - points[index - 1], after = points[index + 1] - points[index]
                XCTAssertEqual(simd_length(after), step, accuracy: 0.02 * step, "\(area): the line jumps")
                let bend = acos(min(simd_dot(simd_normalize(before), simd_normalize(after)), 1))
                XCTAssertLessThan(bend, 1.1 * step / PeripheralIndicatorLayout.cornerRadius + 0.01, "\(area): a sharp corner")
            }
            for (azimuth, elevation) in [(80, 0), (48, 42), (0, 60), (-70, 20), (-48, -42), (5, -60), (-60, -10)] as [(Float, Float)] {
                let target = PeripheralIndicatorLayout.layout(
                    windows: [window("a", at: azimuth, elevation: elevation)], agentList: nil, headTransform: head, safeArea: area
                ).first
                let heading = HeadSpace.point(at: SIMD2(azimuth, elevation) * degree, distance: 1)
                XCTAssertLessThan(
                    simd_distance(target?.angles ?? .zero, line.angles(at: line.place(toward: simd_normalize(SIMD2(heading.x, heading.y))))), 1e-3,
                    "\(area): \(azimuth), \(elevation)"
                )
            }
        }
    }

    /// Thirteen windows all round, more above and below, with the agent bar low, listing matches, or
    /// dragged to the middle of view: in every safe area, however small or lopsided, each indicator is
    /// clear of the others and of the bar, and the head swaying a little never has one going back and forth.
    func testIndicatorsKeepClearOfEachOtherAndTheAgentBarInEverySafeArea() {
        let windows = [
            (48, 42), (2, 60), (-48, 42), (-85, 0), (-48, -42), (2, -62), (48, -42), (85, 0), (160, 25), (-25, 58), (20, -56), (-130, -10), (110, 8),
        ].map { (azimuth: Float, elevation: Float) in window("\(azimuth), \(elevation)", at: azimuth, elevation: elevation) }
        for area in Self.safeAreas {
            for (place, offset, listed) in [
                ("low", SpatialTurntableController.defaultSpotlightHUDOffset, Float(0.012)),
                ("listing matches", SpatialTurntableController.defaultSpotlightHUDOffset, 0.4), ("in the middle", SIMD3(0, 0, -1.1), 0.012),
            ] {
                let name = "\(area), the bar \(place)"
                let bar = SpatialPanel(
                    transform: Transform(rotation: HeadSpace.levelOrientationFacingHead(from: offset, in: head), translation: offset).matrix,
                    lower: SIMD2(-0.162, -0.034), upper: SIMD2(0.162, listed)
                )
                var targets: [PeripheralIndicatorTarget] = [], jumps: [String: Int] = [:]
                for frame in 0..<50 {
                    let sway = simd_float4x4(simd_quatf(angle: 0.004 * sin(Float(frame)), axis: simd_normalize(SIMD3(1, 1, 0))))
                    let last = Dictionary(uniqueKeysWithValues: targets.map { ($0.agentID, $0) })
                    targets = PeripheralIndicatorLayout.layout(windows: windows, agentList: bar, headTransform: sway, safeArea: area, previous: last)
                    XCTAssertEqual(targets.count, windows.count, name)
                    assertNoIndicatorsOverlap(targets)
                    let barInHead = WindowQuad(bar, inHead: sway)
                    for target in targets {
                        let quad = PeripheralIndicatorLayout.quad(at: target.angles, distance: PeripheralIndicatorLayout.distance)
                        let covered = WindowOcclusion.hiddenArea(of: quad, by: barInHead, from: .zero)
                            + WindowOcclusion.hiddenArea(of: barInHead, by: quad, from: .zero)
                        XCTAssertLessThan(covered, 1e-5, "\(name): \(target.agentID) is on the bar")
                        if let place = last[target.agentID]?.angles, simd_distance(target.angles, place) > 3 * .pi / 180 {
                            jumps[target.agentID, default: 0] += 1
                        }
                    }
                }
                // Eight sways each way. The narrowest, with the matches reaching across them, take a move or
                // two to settle.
                XCTAssertLessThanOrEqual(jumps.values.max() ?? 0, 3, "\(name): \(jumps)")
            }
        }
    }

    func testIndicatorsAboveAndBelowKeepClearOfTheAgentBarAndEachOther() {
        // The bar where it starts, with its handle, and several windows below and above.
        let bar = SpatialTurntableController.defaultSpotlightHUDOffset
        let list = SpatialPanel(
            transform: Transform(rotation: HeadSpace.levelOrientationFacingHead(from: bar, in: head), translation: bar).matrix,
            lower: SIMD2(-0.162, -0.034), upper: SIMD2(0.162, 0.012)
        )
        let windows = [-30, -15, 0, 12, 30].flatMap { (azimuth: Float) in
            [window("below \(azimuth)", at: azimuth, elevation: -55), window("above \(azimuth)", at: azimuth, elevation: 55)]
        }
        var targets = PeripheralIndicatorLayout.layout(windows: windows, agentList: list, headTransform: head)
        XCTAssertEqual(targets.count, 10)
        // Once placed they stay, and small movements of the head swap none of them.
        for frame in 0..<60 {
            let tilt = simd_float4x4(simd_quatf(angle: 0.004 * sin(Float(frame)), axis: simd_normalize(SIMD3(1, 1, 0))))
            let last = Dictionary(uniqueKeysWithValues: targets.map { ($0.agentID, $0) })
            targets = PeripheralIndicatorLayout.layout(windows: windows, agentList: list, headTransform: tilt, previous: last)
            guard frame > 5 else { continue }
            for target in targets {
                XCTAssertLessThan(simd_distance(target.angles, last[target.agentID]!.angles), 3 * .pi / 180, "\(target.agentID), frame \(frame)")
            }
        }
        targets = PeripheralIndicatorLayout.layout(
            windows: windows, agentList: list, headTransform: head, previous: Dictionary(uniqueKeysWithValues: targets.map { ($0.agentID, $0) })
        )
        let covered = AngularRect(panel: list, headTransform: head)!
        for target in targets {
            XCTAssertEqual(target.angles.y > 0, target.agentID.hasPrefix("above"), target.agentID)
            XCTAssertEqual(indicatorRect(target).overlapArea(with: covered), 0, accuracy: 1e-5, target.agentID)
        }
        assertNoIndicatorsOverlap(targets)
    }

    func testIndicatorsDrawOverWindowsBehindThem() {
        let edge = ViewSafeArea.standard.right * 180 / .pi
        // In-view windows farther away than the indicators, right where the left and right
        // indicators go.
        let behindLeft = window("behind-left", at: -edge, distance: 1.55)
        let behindRight = window("behind-right", at: edge, distance: 2.4)
        let targets = PeripheralIndicatorLayout.layout(
            windows: [behindLeft, behindRight, window("off-left", at: -90), window("off-right", at: 90)],
            agentList: nil,
            headTransform: head
        )
        XCTAssertEqual(Set(targets.map(\.agentID)), ["off-left", "off-right"])
        let byID = Dictionary(uniqueKeysWithValues: targets.map { ($0.agentID, $0) })
        // They stay exactly where they would be with nothing there, on top of those windows.
        XCTAssertLessThan(simd_distance(byID["off-left"]?.angles ?? .zero, SIMD2(-ViewSafeArea.standard.right, 0)), 1e-4)
        XCTAssertLessThan(simd_distance(byID["off-right"]?.angles ?? .zero, SIMD2(ViewSafeArea.standard.right, 0)), 1e-4)
        let behindRect = AngularRect(panel: behindLeft.panel, headTransform: head)
        XCTAssertGreaterThan(behindRect.map { indicatorRect(byID["off-left"]!).overlapArea(with: $0) } ?? 0, 0)
    }

    func testIndicatorsMoveAsideForWindowsInFrontOfThem() {
        let edge = ViewSafeArea.standard.right * 180 / .pi
        // A window pulled in nearer than the indicators, right where the left indicator goes.
        let front = window("front", at: -edge, distance: 0.9)
        let targets = PeripheralIndicatorLayout.layout(
            windows: [front, window("off-left", at: -90)],
            agentList: nil,
            headTransform: head
        )
        XCTAssertEqual(targets.map(\.agentID), ["off-left"])
        let target = targets[0]
        // Still on its side, moved along the edge clear of the window in front, which covers all of the left.
        XCTAssertEqual(target.side, .left)
        XCTAssertLessThan(target.angles.x, 0)
        let frontRect = AngularRect(panel: front.panel, headTransform: head)
        XCTAssertNotNil(frontRect)
        XCTAssertEqual(frontRect.map { indicatorRect(target).overlapArea(with: $0) } ?? 1, 0, accuracy: 1e-6)
    }

    func testIndicatorsStayApartWhenAWindowInFrontCoversTheirWholeSide() {
        let edge = ViewSafeArea.standard.right * 180 / .pi
        let windows = [window("front", at: edge, distance: 0.85)]
            + (0..<4).map { window("r\($0)", at: 80 + Float($0) * 25) }
        let targets = PeripheralIndicatorLayout.layout(windows: windows, agentList: nil, headTransform: head)
        XCTAssertEqual(targets.count, 4)
        XCTAssertTrue(targets.allSatisfy { $0.side == .right })
        assertNoIndicatorsOverlap(targets)
    }

    @MainActor
    func testIndicatorsKeepClearOfTheExtendedFlameOnANearerWindow() throws {
        let size = CGSize(width: 680, height: 560)
        var transform = head
        transform.columns.3 = SIMD4(-0.36, -0.35, -0.78, 1)
        let layoutBounds = ImmersiveWorkspaceView.chatPanelExtents(for: size)
        let flameBounds = ImmersiveWorkspaceView.chatPanelExtents(
            for: size, haloWidth: CGFloat(FlameSetting.distance.range.upperBound)
        )
        let layoutPanel = SpatialPanel(transform: transform, lower: layoutBounds.lower, upper: layoutBounds.upper)
        let flamePanel = SpatialPanel(transform: transform, lower: flameBounds.lower, upper: flameBounds.upper)
        let offscreen = window("off-left", at: -90)
        let original = PeripheralWindowInput(agentID: "front", panel: layoutPanel)
        let burning = PeripheralWindowInput(agentID: "front", panel: layoutPanel, coveringPanel: flamePanel)

        let before = PeripheralIndicatorLayout.layout(windows: [original, offscreen], agentList: nil, headTransform: head)
        let after = PeripheralIndicatorLayout.layout(windows: [burning, offscreen], agentList: nil, headTransform: head)
        XCTAssertEqual(before.map(\.agentID), ["off-left"])
        XCTAssertEqual(after.map(\.agentID), before.map(\.agentID))
        let oldTarget = try XCTUnwrap(before.first)
        let newTarget = try XCTUnwrap(after.first)
        let flameQuad = WindowQuad(flamePanel, inHead: head)
        func coveredArea(_ target: PeripheralIndicatorTarget) -> Float {
            let flag = PeripheralIndicatorLayout.quad(at: target.angles, distance: target.distance)
            return WindowOcclusion.hiddenArea(of: flag, by: flameQuad, from: .zero)
        }
        XCTAssertGreaterThan(coveredArea(oldTarget), 0)
        XCTAssertEqual(coveredArea(newTarget), 0, accuracy: 1e-6)
        XCTAssertEqual(newTarget.opacity, oldTarget.opacity)
    }

    func testIndicatorsStackUpAndDownTheirSideWithoutOverlapping() {
        // Six windows off to the left and four to the right, all level with the eyes.
        let windows = (0..<6).map { window("l\($0)", at: -70 - Float($0) * 15) }
            + (0..<4).map { window("r\($0)", at: 70 + Float($0) * 15) }
        let list = agentList(atAzimuth: -19)
        let targets = PeripheralIndicatorLayout.layout(windows: windows, agentList: list, headTransform: head)
        XCTAssertEqual(targets.count, 10)
        let edge = ViewSafeArea.standard.right
        for target in targets {
            XCTAssertEqual(target.angles.x, target.side == .left ? -edge : edge, accuracy: PeripheralIndicatorLayout.cornerRadius)
            XCTAssertLessThanOrEqual(abs(target.angles.y), ViewSafeArea.standard.top + 1e-4)
            if let listRect = AngularRect(panel: list, headTransform: head) {
                XCTAssertEqual(indicatorRect(target).overlapArea(with: listRect), 0, accuracy: 1e-6)
            }
        }
        XCTAssertEqual(targets.filter { $0.side == .left }.count, 6)
        assertNoIndicatorsOverlap(targets)
    }

    func testIndicatorsForAFullCircleOfWindowsStayInViewAndApart() {
        let windows = (0..<10).map { window("a\($0)", at: Float($0) * 36) }
        let list = agentList(atAzimuth: -19)
        let targets = PeripheralIndicatorLayout.layout(windows: windows, agentList: list, headTransform: head)
        XCTAssertEqual(targets.count, 7)
        let listRect = AngularRect(panel: list, headTransform: head)
        for target in targets {
            XCTAssertLessThanOrEqual(abs(target.angles.y), ViewSafeArea.standard.top + 1e-4)
            XCTAssertEqual(listRect.map { indicatorRect(target).overlapArea(with: $0) } ?? 0, 0, accuracy: 1e-6)
        }
        assertNoIndicatorsOverlap(targets)
    }

    // MARK: - Fisting

    private func naturalTarget(_ id: String, _ side: PeripheralEdgeSide, elevation degrees: Float, opacity: Float = 1) -> PeripheralIndicatorTarget {
        let x = ViewSafeArea.standard.right * (side == .left ? -1 : 1)
        return PeripheralIndicatorTarget(agentID: id, side: side, angles: SIMD2(x, degrees * .pi / 180), opacity: opacity)
    }

    /// Looks from the left and the right eye, in 3D, at a ring and indicators as they are drawn: the
    /// line is in front of no indicator and no indicator covers another.
    private func checkInFront(
        _ ring: GatherRing, _ places: [(name: String, angles: SIMD2<Float>, distance: Float)], flags: [String: SIMD2<Float>],
        head: simd_float4x4, _ message: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let circle = ring.points(720), halfPiece = circle.count / GatherRingEntity.pieceCount / 2
        let panels = places.map { place -> (name: String, center: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float>) in
            let center = HeadSpace.point(at: place.angles, distance: place.distance), half = flags[place.name]!
            let facing = HeadSpace.levelOrientationFacingHead(from: center, in: head)
            return (place.name, center, facing.act(SIMD3(tan(half.x) * place.distance, 0, 0)), facing.act(SIMD3(0, tan(half.y) * place.distance, 0)))
        }
        for (side, eye) in zip(["left", "right"], [SIMD3<Float>(-0.032, 0, 0), SIMD3(0.032, 0, 0)]) {
            var outlines: [(name: String, corners: [SIMD3<Float>])] = []
            for panel in panels {
                let name = "\(message): \(panel.name) from the \(side) eye"
                let corners = [(-1, -1), (1, -1), (1, 1), (-1, 1)].map { (x: Float, y: Float) in panel.center + panel.right * x + panel.up * y }
                let normal = simd_normalize(simd_cross(panel.right, panel.up))
                var isUnder = false, isDrawnUnder = false
                for (index, point) in circle.enumerated() {
                    // Where the eye sees this bit of the line on the panel, if it does.
                    let reach = simd_dot(panel.center - eye, normal) / simd_dot(point - eye, normal)
                    let place = eye + (point - eye) * reach - panel.center
                    guard reach > 0, abs(simd_dot(place, panel.right)) < simd_length_squared(panel.right),
                          abs(simd_dot(place, panel.up)) < simd_length_squared(panel.up) else { continue }
                    isUnder = isUnder || reach > 1
                    // See-through things are drawn the furthest first, going by the middle of each.
                    // This bit may be anywhere along the piece it is drawn in.
                    isDrawnUnder = isDrawnUnder || (-halfPiece...halfPiece).contains {
                        simd_length(circle[(index + $0 + circle.count) % circle.count]) < simd_length(panel.center)
                    }
                }
                XCTAssertFalse(isUnder, "\(name) is under the line", file: file, line: line)
                XCTAssertFalse(isDrawnUnder, "\(name) is drawn under the line", file: file, line: line)
                outlines.append((panel.name, corners.map { $0 - eye }))
            }
            for (index, one) in outlines.enumerated() {
                for other in outlines[(index + 1)...] {
                    XCTAssertTrue(
                        isApart(one.corners, other.corners), "\(message): \(one.name) overlaps \(other.name) from the \(side) eye",
                        file: file, line: line
                    )
                }
            }
        }
    }

    /// Whether two flat shapes, their corners in order, do not overlap as seen from the origin: a
    /// plane through it along an edge of one has the other all on its far side.
    private func isApart(_ one: [SIMD3<Float>], _ other: [SIMD3<Float>]) -> Bool {
        [(one, other), (other, one)].contains { shape, rest in
            let middle = shape.reduce(.zero, +)
            return shape.indices.contains { index in
                let side = simd_cross(shape[index], shape[(index + 1) % shape.count])
                let outward = simd_dot(side, middle) > 0 ? -side : side
                return rest.allSatisfy { simd_dot(outward, $0) > -1e-7 }
            }
        }
    }

    /// Looks, in 3D, at a ring laid out for a fist at `palm`, level with the floor, with the head
    /// tilted by `pitch`: the ring is round the fist and faces the eye, and each indicator is on it,
    /// on its own side and in its usual order, with nothing in front of it.
    private func checkRing(
        natural: [PeripheralIndicatorTarget], flags: [String: SIMD2<Float>], palm: SIMD3<Float>, pitch: Float = 0,
        _ message: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let head = simd_float4x4(simd_quatf(angle: pitch, axis: SIMD3(1, 0, 0)))
        func turned(_ point: SIMD3<Float>, _ matrix: simd_float4x4) -> SIMD3<Float> {
            let point = matrix * SIMD4(point, 0)
            return SIMD3(point.x, point.y, point.z)
        }
        let fist = turned(palm, head.inverse)
        let (targets, ring) = PeripheralIndicatorRing.arrange(
            natural: natural, fist: fist, up: turned(SIMD3(0, 1, 0), head.inverse), flags: flags
        )
        XCTAssertEqual(targets.map(\.agentID), natural.map(\.agentID), message, file: file, line: line)
        XCTAssertEqual(ring.center, fist, message, file: file, line: line)
        for point in ring.points(12) {
            XCTAssertEqual(simd_dot(point - fist, simd_normalize(fist)), 0, accuracy: 1e-5, message, file: file, line: line)
        }
        checkInFront(
            ring, targets.map { ($0.agentID, $0.angles, $0.distance) }, flags: flags, head: head, message, file: file, line: line
        )
        let circle = ring.points(720)
        let toFist = HeadSpace.angles(of: palm)
        func seen(_ point: SIMD3<Float>) -> SIMD2<Float> { HeadSpace.angles(of: turned(point, head)) - toFist }
        let seenLine = circle.map(seen)

        var boxes: [String: (low: SIMD2<Float>, high: SIMD2<Float>)] = [:]
        for target in targets {
            let name = "\(message): \(target.agentID)"
            let half = flags[target.agentID]!
            let place = HeadSpace.point(at: target.angles, distance: target.distance)
            let facing = HeadSpace.levelOrientationFacingHead(from: place, in: head)
            let corners = [SIMD2<Float>(-1, -1), SIMD2(1, -1), SIMD2(1, 1), SIMD2(-1, 1), .zero].map {
                place + facing.act(SIMD3($0.x * tan(half.x), $0.y * tan(half.y), 0) * target.distance)
            }
            let outline = corners.map(seen)
            let low = outline.reduce(outline[0], simd_min), high = outline.reduce(outline[0], simd_max)
            XCTAssertEqual(target.side == .right, low.x + high.x > 0, "\(name) changed sides", file: file, line: line)
            let center = seen(place)
            let off = seenLine.map { simd_distance($0, center) }.min() ?? .infinity
            XCTAssertLessThan(off, 0.5 * .pi / 180, "\(name) is not on the ring", file: file, line: line)
            boxes[target.agentID] = (low, high)
        }
        for side in [PeripheralEdgeSide.left, .right] {
            let order = natural.filter { $0.side == side }.sorted { $0.angles.y < $1.angles.y }
            let lows = order.map { boxes[$0.agentID]!.low.y }
            XCTAssertEqual(lows, lows.sorted(), "\(message): \(side) order", file: file, line: line)
        }
    }

    func testFistingRingFacesTheHeadAndRunsBeneathTheIndicatorsWhereverTheFistIs() {
        let degree = Float.pi / 180
        for (left, right) in [(0, 1), (2, 3), (5, 1), (6, 6), (2, 10)] {
            let natural = (0..<left).map { naturalTarget("l\($0)", .left, elevation: Float($0) * 6 - 12) }
                + (0..<right).map { naturalTarget("r\($0)", .right, elevation: Float($0 % 5) * 5 - 9) }
            let flags = Dictionary(uniqueKeysWithValues: natural.enumerated().map { ($1.agentID, SIMD2(1.6 + Float($0 % 4) * 1.1, 0.8) * degree) })
            for pitch in [0, -30] as [Float] {
                for elevation in stride(from: -60 as Float, through: 30, by: 15) {
                    var last: [SIMD3<Float>]?
                    for azimuth in stride(from: -40 as Float, through: 40, by: 1) {
                        let palm = HeadSpace.point(at: SIMD2(azimuth, elevation) * degree, distance: 0.45)
                        if Int(azimuth) % 20 == 0 {
                            checkRing(natural: natural, flags: flags, palm: palm, pitch: pitch * degree, "\(left)+\(right) at \(azimuth) \(elevation), head \(pitch)")
                        }
                        // No indicator jumps as the fist moves.
                        let places = PeripheralIndicatorRing.arrange(natural: natural, fist: palm, up: SIMD3(0, 1, 0), flags: flags).targets
                            .map { HeadSpace.point(at: $0.angles, distance: 1) }
                        for (before, now) in zip(last ?? places, places) {
                            XCTAssertLessThan(simd_distance(before, now), 1.5 * degree, "\(left)+\(right) at \(azimuth) \(elevation)")
                        }
                        last = places
                    }
                }
            }
        }
    }

    /// Everything drawn eases after the fist, and on from it when it opens. Until the indicators are
    /// back at the sides the line still passes beneath every one, faded ones too, and the hands
    /// stay hidden.
    func testTheLineStaysBeneathTheIndicatorsAsTheyMove() throws {
        // One on each side is faded, its window partly in view.
        let left: [(azimuth: Float, elevation: Float)] = [(-110, -5), (-49, 0), (-110, 5)]
        let right: [(azimuth: Float, elevation: Float)] = [(110, -8), (51, -3), (110, 2), (110, 7)]
        let windows = left.enumerated().map { window("l\($0)", at: $1.azimuth, elevation: $1.elevation) }
            + right.enumerated().map { window("r\($0)", at: $1.azimuth, elevation: $1.elevation) }
        let flags = Dictionary(uniqueKeysWithValues: windows.enumerated().map { ($1.agentID, SIMD2(2.7 + Float($0 % 3), 0.9) * .pi / 180) })
        let frame: Float = 1 / 90
        func step(_ model: inout ImmersiveIndicatorModel, _ deltaTime: Float, across: Float?) {
            model.step(
                deltaTime: deltaTime, head: matrix_identity_float4x4, stiffness: ImmersiveFollowSpring.indicators.defaultStiffness,
                windows: windows, agentList: nil, flags: flags,
                fist: across.map { HeadSpace.point(at: SIMD2(($0 * 50 - 25) * .pi / 180, -0.35), distance: 0.45) }
            )
        }
        func isLineBeneath(_ model: ImmersiveIndicatorModel) throws -> Bool {
            let ring = try XCTUnwrap(model.ring)
            return model.items.allSatisfy { name, item in
                let direction = HeadSpace.point(at: item.drawnAngles, distance: 1)
                return item.distance <= ring.distance(above: direction, half: flags[name]!, atMost: .infinity)
            }
        }
        // At the sides for a while before the fist closes.
        var atTheSides = ImmersiveIndicatorModel()
        for _ in 0..<30 { step(&atTheSides, 0.1, across: nil) }
        XCTAssertFalse(atTheSides.areGathered)
        XCTAssertEqual(atTheSides.items.count, windows.count)
        XCTAssertEqual(Set(atTheSides.items.filter { 0.05..<0.95 ~= $0.value.opacity }.keys), ["l1", "r1"])
        for seconds in [0.35, 0.7, 1.5] as [Float] {
            var model = atTheSides
            for index in 0...Int((seconds + 0.6) / frame) {
                step(&model, frame, across: min(max(Float(index) * frame - 0.3, 0) / seconds, 1))
                XCTAssertTrue(try isLineBeneath(model), "swept in \(seconds) s, frame \(index)")
                XCTAssertTrue(model.areGathered)
            }
            for _ in 0..<90 { step(&model, frame, across: 1) }
            checkInFront(
                try XCTUnwrap(model.ring), model.items.map { ($0.key, $0.value.drawnAngles, $0.value.distance) }, flags: flags,
                head: matrix_identity_float4x4, "at rest after \(seconds) s"
            )
            var frames = 0
            while model.areGathered, frames < 900 {
                step(&model, frame, across: nil)
                frames += 1
                if model.areGathered { XCTAssertTrue(try isLineBeneath(model), "on the way back, frame \(frames)") }
            }
            print("Back at the sides \(Float(frames) * frame) s after the fist opened")
            for (name, item) in model.items {
                XCTAssertLessThan(simd_distance(item.angles, atTheSides.items[name]!.angles), 1 * .pi / 180, name)
            }
        }
    }

    /// One whose window is partly in view is faded. At the side of the view it slides out by how
    /// much; gathered, it stays on the ring, and it eases between the two.
    func testAFadedIndicatorStaysOnTheRing() throws {
        let natural = [naturalTarget("l", .left, elevation: 0, opacity: 0.3), naturalTarget("r", .right, elevation: 0, opacity: 0.5)]
        let frame: Float = 1 / 90
        let (gathered, ring) = PeripheralIndicatorRing.arrange(natural: natural, fist: SIMD3(0.05, -0.15, -0.42), up: SIMD3(0, 1, 0))
        let line = ring.points(720).map { simd_normalize($0) }
        var animator = PeripheralIndicatorAnimator()
        for _ in 0..<180 { animator.step(toward: natural, deltaTime: frame) }
        let outside = animator.items.mapValues(\.drawnAngles)
        for item in natural { XCTAssertGreaterThan(abs(outside[item.agentID]!.x), abs(item.angles.x) + 2 * .pi / 180) }

        for (targets, isGathered) in [(gathered, true), (natural, false)] {
            for step in 0..<180 {
                let before = animator.items
                animator.step(toward: targets, isGathered: isGathered, deltaTime: frame)
                for (name, item) in animator.items {
                    XCTAssertLessThan(simd_distance(item.drawnAngles, before[name]!.drawnAngles), 4 * .pi / 180, "\(name) jumped at \(step)")
                }
            }
            for (name, item) in animator.items {
                if isGathered {
                    let seen = HeadSpace.point(at: item.drawnAngles, distance: 1)
                    let off = try XCTUnwrap(line.map { simd_distance($0, seen) }.min())
                    XCTAssertLessThan(off, 0.5 * .pi / 180, "\(name) is not on the ring")
                } else {
                    XCTAssertLessThan(simd_distance(item.drawnAngles, outside[name]!), 0.01 * .pi / 180, name)
                }
            }
        }
    }

    func testFistingRingWidensForMoreIndicatorsAndFollowsAtTheirPace() {
        func ring(_ count: Int) -> GatherRing {
            let natural = (0..<count).map { naturalTarget("r\($0)", .right, elevation: Float($0) * 4 - 8) }
            return PeripheralIndicatorRing.arrange(natural: natural, fist: SIMD3(0, -0.2, -0.42), up: SIMD3(0, 1, 0)).ring
        }
        XCTAssertEqual(ring(1).radius / simd_length(ring(1).center), ring(3).radius / simd_length(ring(3).center), accuracy: 1e-3)
        XCTAssertGreaterThan(ring(10).radius / simd_length(ring(10).center), 1.3 * ring(1).radius / simd_length(ring(1).center))
        XCTAssertGreaterThan(ring(0).radius, 0)

        // It moves on the same spring as an indicator does, frame by frame.
        var drawn = ring(1), velocity = SIMD4<Float>.zero
        let from = drawn
        var target = from
        target.center.x += 0.1
        var animator = PeripheralIndicatorAnimator()
        let flag = naturalTarget("r", .right, elevation: 0)
        for _ in 0..<600 { animator.step(toward: [flag], deltaTime: 1.0 / 90) }
        let start = flag.angles.y
        let moved = PeripheralIndicatorTarget(agentID: "r", side: .right, angles: flag.angles + SIMD2(0, 0.1), opacity: flag.opacity)
        for frame in 0..<90 {
            drawn.step(toward: target, velocity: &velocity, stiffness: animator.stiffness, deltaTime: 1.0 / 90)
            animator.step(toward: [moved], deltaTime: 1.0 / 90)
            XCTAssertEqual(drawn.center.x - from.center.x, animator.items["r"]!.angles.y - start, accuracy: 1e-4, "\(frame)")
        }
    }

    func testGatherBadgesShowOnWindowsInViewAsTheHeadTurns() {
        let windows = [
            window("ahead", at: 0), window("edge", at: 50), window("right", at: 60),
            window("far right", at: 90), window("behind", at: 180), window("left", at: -50),
            window("above", at: 0, elevation: 45),
        ]
        func badged(yaw degrees: Float, pitch: Float = 0) -> Set<String> {
            let turn = simd_quatf(angle: -degrees * .pi / 180, axis: SIMD3(0, 1, 0))
                * simd_quatf(angle: pitch * .pi / 180, axis: SIMD3(1, 0, 0))
            var head = simd_float4x4(turn)
            head.columns.3 = SIMD4(0, 0, 0, 1)
            return Set(windows.filter { GatherBadges.isInView($0.panel, headTransform: head) }.map(\.agentID))
        }
        // By the window's whole rectangle, not its center: "edge" is centered outside the view
        // but its near side is in it; "right" is wholly outside.
        XCTAssertEqual(badged(yaw: 0), ["ahead", "edge", "left"])
        XCTAssertEqual(badged(yaw: 40), ["ahead", "edge", "right", "far right"])
        XCTAssertEqual(badged(yaw: 180), ["behind"])
        XCTAssertEqual(badged(yaw: 0, pitch: 20), ["ahead", "edge", "left", "above"])

        // Badges fade in as windows come into view and out as they leave or the fist opens.
        var fades = GatherBadgeFades()
        fades.step(shown: badged(yaw: 0), deltaTime: GatherLook.fadeDuration / 2)
        XCTAssertEqual(fades.amount(for: "edge"), 0.5, accuracy: 1e-5)
        XCTAssertEqual(fades.amount(for: "right"), 0)
        fades.step(shown: badged(yaw: 40), deltaTime: GatherLook.fadeDuration / 2)
        XCTAssertEqual(fades.amount(for: "edge"), 1, accuracy: 1e-5)
        XCTAssertEqual(fades.amount(for: "left"), 0, accuracy: 1e-5)
        XCTAssertEqual(fades.amount(for: "right"), 0.5, accuracy: 1e-5)
        fades.step(shown: [], deltaTime: GatherLook.fadeDuration)
        for id in windows.map(\.agentID) { XCTAssertEqual(fades.amount(for: id), 0) }
    }

    func testFistingSpreadMovesCollidingIndicatorsTheLeast() {
        let spacing: Float = 0.5
        // Already apart: unchanged.
        XCTAssertEqual(PeripheralIndicatorRing.spread([-1, 0, 1], spacing: spacing, within: -1.4...1.4), [-1, 0, 1])
        // Two on the same spot part evenly about it.
        let pair = PeripheralIndicatorRing.spread([0.2, 0.2], spacing: spacing, within: -1.4...1.4)
        XCTAssertEqual(pair[0], -0.05, accuracy: 1e-6)
        XCTAssertEqual(pair[1], 0.45, accuracy: 1e-6)
        // Pushed against the end of the half ring, they stack back from it.
        let atEnd = PeripheralIndicatorRing.spread([1.4, 1.4, 1.4], spacing: spacing, within: -1.4...1.4)
        for (value, expected) in zip(atEnd, [Float(0.4), 0.9, 1.4]) { XCTAssertEqual(value, expected, accuracy: 1e-6) }
    }

    func testFistingNeedsOneFistHeldAndLetsGoWhenItOpens() {
        var gesture = FistingGesture()
        let fist = makeClosedFist(wrist: SIMD3(0.15, 1.1, -0.4))
        let open = makeOpenPalm(wrist: SIMD3(-0.15, 1.1, -0.4))
        func step(_ left: HandJointSample?, _ right: HandJointSample?, at time: TimeInterval,
                  armList: HandSide? = nil, turntable: Bool = false) -> HandSide? {
            gesture.update(left: left, right: right, armListHand: armList, isTurntableGrabbed: turntable,
                           isDraggingWindow: false, timestamp: time)?.side
        }
        XCTAssertNil(step(open, fist, at: 0))
        XCTAssertNil(step(open, fist, at: 0.1))
        XCTAssertEqual(step(open, fist, at: FistingGesture.holdDuration + 0.01), .right)
        XCTAssertEqual(step(nil, fist, at: 1), .right)
        // Opening the fist lets the ring go.
        XCTAssertNil(step(open, open, at: 1.1))
        XCTAssertNil(step(open, open, at: 2))

        // Either hand.
        XCTAssertNil(step(fist, open, at: 3))
        XCTAssertEqual(step(fist, open, at: 3.3), .left)
    }

    func testFistingGivesWayToTheTurntableAndTheArmList() {
        var gesture = FistingGesture()
        let fist = makeClosedFist(wrist: SIMD3(0.15, 1.1, -0.4))
        let open = makeOpenPalm(wrist: SIMD3(-0.15, 1.1, -0.4))
        func step(_ left: HandSample, _ right: HandSample, at time: TimeInterval,
                  armList: HandSide? = nil, turntable: Bool = false) -> HandSide? {
            gesture.update(left: left == .fist ? fist : open, right: right == .fist ? fist : open,
                           armListHand: armList, isTurntableGrabbed: turntable,
                           isDraggingWindow: false, timestamp: time)?.side
        }

        // Two fists closing a moment apart are the turntable: no ring on the way.
        XCTAssertNil(step(.open, .fist, at: 0))
        XCTAssertNil(step(.fist, .fist, at: 0.1, turntable: true))
        XCTAssertNil(step(.fist, .fist, at: 1, turntable: true))
        // The turntable lets go as the left opens; the right fist still closed forms no ring...
        XCTAssertNil(step(.open, .fist, at: 1.1))
        XCTAssertNil(step(.open, .fist, at: 2))
        // ...until it opens and closes again.
        XCTAssertNil(step(.open, .open, at: 2.1))
        XCTAssertNil(step(.open, .fist, at: 2.2))
        XCTAssertEqual(step(.open, .fist, at: 2.5), .right)

        // A second fist arriving hands over to the turntable at once.
        XCTAssertNil(step(.fist, .fist, at: 2.6))
        XCTAssertNil(step(.open, .open, at: 3))

        // Closing the hand that was showing the arm list puts the list away; no ring.
        XCTAssertNil(step(.open, .open, at: 4, armList: .right))
        XCTAssertNil(step(.open, .fist, at: 4.2))
        XCTAssertNil(step(.open, .fist, at: 5))
        // Opened and closed again, it is fisting.
        XCTAssertNil(step(.open, .open, at: 5.5))
        XCTAssertNil(step(.open, .fist, at: 6.2))
        XCTAssertEqual(step(.open, .fist, at: 6.5), .right)
    }

    func testFistingRingStaysWhileAWindowIsDraggedOrCarriedUntilTheFistOpens() {
        var gesture = FistingGesture()
        let fist = makeClosedFist(wrist: SIMD3(0.15, 1.1, -0.4))
        let open = makeOpenPalm(wrist: SIMD3(-0.15, 1.1, -0.4))
        func step(_ right: HandSample, at time: TimeInterval, holding: Bool = false, moving: Bool = false) -> HandSide? {
            gesture.update(left: open, right: right == .fist ? fist : open, armListHand: nil,
                           isTurntableGrabbed: false, isDraggingWindow: holding,
                           keepsRing: moving, timestamp: time)?.side
        }

        // The ring forms round the right fist.
        XCTAssertNil(step(.fist, at: 0))
        XCTAssertEqual(step(.fist, at: 0.3), .right)
        // A window is dragged, or carried out of it by a long pinch: the ring stays while the fist stays closed...
        XCTAssertEqual(step(.fist, at: 0.4, holding: true, moving: true), .right)
        XCTAssertEqual(step(.fist, at: 1.5, holding: true, moving: true), .right)
        // ...after the window is put down...
        XCTAssertEqual(step(.fist, at: 1.6), .right)
        XCTAssertEqual(step(.fist, at: 2), .right)
        // ...and goes only when the fist opens.
        XCTAssertNil(step(.open, at: 2.1))

        // Resizing a window lets a ring go, until the fist reopens.
        XCTAssertNil(step(.fist, at: 3))
        XCTAssertEqual(step(.fist, at: 3.3), .right)
        XCTAssertNil(step(.fist, at: 3.4, holding: true))
        XCTAssertNil(step(.fist, at: 4))

        // A fist closed while a window is moved, with no ring round it, forms none.
        XCTAssertNil(step(.open, at: 5))
        XCTAssertNil(step(.fist, at: 5.1, holding: true, moving: true))
        XCTAssertNil(step(.fist, at: 6, holding: true, moving: true))
    }

    private enum HandSample { case open, fist }

    /// The space turns all the way round, or the head does, past windows at every height, with the
    /// agent bar in the way of the low ones: an indicator in sight never jumps and nor does its point,
    /// and one whose window passes behind at eye level changes sides only once it cannot be seen.
    func testIndicatorsAndTheirPointsMoveSmoothlyAsTheirWindowsGoAllTheWayRound() {
        let degree = Float.pi / 180, bar = SpatialTurntableController.defaultSpotlightHUDOffset
        for (turnsHead, area) in [false, true].flatMap({ turns in Self.safeAreas.prefix(4).map { (turns, $0) } }) {
            for elevation in [-75, -40, -15, 0, 20, 40, 60, 80] as [Float] {
                let name = "\(turnsHead ? "head" : "space") at \(elevation), \(area)"
                var indicators = ImmersiveIndicatorModel()
                var last: (item: PeripheralIndicatorAnimator.Item, point: SIMD2<Float>)?
                var sides: [PeripheralEdgeSide] = []
                // One full turn at 60 degrees a second.
                for frame in 0..<540 {
                    let turn = Float(frame) * 60 / 90
                    let head = makeHeadTransform(position: .zero, yawRadians: turnsHead ? turn * degree : 0)
                    let shown = indicators.follower.transform ?? head
                    indicators.step(
                        deltaTime: 1 / 90, head: head, stiffness: ImmersiveFollowSpring.indicators.defaultStiffness, safeArea: area,
                        windows: [window("a", at: turnsHead ? 0 : turn, elevation: elevation)],
                        agentList: SpatialPanel(
                            transform: shown * Transform(rotation: HeadSpace.levelOrientationFacingHead(from: bar, in: shown), translation: bar).matrix,
                            lower: SIMD2(-0.162, -0.034), upper: SIMD2(0.162, 0.012)
                        ),
                        fist: nil
                    )
                    guard let item = indicators.items["a"], let point = indicators.pointDirection(of: "a") else { last = nil; continue }
                    if let last {
                        XCTAssertLessThan(abs(item.opacity - last.item.opacity), 0.12, name)
                        if last.item.opacity > 0.02 {
                            XCTAssertLessThan(simd_distance(item.drawnAngles, last.item.drawnAngles), 2 * degree, "\(name), turned \(turn)")
                            XCTAssertLessThan(simd_distance(point, last.point), 10 * degree, "\(name), turned \(turn)")
                        }
                    }
                    if sides.last != item.side { sides.append(item.side) }
                    last = (item, point)
                }
                if abs(elevation) < 30 { XCTAssertEqual(sides, [.right, .left], name) }
            }
        }
        var animator = PeripheralIndicatorAnimator()
        animator.step(toward: [naturalTarget("a", .left, elevation: 0)], deltaTime: 1 / 60)
        XCTAssertFalse(animator.items.isEmpty)
        for _ in 0..<60 { animator.step(toward: [], deltaTime: 1.0 / 60.0) }
        XCTAssertTrue(animator.items.isEmpty)
    }

    /// In a large, a small and a lopsided safe area and gathered round a fist, each point goes toward
    /// its window's real place from where the indicator now stands.
    func testPointsAimAtTheirWindowsInEverySafeAreaAndRoundAFist() {
        let windows = [window("up", at: 5, elevation: 60), window("left", at: -80), window("down", at: 30, elevation: -55), window("behind", at: 160, elevation: 25)]
        var indicators = ImmersiveIndicatorModel()
        let edges = Self.safeAreas.prefix(4).map { (area: $0, fist: SIMD3<Float>?.none) }
        for (area, fist) in edges + [(.standard, SIMD3(-0.1, -0.15, -0.42))] {
            for _ in 0..<360 {
                indicators.step(
                    deltaTime: 1 / 90, head: head, stiffness: ImmersiveFollowSpring.indicators.defaultStiffness, safeArea: area,
                    windows: windows, agentList: nil, fist: fist
                )
            }
            XCTAssertEqual(indicators.isGathering, fist != nil)
            for window in windows {
                guard let item = indicators.items[window.agentID], let point = indicators.pointDirection(of: window.agentID),
                      let pose = indicators.worldPose(of: window.agentID) else { return XCTFail("\(window.agentID) has no indicator") }
                // A step from the indicator along its point brings it nearer the way to the window, and
                // no step to either side of that does better.
                let heading = PeripheralIndicatorLayout.heading(to: window.panel.center, side: item.side)
                func nearness(_ angle: Float) -> Float {
                    let turn = SIMD2(point.x * cos(angle) - point.y * sin(angle), point.x * sin(angle) + point.y * cos(angle))
                    let place = simd_normalize(pose.position) + pose.orientation.act(SIMD3(turn, 0)) * 0.02
                    return simd_dot(simd_normalize(place), heading)
                }
                XCTAssertGreaterThan(nearness(0), simd_dot(simd_normalize(pose.position), heading), window.agentID)
                XCTAssertGreaterThan(nearness(0), nearness(0.1), window.agentID)
                XCTAssertGreaterThan(nearness(0), nearness(-0.1), window.agentID)
            }
        }
    }

    // MARK: - Spring Follow

    private func yaw(of transform: simd_float4x4) -> Float {
        atan2(transform.columns.2.x, transform.columns.2.z)
    }

    func testSpringBarelyMovesForQuickHeadJitter() {
        var follower = SpringPoseFollower(stiffness: ImmersiveFollowSpring.hud.defaultStiffness)
        follower.step(toward: makeHeadTransform(position: SIMD3(0, 1.6, 0)), deltaTime: 1.0 / 90.0)
        // The head shakes 10 degrees and 3 cm each way, four times a second, for two seconds.
        var largestYaw: Float = 0
        var largestShift: Float = 0
        for frame in 0..<180 {
            let phase = sin(Float(frame) / 90.0 * 4 * 2 * .pi)
            let head = makeHeadTransform(position: SIMD3(0.03 * phase, 1.6, 0), yawRadians: 10 * .pi / 180 * phase)
            let lazy = follower.step(toward: head, deltaTime: 1.0 / 90.0)
            largestYaw = max(largestYaw, abs(yaw(of: lazy)))
            largestShift = max(largestShift, abs(lazy.columns.3.x))
        }
        XCTAssertLessThan(largestYaw, 2.5 * .pi / 180)
        XCTAssertLessThan(largestShift, 0.008)
    }

    func testSpringSwingsAfterATurnAndSettlesWithASlightOvershoot() {
        var follower = SpringPoseFollower(stiffness: ImmersiveFollowSpring.hud.defaultStiffness)
        follower.step(toward: makeHeadTransform(position: SIMD3(0, 1.6, 0)), deltaTime: 1.0 / 90.0)
        let turned = makeHeadTransform(position: SIMD3(1, 1.6, -0.5), yawRadians: 60 * .pi / 180)
        var yaws: [Float] = []
        var xs: [Float] = []
        for _ in 0..<270 {
            let pose = follower.step(toward: turned, deltaTime: 1.0 / 90.0)
            yaws.append(yaw(of: pose))
            xs.append(pose.columns.3.x)
        }
        // It starts gently, swings a little past the target, and comes to rest on it.
        XCTAssertLessThan(abs(yaws[0]), 1 * .pi / 180)
        let peakYaw = yaws.max() ?? 0
        XCTAssertGreaterThan(peakYaw, 60.5 * .pi / 180)
        XCTAssertLessThan(peakYaw, 66 * .pi / 180)
        XCTAssertGreaterThan(xs.max() ?? 0, 1.005)
        XCTAssertLessThan(xs.max() ?? 0, 1.1)
        let settled = follower.transform ?? matrix_identity_float4x4
        XCTAssertEqual(yaw(of: settled), 60 * .pi / 180, accuracy: 0.5 * .pi / 180)
        XCTAssertLessThan(simd_distance(settled.columns.3, turned.columns.3), 0.01)
    }

    func testTighterSpringCatchesUpSooner() {
        func yawAfter(_ seconds: Float, stiffness: Float, fps: Float = 90) -> Float {
            var follower = SpringPoseFollower(stiffness: stiffness)
            follower.step(toward: makeHeadTransform(), deltaTime: 1 / fps)
            let turned = makeHeadTransform(yawRadians: 60 * .pi / 180)
            for _ in 0..<Int(fps * seconds) { follower.step(toward: turned, deltaTime: 1 / fps) }
            return yaw(of: follower.transform ?? matrix_identity_float4x4)
        }
        XCTAssertGreaterThan(
            yawAfter(0.2, stiffness: ImmersiveFollowSpring.palmPanel.defaultStiffness),
            yawAfter(0.2, stiffness: ImmersiveFollowSpring.hud.defaultStiffness) + 5 * .pi / 180
        )
        // The same at any frame rate.
        XCTAssertEqual(yawAfter(0.5, stiffness: 6, fps: 90), yawAfter(0.5, stiffness: 6, fps: 60), accuracy: 1 * .pi / 180)
    }

    func testFollowSpringSettingsDefaultAndAreRemembered() throws {
        let suite = "spring-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertLessThan(ImmersiveFollowSpring.hud.stiffness(in: defaults), ImmersiveFollowSpring.palmPanel.stiffness(in: defaults))
        for spring in ImmersiveFollowSpring.allCases {
            XCTAssertTrue(ImmersiveFollowSpring.stiffnessRange.contains(spring.defaultStiffness))
        }
        defaults.set(14.0, forKey: ImmersiveFollowSpring.indicators.defaultsKey)
        XCTAssertEqual(ImmersiveFollowSpring.indicators.stiffness(in: defaults), 14)
        XCTAssertEqual(ImmersiveFollowSpring.hud.stiffness(in: defaults), ImmersiveFollowSpring.hud.defaultStiffness)
    }

    @MainActor
    func testHUDFieldBottomStopsAtTheBottomOfTheSafeArea() throws {
        let controller = SpatialTurntableController()
        let fieldHalfHeight = Float(ImmersiveSpotlightHUD.fieldHeight / 2) / ImmersiveSpotlightHUD.pointsPerMeter
        func bottomElevation(_ offset: SIMD3<Float>) -> Float {
            HeadSpace.angles(of: offset - SIMD3(0, fieldHalfHeight, 0)).y
        }
        let degree = Float.pi / 180

        // The default spot is straight ahead, 22 degrees down, and stays there for any safe area until
        // the field is dragged.
        let start = SpatialTurntableController.defaultSpotlightHUDOffset
        XCTAssertEqual(start.x, 0)
        XCTAssertEqual(HeadSpace.angles(of: start).y, -22 * degree, accuracy: 1e-5)
        XCTAssertFalse(controller.isSpotlightHUDPlaced)
        for bottom in [Float(8), 18, 30] {
            XCTAssertEqual(controller.spotlightHUDOffset(bottomSafeArea: bottom * degree), start, "\(bottom)")
        }

        // For a safe area whose bottom is lower or higher than the old 27 degree floor, a field dragged
        // far down, ahead or off to a side, stops with its bottom edge on that bottom.
        for bottom in [Float(30), 27, 20, 8] {
            for low in [SIMD3<Float>(0, -1.2, -1.0), SIMD3<Float>(0.5, -0.9, -0.6), SIMD3<Float>(-0.3, -2, 0.4)] {
                controller.setSpotlightHUDOffset(low, bottomSafeArea: bottom * degree)
                let placed = controller.spotlightHUDOffset
                XCTAssertEqual(bottomElevation(placed), -bottom * degree, accuracy: 1e-3, "\(bottom)")
                XCTAssertEqual(placed.x, low.x, accuracy: 1e-5)
                XCTAssertEqual(placed.z, low.z, accuracy: 1e-5)
            }
            // Above the bottom it goes where it is put.
            let above = SIMD3<Float>(0, -1.1 * tan((bottom - 3) * degree) + fieldHalfHeight, -1.1)
            controller.setSpotlightHUDOffset(above, bottomSafeArea: bottom * degree)
            XCTAssertLessThan(simd_distance(controller.spotlightHUDOffset, above), 1e-6, "\(bottom)")
            // Once dragged, a higher bottom lifts it there and a lower one leaves it where it was put.
            let higher = controller.spotlightHUDOffset(bottomSafeArea: (bottom - 6) * degree)
            XCTAssertEqual(bottomElevation(higher), -(bottom - 6) * degree, accuracy: 1e-3, "\(bottom)")
            XCTAssertEqual(higher.z, above.z, accuracy: 1e-5)
            XCTAssertLessThan(simd_distance(controller.spotlightHUDOffset(bottomSafeArea: 30 * degree), above), 1e-6)
        }

        // With no bottom given, it is the one saved in Settings.
        let saved = ViewSafeArea.Edge.bottom.defaultsKey
        let before = UserDefaults.standard.object(forKey: saved)
        defer { UserDefaults.standard.set(before, forKey: saved) }
        UserDefaults.standard.set(29.0, forKey: saved)
        controller.setSpotlightHUDOffset(SIMD3(0, -2, -1))
        XCTAssertEqual(bottomElevation(controller.spotlightHUDOffset), -29 * degree, accuracy: 1e-3)

        // A restored spot keeps to the bottom in effect, lower or higher than 27 degrees.
        let suite = "hud-floor-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        controller.setSpotlightHUDOffset(SIMD3(0, -2, -1), bottomSafeArea: 30 * degree)
        controller.saveSpotlightHUDOffset(in: defaults)
        for bottom in [Float(30), 12] {
            let next = SpatialTurntableController()
            next.restoreSpotlightHUDOffset(from: defaults)
            XCTAssertTrue(next.isSpotlightHUDPlaced)
            XCTAssertEqual(bottomElevation(next.spotlightHUDOffset(bottomSafeArea: bottom * degree)), -bottom * degree, accuracy: 1e-3, "\(bottom)")
        }
    }

    /// The safe area tilts up and down with the head, as the flags on its bottom do, while the HUD's
    /// frame stays level. So the field's bottom edge stops on the bottom where it is in view: lower
    /// than `bottom` below level while the head looks down, higher while it looks up.
    @MainActor
    func testHUDFieldBottomStopsAtTheBottomOfTheSafeAreaWhereTheHeadLooks() throws {
        let fieldHalfHeight = Float(ImmersiveSpotlightHUD.fieldHeight / 2) / ImmersiveSpotlightHUD.pointsPerMeter
        let degree = Float.pi / 180
        func bottomEdge(_ offset: SIMD3<Float>) -> SIMD3<Float> { offset - SIMD3(0, fieldHalfHeight, 0) }
        /// The up of a head turned `yaw` to the left of the HUD's frame and tilted `pitch` up, and
        /// the elevation of `point` from straight ahead of that head.
        func head(yaw: Float, pitch: Float) -> (up: SIMD3<Float>, elevation: (SIMD3<Float>) -> Float) {
            let turn = simd_quatf(angle: yaw * degree, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: pitch * degree, axis: SIMD3(1, 0, 0))
            return (turn.act(SIMD3(0, 1, 0)), { HeadSpace.angles(of: turn.inverse.act($0)).y })
        }

        for bottom in [Float(8), 19.65, 30] {
            for pitch in [Float(-50), -25, -10, 0, 15, 40] {
                // Straight ahead of the head, the bottom is `bottom` below where the head points.
                let ahead = head(yaw: 0, pitch: pitch)
                for distance in [Float(0.45), 1.1] {
                    let placed = SpatialTurntableController.placedSpotlightHUDOffset(
                        SIMD3(0, -30, -distance), bottomSafeArea: bottom * degree, headUp: ahead.up
                    )
                    XCTAssertEqual(HeadSpace.angles(of: bottomEdge(placed)).y, (pitch - bottom) * degree, accuracy: 1e-3, "\(bottom) \(pitch)")
                    XCTAssertEqual(placed.z, -distance, accuracy: 1e-5)
                }
                // Off to a side of where the head points, it is the same line the flags stand on: `bottom`
                // below straight ahead as that head has it.
                for yaw in [Float(-35), 20] {
                    let aside = head(yaw: yaw, pitch: pitch)
                    let placed = SpatialTurntableController.placedSpotlightHUDOffset(
                        SIMD3(0, -30, -1.1), bottomSafeArea: bottom * degree, headUp: aside.up
                    )
                    XCTAssertEqual(aside.elevation(bottomEdge(placed)), -bottom * degree, accuracy: 1e-3, "\(bottom) \(pitch) \(yaw)")
                    // Above that line it goes where it is put.
                    let above = placed + SIMD3(0, 0.05, 0)
                    XCTAssertLessThan(simd_distance(SpatialTurntableController.placedSpotlightHUDOffset(
                        above, bottomSafeArea: bottom * degree, headUp: aside.up
                    ), above), 1e-6)
                }
            }
        }

        // A head tilted so far down that the bottom of its safe area is past straight down stops nothing.
        let low = SIMD3<Float>(0, -3, -1.1)
        XCTAssertEqual(SpatialTurntableController.placedSpotlightHUDOffset(
            low, bottomSafeArea: 20 * degree, headUp: head(yaw: 0, pitch: -75).up
        ), low)

        // Dropped at the bottom while looking down, the field is remembered where it was dropped. On the
        // next visit it shows on the bottom as a level head has it, and where it was dropped again once
        // the head looks down that far.
        let suite = "hud-tilt-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let down = head(yaw: 0, pitch: -25).up, bottom = 20 * degree
        let visit = SpatialTurntableController()
        visit.setSpotlightHUDOffset(SIMD3(0, -3, -0.45), bottomSafeArea: bottom, headUp: down)
        let dropped = visit.spotlightHUDOffset
        XCTAssertEqual(HeadSpace.angles(of: bottomEdge(dropped)).y, -45 * degree, accuracy: 1e-3)
        visit.saveSpotlightHUDOffset(in: defaults)
        let next = SpatialTurntableController()
        next.restoreSpotlightHUDOffset(from: defaults)
        XCTAssertLessThan(simd_distance(next.spotlightHUDOffset, dropped), 1e-6)
        XCTAssertEqual(HeadSpace.angles(of: bottomEdge(next.spotlightHUDOffset(bottomSafeArea: bottom))).y, -20 * degree, accuracy: 1e-3)
        XCTAssertLessThan(simd_distance(next.spotlightHUDOffset(bottomSafeArea: bottom, headUp: down), dropped), 1e-6)
    }

    @MainActor
    func testDraggedHUDOffsetIsRememberedAcrossVisitsAndRelaunches() throws {
        let suite = "hud-offset-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Never dragged: a new visit keeps the default spot.
        let neverDragged = SpatialTurntableController()
        neverDragged.restoreSpotlightHUDOffset(from: defaults)
        XCTAssertEqual(neverDragged.spotlightHUDOffset, SpatialTurntableController.defaultSpotlightHUDOffset)

        // Dragged up and to the right, then the visit ends.
        let visit = SpatialTurntableController()
        let dragged = SIMD3<Float>(0.32, 0.12, -0.95)
        visit.setSpotlightHUDOffset(dragged)
        visit.saveSpotlightHUDOffset(in: defaults)

        // The next visit, or the next launch (a new controller reading the same stored settings),
        // keeps its distance and height and puts it straight ahead along Forward.
        let nextVisit = SpatialTurntableController()
        XCTAssertEqual(nextVisit.spotlightHUDOffset, SpatialTurntableController.defaultSpotlightHUDOffset)
        nextVisit.restoreSpotlightHUDOffset(from: defaults)
        let restored = nextVisit.spotlightHUDOffset
        XCTAssertEqual(restored.x, 0, accuracy: 1e-6, "aligned with Forward")
        XCTAssertEqual(restored.y, dragged.y, accuracy: 1e-6, "height")
        XCTAssertEqual(-restored.z, hypot(dragged.x, dragged.z), accuracy: 1e-6, "horizontal distance")
    }

    // MARK: - Level With The Floor

    /// A head at eye height, turned `yaw`, tilted `pitch` (positive up) and rolled `roll`
    /// (positive leaning left), in degrees.
    private func makeRolledHead(yaw: Float, pitch: Float, roll: Float) -> simd_float4x4 {
        let radians = Float.pi / 180
        var head = simd_float4x4(
            simd_quatf(angle: yaw * radians, axis: SIMD3(0, 1, 0))
                * simd_quatf(angle: pitch * radians, axis: SIMD3(1, 0, 0))
                * simd_quatf(angle: roll * radians, axis: SIMD3(0, 0, 1))
        )
        head.columns.3 = SIMD4(0.2, 1.5, -0.3, 1)
        return head
    }

    /// How far a panel in `frame` with `orientation` leans: the climb of its sideways axis.
    private func lean(of orientation: simd_quatf, in frame: simd_float4x4) -> Float {
        let world = frame * SIMD4(orientation.act(SIMD3(1, 0, 0)), 0)
        return asin(min(max(world.y, -1), 1))
    }

    func testHUDAndIndicatorsStayLevelWhenTheHeadRolls() {
        for (yaw, pitch, roll) in [(Float(0), Float(0), Float(25)), (40, -30, -20), (-120, 35, 40), (10, 70, 15)] {
            let head = makeRolledHead(yaw: yaw, pitch: pitch, roll: roll)
            let leveled = HeadSpace.leveled(head)
            // Still where the head is, looking where it looks, but not rolled.
            XCTAssertEqual(simd_distance(leveled.columns.3, head.columns.3), 0, accuracy: 1e-6)
            XCTAssertLessThan(simd_distance(leveled.columns.2, head.columns.2), 1e-4)
            XCTAssertEqual(leveled.columns.0.y, 0, accuracy: 1e-5)

            // Every HUD and indicator position, in the leveled head frame and in the rolled head
            // frame itself: level, and facing the head.
            let positions = [
                SpatialTurntableController.defaultSpotlightHUDOffset,
                SIMD3<Float>(0.32, 0.12, -0.95),
                HeadSpace.point(at: SIMD2(-ViewSafeArea.standard.right, 0.2), distance: 1),
                HeadSpace.point(at: SIMD2(ViewSafeArea.standard.right, -0.3), distance: 1),
                HeadSpace.point(at: SIMD2(0.1, -0.4), distance: 0.45)
            ]
            for frame in [leveled, head] {
                for position in positions {
                    let orientation = HeadSpace.levelOrientationFacingHead(from: position, in: frame)
                    XCTAssertEqual(lean(of: orientation, in: frame), 0, accuracy: 1e-4, "yaw \(yaw) pitch \(pitch) roll \(roll)")
                    let front = frame * SIMD4(orientation.act(SIMD3(0, 0, 1)), 0)
                    let toHead = simd_normalize(frame.columns.3 - frame * SIMD4(position, 1))
                    XCTAssertEqual(simd_dot(front, toHead), 1, accuracy: 1e-4)
                }
            }
        }
    }

    // MARK: - Palm Arm List

    /// A hand 40 cm ahead of a head at the origin and 25 cm down, fingers up. `open` spreads the
    /// fingers; `towardFace` turns the palm to the head, otherwise it faces away.
    private func makeHand(_ side: HandSide, open: Bool, towardFace: Bool, x: Float = 0) -> HandJointSample {
        let center = SIMD3<Float>(x, -0.25, -0.4)
        // Palm toward the face means toward +Z. Looking at a right palm, the thumb is on the
        // right; flip for the left hand, and again when the palm faces away.
        var thumbSide: Float = side == .right ? 1 : -1
        if !towardFace { thumbSide = -thumbSide }
        let wrist = center + SIMD3(0, -0.09, 0)
        func knuckle(_ across: Float) -> SIMD3<Float> { center + SIMD3(across * thumbSide, 0, 0) }
        func tip(_ across: Float) -> SIMD3<Float> {
            open ? knuckle(across) + SIMD3(0, 0.08, 0) : knuckle(across) + SIMD3(0, -0.035, towardFace ? 0.03 : -0.03)
        }
        let middleKnuckle = knuckle(0.005)
        return HandJointSample(
            wrist: wrist,
            palmCenter: wrist * 0.4 + middleKnuckle * 0.6,
            indexKnuckle: knuckle(0.025), indexTip: tip(0.025),
            middleKnuckle: middleKnuckle, middleTip: tip(0.005),
            ringKnuckle: knuckle(-0.015), ringTip: tip(-0.015),
            littleKnuckle: knuckle(-0.035), littleTip: tip(-0.035)
        )
    }

    func testArmListShowsOnlyForAnOpenPalmTurnedToTheFace() {
        var detector = PalmPanelDetector()
        for side in [HandSide.left, .right] {
            detector.reset()
            let open = makeHand(side, open: true, towardFace: true)
            let shown = detector.update(left: side == .left ? open : nil, right: side == .right ? open : nil, headPosition: .zero)
            XCTAssertEqual(shown?.side, side)

            detector.reset()
            let away = makeHand(side, open: true, towardFace: false)
            XCTAssertNil(detector.update(left: side == .left ? away : nil, right: side == .right ? away : nil, headPosition: .zero))

            detector.reset()
            let fist = makeHand(side, open: false, towardFace: true)
            XCTAssertFalse(PalmPanelDetector.isOpen(fist, wasOpen: false))
            XCTAssertNil(detector.update(left: side == .left ? fist : nil, right: side == .right ? fist : nil, headPosition: .zero))
        }
        XCTAssertNil(detector.update(left: nil, right: nil, headPosition: .zero))
    }

    func testArmListHidesWhenThePalmTurnsAwayAndStaysThroughSmallTurns() {
        var detector = PalmPanelDetector()
        let hand = makeHand(.right, open: true, towardFace: true)
        XCTAssertNotNil(detector.update(left: nil, right: hand, headPosition: .zero))
        // Turning the hand 50 degrees about its own upright axis: still shown, as it already was.
        func turned(_ degrees: Float) -> HandJointSample {
            let rotation = simd_quatf(angle: degrees * .pi / 180, axis: SIMD3(0, 1, 0))
            let pivot = hand.palmCenter
            func r(_ point: SIMD3<Float>) -> SIMD3<Float> { pivot + rotation.act(point - pivot) }
            return HandJointSample(
                wrist: r(hand.wrist), palmCenter: r(hand.palmCenter),
                indexKnuckle: r(hand.indexKnuckle), indexTip: r(hand.indexTip),
                middleKnuckle: r(hand.middleKnuckle), middleTip: r(hand.middleTip),
                ringKnuckle: r(hand.ringKnuckle), ringTip: r(hand.ringTip),
                littleKnuckle: r(hand.littleKnuckle), littleTip: r(hand.littleTip)
            )
        }
        XCTAssertNotNil(detector.update(left: nil, right: turned(50), headPosition: .zero))
        XCTAssertNil(detector.update(left: nil, right: turned(80), headPosition: .zero))
        // From hidden, 50 degrees is not yet enough to show it.
        XCTAssertNil(detector.update(left: nil, right: turned(50), headPosition: .zero))
    }

    func testPinchingWithTheHandHoldingTheArmListKeepsTheListShown() {
        // The shared fixtures are left hands with the palm toward +Z; the head is ahead of the palm
        // there. Mirroring across X gives the right hand.
        func mirrored(_ hand: HandJointSample) -> HandJointSample {
            func m(_ p: SIMD3<Float>) -> SIMD3<Float> { SIMD3(-p.x, p.y, p.z) }
            return HandJointSample(
                wrist: m(hand.wrist), palmCenter: m(hand.palmCenter),
                indexKnuckle: m(hand.indexKnuckle), indexTip: m(hand.indexTip),
                middleKnuckle: m(hand.middleKnuckle), middleTip: m(hand.middleTip),
                ringKnuckle: m(hand.ringKnuckle), ringTip: m(hand.ringTip),
                littleKnuckle: m(hand.littleKnuckle), littleTip: m(hand.littleTip)
            )
        }
        let wrist = SIMD3<Float>(0.05, -0.3, -0.4)
        let pinch = makePinch(wrist: wrist)
        // A firmer pinch, the index tip pulled in to 0.6 hand lengths from the palm's center.
        let handLength = simd_distance(pinch.wrist, pinch.middleKnuckle)
        let firm = HandJointSample(
            wrist: pinch.wrist, palmCenter: pinch.palmCenter,
            indexKnuckle: pinch.indexKnuckle,
            indexTip: pinch.palmCenter + simd_normalize(pinch.indexTip - pinch.palmCenter) * handLength * 0.6,
            middleKnuckle: pinch.middleKnuckle, middleTip: pinch.middleTip,
            ringKnuckle: pinch.ringKnuckle, ringTip: pinch.ringTip,
            littleKnuckle: pinch.littleKnuckle, littleTip: pinch.littleTip
        )
        for side in [HandSide.left, .right] {
            func onSide(_ hand: HandJointSample) -> HandJointSample { side == .left ? hand : mirrored(hand) }
            func update(_ detector: inout PalmPanelDetector, _ hand: HandJointSample) -> HandSide? {
                detector.update(left: side == .left ? hand : nil, right: side == .right ? hand : nil, headPosition: .zero)?.side
            }
            var detector = PalmPanelDetector()
            XCTAssertEqual(update(&detector, onSide(makeOpenPalm(wrist: wrist))), side, "Open palm shows the list")
            XCTAssertEqual(update(&detector, onSide(pinch)), side, "Pinching with the list's own hand keeps it")
            XCTAssertEqual(update(&detector, onSide(firm)), side, "A firm pinch keeps it too")
            XCTAssertEqual(update(&detector, onSide(makeOpenPalm(wrist: wrist))), side, "Releasing the pinch keeps it")
            XCTAssertNil(update(&detector, onSide(makeClosedFist(wrist: wrist))), "Closing the hand still hides it")
        }
    }

    /// The hand turned by `rotation` about its palm's center, as if the whole hand moved rigidly.
    private func rotated(_ hand: HandJointSample, by rotation: simd_quatf) -> HandJointSample {
        let pivot = hand.palmCenter
        func r(_ point: SIMD3<Float>) -> SIMD3<Float> { pivot + rotation.act(point - pivot) }
        return HandJointSample(
            wrist: r(hand.wrist), palmCenter: r(hand.palmCenter),
            indexKnuckle: r(hand.indexKnuckle), indexTip: r(hand.indexTip),
            middleKnuckle: r(hand.middleKnuckle), middleTip: r(hand.middleTip),
            ringKnuckle: r(hand.ringKnuckle), ringTip: r(hand.ringTip),
            littleKnuckle: r(hand.littleKnuckle), littleTip: r(hand.littleTip)
        )
    }

    private func axes(_ m: simd_float4x4) -> (right: SIMD3<Float>, up: SIMD3<Float>, forward: SIMD3<Float>, center: SIMD3<Float>) {
        func v(_ c: SIMD4<Float>) -> SIMD3<Float> { SIMD3(c.x, c.y, c.z) }
        return (v(m.columns.0), v(m.columns.1), v(m.columns.2), v(m.columns.3))
    }

    func testArmListSitsBesideTheHandOnTheLittleFingerSideFacingWhereThePalmFaces() throws {
        for side in [HandSide.left, .right] {
            let hand = makeHand(side, open: true, towardFace: true, x: side == .left ? -0.15 : 0.15)
            let panel = axes(PalmPanelDetector.panelTransform(beside: hand, side: side, headPosition: .zero))
            // Toward the middle of the view, right of a left hand and left of a right hand, and up
            // toward the fingertips.
            let fromPalm = panel.center - hand.palmCenter
            let toLittle = simd_normalize(hand.littleKnuckle - hand.indexKnuckle)
            XCTAssertEqual(toLittle.x, side == .left ? 1 : -1, accuracy: 1e-4)
            XCTAssertEqual(simd_dot(fromPalm, panel.up), PalmPanelDetector.fingerOffset + simd_dot(toLittle, panel.up) * PalmPanelDetector.sideOffset, accuracy: 1e-4)
            XCTAssertEqual(simd_dot(fromPalm, panel.right), simd_dot(toLittle, panel.right) * PalmPanelDetector.sideOffset, accuracy: 1e-4)
            XCTAssertEqual(simd_dot(fromPalm, panel.forward), 0, accuracy: 1e-4)
            // Its rows fly out of the arm, not in from the far side.
            let metersPerPoint = PalmPanelDetector.panelScale / ImmersiveSpotlightHUD.pointsPerMeter
            let arm = Float(ImmersivePalmPanel.towardArm(from: side).width) * metersPerPoint
            XCTAssertEqual(arm, -simd_dot(fromPalm, panel.right), accuracy: 0.005)
            // Fingers up and the palm toward the user: the list faces where the palm does, its top
            // along the fingers (this hand's lean a few degrees off vertical), its text running
            // left to right as the user sees it.
            let palm = try XCTUnwrap(PalmPanelDetector.palmNormal(of: hand, side: side))
            let fingers = simd_normalize(hand.middleKnuckle - hand.wrist)
            XCTAssertGreaterThan(simd_dot(panel.forward, palm), 0.9999)
            XCTAssertGreaterThan(simd_dot(panel.forward, SIMD3(0, 0, 1)), 0.9999)
            XCTAssertGreaterThan(simd_dot(panel.up, fingers), 0.9999)
            XCTAssertGreaterThan(simd_dot(panel.up, SIMD3(0, 1, 0)), cos(5 * Float.pi / 180))
            XCTAssertGreaterThan(simd_dot(panel.right, SIMD3(1, 0, 0)), cos(5 * Float.pi / 180))
        }
    }

    func testArmListTurnsAndTiltsWithTheHand() {
        let deg: Float = .pi / 180
        // Each is a turn of the whole hand about its palm's center: tilting the fingers toward the
        // thumb or the little finger, turning the palm about the forearm, and bending at the wrist,
        // and all three together.
        let turns: [(String, simd_quatf)] = [
            ("tilt 35° sideways", simd_quatf(angle: 35 * deg, axis: SIMD3(0, 0, 1))),
            ("tilt 35° the other way", simd_quatf(angle: -35 * deg, axis: SIMD3(0, 0, 1))),
            ("turn 40° about the forearm", simd_quatf(angle: 40 * deg, axis: SIMD3(0, 1, 0))),
            ("bend 30° at the wrist", simd_quatf(angle: -30 * deg, axis: SIMD3(1, 0, 0))),
            ("all three", simd_quatf(angle: 25 * deg, axis: SIMD3(0, 0, 1))
                * simd_quatf(angle: -30 * deg, axis: SIMD3(0, 1, 0))
                * simd_quatf(angle: 20 * deg, axis: SIMD3(1, 0, 0))),
        ]
        for side in [HandSide.left, .right] {
            let hand = makeHand(side, open: true, towardFace: true, x: side == .left ? -0.15 : 0.15)
            let neutral = axes(PalmPanelDetector.panelTransform(beside: hand, side: side, headPosition: .zero))
            for (name, turn) in turns {
                let turnedHand = rotated(hand, by: turn)
                let panel = axes(PalmPanelDetector.panelTransform(beside: turnedHand, side: side, headPosition: .zero))
                // The list moves exactly as if it were fixed to the hand.
                let message = "\(side) hand, \(name)"
                XCTAssertGreaterThan(simd_dot(panel.right, turn.act(neutral.right)), 0.9999, message)
                XCTAssertGreaterThan(simd_dot(panel.up, turn.act(neutral.up)), 0.9999, message)
                XCTAssertGreaterThan(simd_dot(panel.forward, turn.act(neutral.forward)), 0.9999, message)
                let expectedCenter = hand.palmCenter + turn.act(neutral.center - hand.palmCenter)
                XCTAssertLessThan(simd_distance(panel.center, expectedCenter), 1e-4, message)
            }
        }
    }

    func testArmListFacesTheUserWheneverItShows() {
        // Sweep the hand through turns and tilts. Whenever the list shows, its face is toward the
        // head (never its back, so text is never mirrored) and its up stays within the hand's tilt.
        let deg: Float = .pi / 180
        for side in [HandSide.left, .right] {
            let hand = makeHand(side, open: true, towardFace: true, x: side == .left ? -0.15 : 0.15)
            var shownCount = 0
            for yaw in stride(from: -90, through: 90, by: 15) {
                for pitch in stride(from: -60, through: 60, by: 15) {
                    for roll in stride(from: -45, through: 45, by: 15) {
                        let turn = simd_quatf(angle: Float(roll) * deg, axis: SIMD3(0, 0, 1))
                            * simd_quatf(angle: Float(yaw) * deg, axis: SIMD3(0, 1, 0))
                            * simd_quatf(angle: Float(pitch) * deg, axis: SIMD3(1, 0, 0))
                        let turnedHand = rotated(hand, by: turn)
                        var detector = PalmPanelDetector()
                        let shown = detector.update(
                            left: side == .left ? turnedHand : nil,
                            right: side == .right ? turnedHand : nil,
                            headPosition: .zero
                        )
                        guard shown != nil else { continue }
                        shownCount += 1
                        let panel = axes(PalmPanelDetector.panelTransform(beside: turnedHand, side: side, headPosition: .zero))
                        let toHead = simd_normalize(-panel.center)
                        // Within the angle that shows the list, give or take the step to the side.
                        XCTAssertGreaterThan(simd_dot(panel.forward, toHead), cos(PalmPanelDetector.facingAngle + 20 * deg))
                        XCTAssertGreaterThan(simd_dot(panel.up, turn.act(SIMD3(0, 1, 0))), 0.95)
                    }
                }
            }
            XCTAssertGreaterThan(shownCount, 20, "The sweep should include many poses that show the list")
        }
    }

    func testArmListTurnFollowsOnTheSpringAndSettlesOnTheHand() {
        let deg: Float = .pi / 180
        let hand = makeHand(.right, open: true, towardFace: true, x: 0.15)
        let tilted = rotated(hand, by: simd_quatf(angle: 35 * deg, axis: SIMD3(0, 0, 1)))
        let start = PalmPanelDetector.panelTransform(beside: hand, side: .right, headPosition: .zero)
        let target = PalmPanelDetector.panelTransform(beside: tilted, side: .right, headPosition: .zero)
        func roll(_ m: simd_float4x4) -> Float { atan2(m.columns.0.y, m.columns.0.x) }
        // Turned 35 degrees in its own plane, from the hand's slight lean.
        let startRoll = roll(start), targetRoll = roll(target)
        XCTAssertEqual(targetRoll - startRoll, 35 * deg, accuracy: 0.1 * deg)

        var follower = SpringPoseFollower(stiffness: ImmersiveFollowSpring.palmPanel.defaultStiffness)
        follower.snap(to: start)
        var rolls: [Float] = []
        for _ in 0..<270 {
            rolls.append(roll(follower.step(toward: target, deltaTime: 1.0 / 90.0)))
        }
        // It swings after the hand rather than jumping, passes a little beyond and settles.
        XCTAssertLessThan(rolls[0] - startRoll, 2 * deg)
        XCTAssertGreaterThan((rolls.max() ?? 0) - targetRoll, 0.2 * deg)
        XCTAssertLessThan((rolls.max() ?? 0) - targetRoll, 5 * deg)
        XCTAssertEqual(rolls.last ?? 0, targetRoll, accuracy: 0.5 * deg)
    }
}
