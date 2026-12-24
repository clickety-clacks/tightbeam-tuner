import simd
import XCTest
@testable import TightbeamTunerVision

@MainActor
final class HeadStabilityTests: XCTestCase {
    private let radians = Float.pi / 180

    private func head(yaw: Float, pitch: Float = 0, at eye: SIMD3<Float> = .zero) -> simd_float4x4 {
        var head = simd_float4x4(simd_quatf(angle: -yaw * radians, axis: [0, 1, 0])
            * simd_quatf(angle: pitch * radians, axis: [1, 0, 0]))
        head.columns.3 = SIMD4(eye, 1)
        return head
    }

    private func ray(_ head: simd_float4x4) -> SIMD3<Float> {
        let forward = -head.columns.2
        return SIMD3(forward.x, forward.y, forward.z)
    }

    func testSettledWindowWorldPosesAndSizeHoldAcrossSmallHeadBobs() throws {
        let eye = SIMD3<Float>(0, 1.4, 0)
        let rest = head(yaw: 0, at: eye)
        let cases = [("rotation", true, false, true), ("translation", false, true, true),
                     ("mixed", true, true, true), ("off", true, true, false)]
        for (name, turns, translates, stable) in cases {
            let controller = SpatialTurntableController()
            let ids = ["front", "neighbor", "rear", "side"]
            controller.headStabilityZone = stable ? 3 * radians : 0
            controller.headStabilityRamp = 4 * radians
            // The front window, 1.35 m away, is drawn 40 cm nearer.
            controller.setDepth(0.95)
            controller.arrangeAroundHead(agentIDs: ids, headTransform: rest)
            let locations: [SIMD3<Float>] = [[0, 1.4, -1.35], [0.45, 1.4, -1.28], [0.01, 1.63, -1.98], [1.1, 1.4, -1.1]]
            for (id, position) in zip(ids, locations) { controller.moveWindow(agentID: id, toLocalPosition: position, headTransform: rest) }
            controller.restoreOverlaps([:])
            for _ in 0..<540 { controller.step(deltaTime: 1 / 90, headTransform: rest) }
            let anchors = controller.savedCustomPlacements
            let original = Dictionary(uniqueKeysWithValues: controller.windows.map { window in
                let shown = controller.drawnWindow(window)
                return (window.agentID, (controller.worldPosition(for: shown), SIMD2(shown.localYaw, shown.localPitch), controller.drawnScale(window.agentID)))
            })
            let front = try XCTUnwrap(controller.window(for: "front"))
            XCTAssertEqual(simd_distance(front.localPosition, eye) - simd_distance(controller.drawnWindow(front).localPosition, eye), 0.4, accuracy: 0.005)
            XCTAssertFalse(controller.peeks.isEmpty)
            var peakPosition: Float = 0, peakScale: Float = 0, peakFacing: Float = 0
            for frame in 0..<235 {
                let phase = Float(frame) / 24
                let bob = translates ? SIMD3<Float>(0.010 * sin(phase), 0.006 * cos(phase), 0.007 * sin(phase * 0.7)) : .zero
                let raw = head(yaw: turns ? 1.3 * sin(phase) : 0, pitch: turns ? 1.2 * cos(phase) : 0, at: eye + bob)
                controller.step(deltaTime: 1 / 90, headTransform: raw)
                XCTAssertEqual(controller.latestHeadTransform.columns.3, raw.columns.3)
                for window in controller.windows {
                    let shown = controller.drawnWindow(window)
                    let (position, facing, scale) = try XCTUnwrap(original[window.agentID])
                    peakPosition = max(peakPosition, simd_distance(controller.worldPosition(for: shown), position))
                    peakFacing = max(peakFacing, simd_distance(SIMD2(shown.localYaw, shown.localPitch), facing))
                    peakScale = max(peakScale, abs(controller.drawnScale(window.agentID) - scale))
                }
            }
            print("WINDOW_BOB \(name): \(peakPosition) m, scale \(peakScale), facing \(peakFacing) rad")
            if stable {
                XCTAssertEqual(peakPosition, 0, accuracy: 1e-5, name)
                XCTAssertEqual(peakFacing, 0, accuracy: 1e-5, name)
                XCTAssertEqual(peakScale, 0, accuracy: 1e-6, name)
            } else {
                XCTAssertGreaterThan(peakPosition, 0.001)
                XCTAssertGreaterThan(peakScale, 0.001)
            }
            XCTAssertEqual(controller.savedCustomPlacements, anchors)
        }
    }

