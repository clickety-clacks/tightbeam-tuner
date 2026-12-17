import CoreGraphics
import Foundation
import XCTest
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
            thumbTip: wrist + SIMD3<Float>(-scale * 0.85, scale * 0.95, 0),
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
            thumbTip: palm + SIMD3<Float>(-scale * 0.12, scale * 0.15, zCurl),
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
        scale: Float = 0.09
    ) -> HandJointSample {
        let palm = wrist + SIMD3<Float>(0, scale * 0.55, 0)
        let pinchPoint = wrist + SIMD3<Float>(-scale * 0.26, scale * 1.35, scale * 0.25)
        return HandJointSample(
            wrist: wrist,
            palmCenter: palm,
            thumbTip: pinchPoint,
            indexKnuckle: wrist + SIMD3<Float>(-scale * 0.30, scale * 0.98, 0),
            indexTip: pinchPoint + SIMD3<Float>(0.004, 0.004, 0),
            middleKnuckle: wrist + SIMD3<Float>(0, scale, 0),
            middleTip: wrist + SIMD3<Float>(0, scale * 2.02, 0),
            ringKnuckle: wrist + SIMD3<Float>(scale * 0.28, scale * 0.95, 0),
            ringTip: wrist + SIMD3<Float>(scale * 0.30, scale * 1.88, 0),
            littleKnuckle: wrist + SIMD3<Float>(scale * 0.52, scale * 0.85, 0),
            littleTip: wrist + SIMD3<Float>(scale * 0.55, scale * 1.65, 0)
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
        XCTAssertTrue(detector.isPinchGesture(pinch), "Pinch helper should identify thumb-index pinch")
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
            thumbTip: palm.thumbTip,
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

    func testTwoHandTurntableRequiresBothFistsAndComputesSmoothYawDelta() {
        var gesture = TwoHandTurntableGesture(gain: 1.35, smoothingAlpha: 1.0)
        let head = SIMD3<Float>(0, 1.35, 0)

        let leftStart = SIMD3<Float>(-0.22, 1.10, -0.45)
        let rightStart = SIMD3<Float>(0.22, 1.10, -0.45)

        // Single fist alone must not engage.
        let singleLeft = gesture.update(TwoHandInput(
            leftHand: makeClosedFist(wrist: leftStart),
            rightHand: makeOpenPalm(wrist: rightStart),
            headPosition: head
        ))
        XCTAssertFalse(singleLeft.isEngaged)
        XCTAssertEqual(singleLeft.yawDelta, 0, accuracy: 1e-6)

        // Both fists engage cleanly on first frame with zero jump.
        let engage = gesture.update(TwoHandInput(
            leftHand: makeClosedFist(wrist: leftStart),
            rightHand: makeClosedFist(wrist: rightStart),
            headPosition: head
        ))
        XCTAssertTrue(engage.isEngaged)
        XCTAssertEqual(engage.yawDelta, 0, accuracy: 1e-6)

        // Rotate both wrists 15 degrees clockwise around the head (pulling air to the right).
        let sweepRightRadians: Float = 15.0 * .pi / 180.0
        let rotRight = simd_quatf(angle: -sweepRightRadians, axis: SIMD3<Float>(0, 1, 0))
        let leftMovedRight = head + rotRight.act(leftStart - head)
        let rightMovedRight = head + rotRight.act(rightStart - head)

        let moveRight = gesture.update(TwoHandInput(
            leftHand: makeClosedFist(wrist: leftMovedRight),
            rightHand: makeClosedFist(wrist: rightMovedRight),
            headPosition: head
        ))
        XCTAssertTrue(moveRight.isEngaged)
        // Dragging right produces negative turntableYaw so windows shift right (+X) with the hands.
        XCTAssertEqual(moveRight.yawDelta, -sweepRightRadians * 1.35, accuracy: 0.02)

        // Releasing one hand cleanly disengages and emits zero delta.
        let release = gesture.update(TwoHandInput(
            leftHand: makeClosedFist(wrist: leftMovedRight),
            rightHand: makeOpenPalm(wrist: rightMovedRight),
            headPosition: head
        ))
        XCTAssertFalse(release.isEngaged)
        XCTAssertEqual(release.yawDelta, 0, accuracy: 1e-6)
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
        XCTAssertEqual(inhibited.yawDelta, 0, accuracy: 1e-6)
    }

    // MARK: - SpatialTurntableController Tests

    @MainActor
    func testArcPlacementAlternatesRightAndLeftAndFacesCenter() {
        let controller = SpatialTurntableController()
        controller.syncOpenWindows(agentIDs: ["a0", "a1", "a2", "a3", "a4"])

        XCTAssertEqual(controller.windows.count, 5)
        let expectedDegrees: [Float] = [0, 36, -36, 72, -72]

        for (index, window) in controller.windows.enumerated() {
            let expectedAzimuth = expectedDegrees[index] * .pi / 180.0
            let actualAzimuth = SpatialTurntableController.horizontalAzimuth(of: window.localPosition)
            let radius = hypot(window.localPosition.x, window.localPosition.z)

            XCTAssertEqual(radius, SpatialTurntableController.defaultArcRadius, accuracy: 0.001)
            XCTAssertEqual(window.localPosition.y, SpatialTurntableController.defaultEyeHeight, accuracy: 0.001)
            XCTAssertEqual(actualAzimuth, expectedAzimuth, accuracy: 0.001)

            // Front face (+Z rotated by localYaw) must point directly back toward turntable center.
            let frontDir = simd_quatf(angle: window.localYaw, axis: SIMD3<Float>(0, 1, 0))
                .act(SIMD3<Float>(0, 0, 1))
            let toCenter = simd_normalize(SIMD3<Float>(-window.localPosition.x, 0, -window.localPosition.z))
            XCTAssertEqual(simd_dot(frontDir, toCenter), 1.0, accuracy: 0.001)
        }
    }

    @MainActor
    func testIndividualPlacementPreservedAcrossSyncAndMovesWithTurntableRotation() throws {
        let controller = SpatialTurntableController()
        controller.syncOpenWindows(agentIDs: ["alpha", "beta"])

        let originalBeta = try XCTUnwrap(controller.window(for: "beta"))
        let customPos = SIMD3<Float>(1.20, 1.62, -0.95)
        controller.moveWindow(agentID: "alpha", toLocalPosition: customPos)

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
        let rotatedWorld = controller.worldPosition(for: alpha)
        // R_y(+pi/2) maps (x, y, z) -> (z, y, -x).
        XCTAssertEqual(rotatedWorld.x, customPos.z, accuracy: 0.002)
        XCTAssertEqual(rotatedWorld.y, customPos.y, accuracy: 0.002)
        XCTAssertEqual(rotatedWorld.z, -customPos.x, accuracy: 0.002)
    }

    @MainActor
    func testFocusWindowUsesShortestPathWraparoundAndCentersInFrontOfGaze() throws {
        let controller = SpatialTurntableController()
        controller.syncOpenWindows(agentIDs: ["target"])

        // Place target at -170 degrees local azimuth while turntable is currently at +170 degrees.
        let targetAzimuth: Float = -170.0 * .pi / 180.0
        let pos = SpatialTurntableController.arcPosition(
            azimuth: targetAzimuth,
            radius: 1.55,
            height: 1.35
        )
        controller.moveWindow(agentID: "target", toLocalPosition: pos)
        controller.turntableYaw = 170.0 * .pi / 180.0
        controller.targetYaw = controller.turntableYaw

        let delta = try XCTUnwrap(controller.focusWindow(agentID: "target"))
        // Shortest delta from +170° to -170° is +20° (not -340°).
        XCTAssertEqual(delta, 20.0 * .pi / 180.0, accuracy: 0.002)

        // Step smooth damped animation until settled.
        for _ in 0..<180 {
            controller.step(deltaTime: 1.0 / 60.0)
        }
        XCTAssertFalse(controller.isAnimatingFocus)

        let window = try XCTUnwrap(controller.window(for: "target"))
        let worldPos = controller.worldPosition(for: window)
        XCTAssertEqual(worldPos.x, 0, accuracy: 0.01)
        XCTAssertEqual(worldPos.z, -1.55, accuracy: 0.01)

        // Now turn user head 90 degrees to the right (looking toward +X, yaw = -pi/2) and re-focus.
        let headLookingRight = makeHeadTransform(position: SIMD3<Float>(0, 1.35, 0), yawRadians: -.pi / 2.0)
        _ = controller.focusWindow(agentID: "target", headTransform: headLookingRight)
        for _ in 0..<180 {
            controller.step(deltaTime: 1.0 / 60.0)
        }
        let worldForRightGaze = controller.worldPosition(for: window)
        XCTAssertEqual(worldForRightGaze.x, 1.55, accuracy: 0.01)
        XCTAssertEqual(worldForRightGaze.z, 0, accuracy: 0.01)
    }

    @MainActor
    func testSpotlightHUDOffsetClampsToComfortableBounds() {
        let controller = SpatialTurntableController()
        controller.setSpotlightHUDOffset(SIMD3<Float>(5.0, -4.0, 2.0))

        XCTAssertEqual(controller.spotlightHUDOffset.x, SpatialTurntableController.spotlightMaxBounds.x, accuracy: 1e-5)
        XCTAssertEqual(controller.spotlightHUDOffset.y, SpatialTurntableController.spotlightMinBounds.y, accuracy: 1e-5)
        XCTAssertEqual(controller.spotlightHUDOffset.z, SpatialTurntableController.spotlightMaxBounds.z, accuracy: 1e-5)
    }

    // MARK: - PeripheralIndicatorLayout Tests

    func testPeripheralCentralFOVHasZeroOpacityAndSmoothRampFrom26To38Degrees() {
        let head = makeHeadTransform(position: SIMD3<Float>(0, 1.35, 0))
        let config = PeripheralIndicatorConfig()

        func evalAtDegrees(_ deg: Float) -> PeripheralIndicatorItem {
            let rad = deg * .pi / 180.0
            let world = SIMD3<Float>(1.55 * sin(rad), 1.35, -1.55 * cos(rad))
            return PeripheralIndicatorLayout.evaluate(
                window: PeripheralWindowInput(
                    agentID: "a",
                    displayName: "Agent A",
                    worldPosition: world,
                    flameState: .working
                ),
                headTransform: head,
                config: config
            )
        }

        XCTAssertEqual(evalAtDegrees(0).opacity, 0, accuracy: 1e-5)
        XCTAssertEqual(evalAtDegrees(20).opacity, 0, accuracy: 1e-5)
        XCTAssertEqual(evalAtDegrees(26).opacity, 0, accuracy: 1e-4)

        let at30 = evalAtDegrees(30)
        let at32 = evalAtDegrees(32)
        let at35 = evalAtDegrees(35)
        let at38 = evalAtDegrees(38)
        let at90 = evalAtDegrees(90)

        XCTAssertGreaterThan(at30.opacity, 0)
        XCTAssertLessThan(at30.opacity, at32.opacity)
        XCTAssertLessThan(at32.opacity, at35.opacity)
        XCTAssertLessThan(at35.opacity, 1.0)
        XCTAssertEqual(at38.opacity, 1.0, accuracy: 1e-4)
        XCTAssertEqual(at90.opacity, 1.0, accuracy: 1e-4)

        // Slide-in progress pulls indicator inward from periphery as opacity increases.
        XCTAssertGreaterThan(at30.normalizedPosition.x, at38.normalizedPosition.x)

        // Central-FOV window must be excluded from visible layout list.
        let centralLayout = PeripheralIndicatorLayout.layout(
            windows: [
                PeripheralWindowInput(
                    agentID: "center",
                    displayName: "Center",
                    worldPosition: SIMD3<Float>(0, 1.35, -1.55),
                    flameState: .none
                )
            ],
            headTransform: head,
            config: config
        )
        XCTAssertTrue(centralLayout.isEmpty)
    }

    func testPeripheralPlacementForLeftRightBehindAndFlameStates() throws {
        let head = makeHeadTransform(position: SIMD3<Float>(0, 1.35, 0))
        let windows = [
            PeripheralWindowInput(
                agentID: "left",
                displayName: "Left Agent",
                worldPosition: SIMD3<Float>(-1.55, 1.35, -0.30),
                flameState: .working
            ),
            PeripheralWindowInput(
                agentID: "right",
                displayName: "Right Agent",
                worldPosition: SIMD3<Float>(1.55, 1.35, -0.30),
                flameState: .answered
            ),
            PeripheralWindowInput(
                agentID: "behind",
                displayName: "Behind Agent",
                worldPosition: SIMD3<Float>(0.20, 1.35, 1.55),
                flameState: .none
            )
        ]

        let items = PeripheralIndicatorLayout.layout(windows: windows, headTransform: head)
        XCTAssertEqual(items.count, 3)

        let leftItem = try XCTUnwrap(items.first { $0.agentID == "left" })
        let rightItem = try XCTUnwrap(items.first { $0.agentID == "right" })
        let behindItem = try XCTUnwrap(items.first { $0.agentID == "behind" })

        XCTAssertEqual(leftItem.edgeSide, .left)
        XCTAssertLessThan(leftItem.normalizedPosition.x, 0)
        XCTAssertEqual(leftItem.flameState, .working)
        XCTAssertEqual(leftItem.displayName, "Left Agent")
        XCTAssertFalse(leftItem.isBehindUser)

        XCTAssertEqual(rightItem.edgeSide, .right)
        XCTAssertGreaterThan(rightItem.normalizedPosition.x, 0)
        XCTAssertEqual(rightItem.flameState, .answered)
        XCTAssertEqual(rightItem.displayName, "Right Agent")
        XCTAssertFalse(rightItem.isBehindUser)

        XCTAssertTrue(behindItem.isBehindUser)
        XCTAssertEqual(behindItem.opacity, 1.0, accuracy: 1e-4)
        XCTAssertEqual(behindItem.edgeSide, .right)
    }

    func testPeripheralVerticalOverlapSeparationKeepsStackedIndicatorsLegible() {
        let head = makeHeadTransform(position: SIMD3<Float>(0, 1.35, 0))
        let config = PeripheralIndicatorConfig(minVerticalSpacingNormalized: 0.24)

        // Three windows stacked at nearly identical elevation on the right side.
        let windows = [
            PeripheralWindowInput(agentID: "r1", displayName: "One", worldPosition: SIMD3<Float>(1.55, 1.35, -0.2), flameState: .working),
            PeripheralWindowInput(agentID: "r2", displayName: "Two", worldPosition: SIMD3<Float>(1.55, 1.36, 0.0), flameState: .answered),
            PeripheralWindowInput(agentID: "r3", displayName: "Three", worldPosition: SIMD3<Float>(1.55, 1.37, 0.2), flameState: .none)
        ]

        let items = PeripheralIndicatorLayout.layout(windows: windows, headTransform: head, config: config)
        XCTAssertEqual(items.count, 3)

        let sortedY = items.map(\.normalizedPosition.y).sorted()
        XCTAssertGreaterThanOrEqual(sortedY[1] - sortedY[0], config.minVerticalSpacingNormalized - 0.005)
        XCTAssertGreaterThanOrEqual(sortedY[2] - sortedY[1], config.minVerticalSpacingNormalized - 0.005)
    }

    @MainActor
    func testPeripheralLayoutUpdatesContinuouslyWithHeadYawAndTurntableYaw() {
        let controller = SpatialTurntableController()
        controller.syncOpenWindows(agentIDs: ["front"])

        // Initially straight ahead -> not off-screen.
        let headStraight = makeHeadTransform(position: SIMD3<Float>(0, 1.35, 0), yawRadians: 0)
        let initiallyVisible = PeripheralIndicatorLayout.layout(
            controller: controller,
            headTransform: headStraight,
            displayNameForAgent: { $0 },
            flameStateForAgent: { _ in .working }
        )
        XCTAssertTrue(initiallyVisible.isEmpty)

        // User turns head 50 degrees right (yaw = -50 deg) -> window now appears on the LEFT edge.
        let headTurnedRight = makeHeadTransform(
            position: SIMD3<Float>(0, 1.35, 0),
            yawRadians: -50.0 * .pi / 180.0
        )
        let afterHeadTurn = PeripheralIndicatorLayout.layout(
            controller: controller,
            headTransform: headTurnedRight,
            displayNameForAgent: { $0 },
            flameStateForAgent: { _ in .working }
        )
        XCTAssertEqual(afterHeadTurn.count, 1)
        XCTAssertEqual(afterHeadTurn[0].edgeSide, .left)
        XCTAssertEqual(afterHeadTurn[0].opacity, 1.0, accuracy: 1e-4)

        // Now keep head straight and rotate turntable by -50 degrees -> window swings +50 deg right -> RIGHT edge.
        controller.applyManualTurntableDelta(-50.0 * .pi / 180.0)
        let afterTurntableSpin = PeripheralIndicatorLayout.layout(
            controller: controller,
            headTransform: headStraight,
            displayNameForAgent: { $0 },
            flameStateForAgent: { _ in .answered }
        )
        XCTAssertEqual(afterTurntableSpin.count, 1)
        XCTAssertEqual(afterTurntableSpin[0].edgeSide, .right)
        XCTAssertEqual(afterTurntableSpin[0].flameState, .answered)
        XCTAssertEqual(afterTurntableSpin[0].opacity, 1.0, accuracy: 1e-4)
    }
}