    func testTurnReseatsWithoutASnapWhileHeadSwayContinues() throws {
        let controller = SpatialTurntableController()
        let eye = SIMD3<Float>(0, 1.4, 0)
        let start = head(yaw: 0, at: eye)
        controller.headStabilityZone = 3 * radians
        controller.headStabilityRamp = 4 * radians
        controller.setDepth(1.1)
        controller.arrangeAroundHead(agentIDs: ["front", "side"], headTransform: start)
        controller.moveWindow(agentID: "front", toLocalPosition: eye + [0, 0, -1.5], headTransform: start)
        controller.moveWindow(agentID: "side", toLocalPosition: eye + [1.1, 0, -1.1], headTransform: start)
        for _ in 0..<540 { controller.step(deltaTime: 1 / 90, headTransform: start) }
        for frame in 1...27 {
            let t = Float(frame) / 27
            let turn = 5 * t * t * (3 - 2 * t)
            controller.step(deltaTime: 1 / 90, headTransform: head(yaw: turn, at: eye))
        }
        func sway(_ frame: Int, amplitude: Float = 0.003) {
            let phase = Float(frame) / 90 * 2 * Float.pi
            let offset = amplitude * SIMD3(sin(0.23 * phase), sin(0.31 * phase + 1.3), sin(0.41 * phase + 2.1))
            let pose = head(yaw: 5 + 0.03 * sin(0.17 * phase), pitch: 0.04 * sin(0.29 * phase + 1), at: eye + offset)
            controller.step(deltaTime: 1 / 90, headTransform: pose)
        }
        var previous = try XCTUnwrap(controller.stabilizedHeadTransform), reseated: Int?
        for frame in 1...180 {
            sway(frame)
            let current = try XCTUnwrap(controller.stabilizedHeadTransform)
            if ray(current) == ray(previous), current.columns.3 == previous.columns.3,
               simd_distance(ray(current), ray(head(yaw: 5))) < 0.0015 {
                reseated = frame
                break
            }
            previous = current
        }
        let settledFrame = try XCTUnwrap(reseated, "A 5° turn must reseat within two seconds under continued 3 mm sway")
        let effect = try XCTUnwrap(controller.stabilizedHeadTransform)
        XCTAssertEqual(effect.columns.3, previous.columns.3)
        XCTAssertEqual(ray(effect), ray(previous))
        print("WINDOW_BOB reseated after \(Float(settledFrame) / 90) s of continued sway")
        // Allow the existing layout and size springs to catch up to the reseated pose.
        for frame in (settledFrame + 1)...(settledFrame + 360) { sway(frame) }
        let anchors = controller.savedCustomPlacements
        let poses = controller.windows.map { controller.worldPosition(for: controller.drawnWindow($0)) }
        let scales = controller.windows.map { controller.drawnScale($0.agentID) }
        for frame in (settledFrame + 361)...(settledFrame + 520) {
            sway(frame, amplitude: 0.007)
            XCTAssertEqual(controller.stabilizedHeadTransform?.columns.3, effect.columns.3)
            for (i, window) in controller.windows.enumerated() {
                XCTAssertLessThan(simd_distance(controller.worldPosition(for: controller.drawnWindow(window)), poses[i]), 1e-5)
                XCTAssertEqual(controller.drawnScale(window.agentID), scales[i], accuracy: 1e-6)
            }
        }
        XCTAssertEqual(controller.savedCustomPlacements, anchors)
    }

    func testRestingConeHoldsDirectionAndEffectEye() throws {
        var filter = HeadStability()
        let rest = head(yaw: 112, pitch: -29, at: [0, 1.6, 0])
        filter.step(raw: rest, isTracked: true, deadZone: 3 * radians, ramp: 4 * radians, deltaTime: 1 / 90)
        let direction = ray(try XCTUnwrap(filter.transform))
        for frame in 0..<90 {
            let bob = sin(Float(frame) / 8)
            let raw = head(yaw: 112 + 1.25 * bob, pitch: -29 - 1.75 * bob, at: [0.015 * bob, 1.6, 0])
            filter.step(raw: raw, isTracked: true, deadZone: 3 * radians, ramp: 4 * radians, deltaTime: 1 / 90)
            let effect = try XCTUnwrap(filter.transform)
            XCTAssertEqual(ray(effect), direction)
            XCTAssertEqual(effect.columns.3, rest.columns.3)
        }
    }

    func testRampEntryAndTurnSettleAtTheNewHeadingAtDifferentFrameRates() throws {
        var finalDuringTurn: [SIMD3<Float>] = []
        for fps: Float in [30, 60, 90, 120] {
            let dt = 1 / fps
            var filter = HeadStability()
            let rest = head(yaw: 63, pitch: 27)
            func step(_ raw: simd_float4x4) throws -> SIMD3<Float> {
                filter.step(raw: raw, isTracked: true, deadZone: 3 * radians, ramp: 5 * radians, deltaTime: dt)
                return ray(try XCTUnwrap(filter.transform))
            }
            let start = try step(rest)
            let edge = try step(head(yaw: 63, pitch: 30.1))
            XCTAssertGreaterThan(simd_distance(edge, start), 0)
            XCTAssertLessThan(simd_distance(edge, start), 0.001)
            for frame in 1...Int(fps) {
                let t = Float(frame) / fps
                let raw = head(yaw: 63 + 100 * t, pitch: 27 - 60 * t)
                let tracked = try step(raw)
                XCTAssertEqual(simd_length(tracked), 1, accuracy: 1e-5)
                if frame == Int(fps) { finalDuringTurn.append(tracked) }
            }
            let newRest = head(yaw: 163, pitch: -33)
            for _ in 0..<Int(fps) { _ = try step(newRest) }
            let settled = try step(newRest)
            XCTAssertLessThan(simd_distance(settled, ray(newRest)), 0.001)
            XCTAssertEqual(try step(head(yaw: 164, pitch: -32)), settled)
        }
        for tracked in finalDuringTurn.dropFirst() {
            XCTAssertLessThan(simd_distance(tracked, finalDuringTurn[0]), 0.026)
        }
    }

    func testLossFreezesDirectionResumeSeedsARestAndZeroBypasses() throws {
        var filter = HeadStability()
        let initial = head(yaw: 25, pitch: -10)
        let resumed = head(yaw: -135, pitch: 55, at: [0.2, 1.5, 0.3])
        filter.step(raw: initial, isTracked: true, deadZone: 3 * radians, ramp: 4 * radians, deltaTime: 1 / 90)
        let first = ray(try XCTUnwrap(filter.transform))
        filter.step(raw: resumed, isTracked: false, deadZone: 3 * radians, ramp: 4 * radians, deltaTime: 1 / 90)
        XCTAssertEqual(ray(try XCTUnwrap(filter.transform)), first)
        filter.step(raw: resumed, isTracked: true, deadZone: 3 * radians, ramp: 4 * radians, deltaTime: 1 / 90)
        XCTAssertLessThan(simd_distance(ray(try XCTUnwrap(filter.transform)), ray(resumed)), 1e-5)
        let snap = head(yaw: -111, pitch: 40)
        filter.step(raw: snap, isTracked: true, deadZone: 3 * radians, ramp: 0, deltaTime: 1 / 90)
        XCTAssertLessThan(simd_distance(ray(try XCTUnwrap(filter.transform)), ray(snap)), 1e-5)
        filter.step(raw: initial, isTracked: true, deadZone: 0, ramp: 12 * radians, deltaTime: 1 / 90)
        XCTAssertNil(filter.transform)
    }

    func testResumeInsideZoneAndTranslationOutsideIt() throws {
        var filter = HeadStability()
        let eye = SIMD3<Float>(0, 1.4, 0)
        let rest = head(yaw: 20, at: eye)
        func step(_ pose: simd_float4x4, tracked: Bool = true) {
            filter.step(raw: pose, isTracked: tracked, deadZone: 3 * radians, ramp: 4 * radians, deltaTime: 1 / 90)
        }
        step(rest)
        let held = try XCTUnwrap(filter.transform)
        let smallBob = head(yaw: 21, at: eye + [0.01, 0.005, 0])
        step(smallBob, tracked: false)
        step(smallBob)
        XCTAssertEqual(filter.transform?.columns.3, held.columns.3)
        XCTAssertEqual(ray(try XCTUnwrap(filter.transform)), ray(held))

        let moved = head(yaw: 20, at: eye + [0.065, 0, 0])
        step(moved)
        let first = try XCTUnwrap(filter.transform).columns.3.x
        XCTAssertGreaterThan(first, held.columns.3.x)
        XCTAssertLessThan(first, moved.columns.3.x)
        for _ in 0..<180 { step(moved) }
        let settled = try XCTUnwrap(filter.transform).columns.3
        XCTAssertLessThan(simd_distance(settled, moved.columns.3), 0.00035)
        step(head(yaw: 21, at: eye + [0.075, 0.005, 0]))
        XCTAssertEqual(filter.transform?.columns.3, settled)
    }

    func testRealHeadClearanceOverridesAFixedEffectEye() throws {
        let controller = SpatialTurntableController()
        let eye = SIMD3<Float>(0, 1.4, 0)
        let rest = head(yaw: 0, at: eye)
        controller.headStabilityZone = 3 * radians
        controller.headStabilityRamp = 4 * radians
        controller.setDepth(0.35)
        controller.arrangeAroundHead(agentIDs: ["near"], headTransform: rest)
        controller.moveWindow(agentID: "near", toLocalPosition: eye + [0, 0, -0.46], headTransform: rest)
        for _ in 0..<500 { controller.step(deltaTime: 1 / 90, headTransform: rest) }
        let closerEye = eye + SIMD3<Float>(0, 0, -0.01)
        controller.step(deltaTime: 1 / 90, headTransform: head(yaw: 0, at: closerEye))
        XCTAssertEqual(controller.effectEye, eye)
        let near = try XCTUnwrap(controller.window(for: "near"))
        XCTAssertEqual(simd_distance(controller.drawnWindow(near).localPosition, closerEye), 0.35, accuracy: 1e-5)
        XCTAssertEqual(controller.savedCustomPlacements["near"], near.localPosition)
    }

    func testHeldWindowKeepsTheRawHandGripWithAStabilizedEye() throws {
        let controller = SpatialTurntableController()
        let eye = SIMD3<Float>(0, 1.4, 0)
        let rest = head(yaw: 0, at: eye)
        controller.headStabilityZone = 3 * radians
        controller.headStabilityRamp = 4 * radians
        controller.setDepth(1.1)
        controller.arrangeAroundHead(agentIDs: ["held"], headTransform: rest)
        controller.moveWindow(agentID: "held", toLocalPosition: eye + [0, 0, -1.5], headTransform: rest)
        for _ in 0..<540 { controller.step(deltaTime: 1 / 90, headTransform: rest) }
        let bob = head(yaw: 1, at: eye + [0.011, 0.006, -0.006])
        controller.step(deltaTime: 1 / 90, headTransform: bob)
        let window = try XCTUnwrap(controller.window(for: "held"))
        let before = controller.drawnWindow(window).localPosition
        let bar = SIMD3<Float>(0.02, -0.23, ChatWindowControlLayout.frontOffset)
        let grip = before + controller.drawnOrientation(window).act(bar * controller.drawnScale("held"))
        XCTAssertTrue(controller.beginDrag(agentID: "held", at: grip))
        let picked = try XCTUnwrap(controller.window(for: "held"))
        XCTAssertEqual(controller.drawnWindow(picked).localPosition, before)
        let next = grip + SIMD3<Float>(0.05, 0.02, 0)
        controller.moveHand(to: next)
        let held = try XCTUnwrap(controller.window(for: "held"))
        let drawnGrip = controller.drawnWindow(held).localPosition
            + controller.drawnOrientation(held).act(bar * controller.drawnScale("held"))
        let error = simd_distance(drawnGrip, next)
        print("WINDOW_BOB held grip error \(error) m")
        XCTAssertLessThan(error, 1e-4)
        XCTAssertEqual(controller.effectEye, eye)
        controller.endHandMoves()
        XCTAssertTrue(controller.windowCoasts.isEmpty)

        // A quick pull toward the eye while Depth eases out, from the bobbed head, and letting go
        // part way through: the grip moves as far as the hand, and the release cannot jump.
        let (released, drag) = try SpatialTurntableController.radialDrag({
            let controller = SpatialTurntableController()
            controller.headStabilityZone = 3 * radians
            controller.headStabilityRamp = 4 * radians
            controller.setDepth(1.1)
            controller.arrangeAroundHead(agentIDs: ["held"], headTransform: rest)
            controller.moveWindow(agentID: "held", toLocalPosition: eye + [0, 0, -1.5], headTransform: rest)
            for _ in 0..<540 { controller.step(deltaTime: 1 / 90, headTransform: rest) }
            controller.step(deltaTime: 1 / 90, headTransform: bob)
            return controller
        }, id: "held", spot: bar, radial: -0.2, seconds: 0.2, releaseAfter: 0.2, head: bob)
        print("WINDOW_BOB quick pull: pickup \(drag.pickupError) m, worst radial error \(drag.worstError) m, release jump \(drag.releaseJump) m")
        XCTAssertLessThan(drag.pickupError, 1e-4)
        XCTAssertLessThan(drag.worstError, 0.008)
        XCTAssertGreaterThan(drag.progressAtRelease, 0.3)
        XCTAssertLessThan(drag.releaseJump, 1e-4)
        XCTAssertEqual(released.effectEye, eye)
    }

    func testATurnJustBeyondTheZoneStillFinishesAndEstablishesItsNewRest() throws {
        var filter = HeadStability()
        func step(_ raw: simd_float4x4) throws -> SIMD3<Float> {
            filter.step(raw: raw, isTracked: true, deadZone: 3 * radians, ramp: 12 * radians, deltaTime: 1 / 90)
            return ray(try XCTUnwrap(filter.transform))
        }
        _ = try step(head(yaw: 0))
        let rest = head(yaw: 3.1)
        for _ in 0..<135 { _ = try step(rest) }
        let direction = try step(rest)
        XCTAssertLessThan(simd_distance(direction, ray(rest)), 0.001)
        XCTAssertEqual(try step(head(yaw: 5)), direction)
    }

    func testNearEdgeTurnMatchesAcrossFrameSplitsBeforeSettling() throws {
        let start = head(yaw: 0)
        let target = head(yaw: 2.1)
        func samples(fps: Int) throws -> [Float] {
            var filter = HeadStability()
            let dt = 1 / Float(fps)
            filter.step(raw: start, isTracked: true, deadZone: 2 * radians, ramp: 4 * radians, deltaTime: dt)
            var readings: [Float] = []
            for frame in 1...(fps * 3 / 10) {
                filter.step(raw: target, isTracked: true, deadZone: 2 * radians, ramp: 4 * radians, deltaTime: dt)
                if frame.isMultiple(of: fps / 10) {
                    let direction = ray(try XCTUnwrap(filter.transform))
                    readings.append(atan2(direction.x, -direction.z) / radians)
                }
            }
            return readings
        }
        let slower = try samples(fps: 30)
        let faster = try samples(fps: 120)
        XCTAssertGreaterThan(slower[2], 1)
        XCTAssertLessThan(slower[2], 2)
        for (a, b) in zip(slower, faster) { XCTAssertEqual(a, b, accuracy: 0.002) }
    }

    func testEffectRayAndScalingUseTheSameDirectionWhilePWIPlacementStaysRaw() throws {
        let controller = SpatialTurntableController()
        let rest = head(yaw: 0)
        controller.headStabilityZone = 4 * radians
        controller.headStabilityRamp = 4 * radians
        controller.step(deltaTime: 1 / 90, headTransform: rest)
        let position = SIMD3<Float>(0.75, 0, -1)
        let firstScale = controller.edgeScale(at: position)
        let raw = head(yaw: 3)
        controller.step(deltaTime: 1 / 90, headTransform: raw)
        XCTAssertEqual(controller.headRay.direction, ray(rest))
        XCTAssertEqual(ray(controller.latestHeadTransform), ray(raw))
        XCTAssertEqual(controller.edgeScale(at: position), firstScale)

        var panel = matrix_identity_float4x4
        panel.columns.3 = SIMD4(position, 1)
        let window = PeripheralWindowInput(agentID: "threshold", panel: SpatialPanel(
            transform: panel, lower: [-0.2, -0.2], upper: [0.2, 0.2]
        ))
        func indicators(appearanceHead: simd_float4x4?) -> [PeripheralIndicatorTarget] {
            PeripheralIndicatorLayout.layout(windows: [window], agentList: nil, headTransform: raw,
                                              appearanceHalfAngles: SIMD2(35, 35) * radians,
                                              appearanceHead: appearanceHead)
        }
        XCTAssertTrue(indicators(appearanceHead: nil).isEmpty)
        XCTAssertEqual(indicators(appearanceHead: controller.stabilizedHeadTransform).first?.agentID, "threshold")

        controller.headStabilityZone = 0
        controller.step(deltaTime: 1 / 90, headTransform: raw)
        XCTAssertEqual(controller.headRay.direction, ray(raw))
        XCTAssertNotEqual(controller.edgeScale(at: position), firstScale)
        XCTAssertTrue(indicators(appearanceHead: controller.stabilizedHeadTransform).isEmpty)
    }
}
