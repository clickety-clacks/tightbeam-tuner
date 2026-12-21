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

    func testRestingConeHoldsDirectionButNotEyePosition() throws {
        var filter = HeadStability()
        let rest = head(yaw: 112, pitch: -29)
        filter.step(raw: rest, isTracked: true, deadZone: 3 * radians, ramp: 4 * radians, deltaTime: 1 / 90)
        let direction = ray(try XCTUnwrap(filter.transform(from: rest)))
        for frame in 0..<90 {
            let bob = sin(Float(frame) / 8)
            let raw = head(yaw: 112 + 1.25 * bob, pitch: -29 - 1.75 * bob, at: [0.015 * bob, 1.6, 0])
            filter.step(raw: raw, isTracked: true, deadZone: 3 * radians, ramp: 4 * radians, deltaTime: 1 / 90)
            let effect = try XCTUnwrap(filter.transform(from: raw))
            XCTAssertEqual(ray(effect), direction)
            XCTAssertEqual(effect.columns.3, raw.columns.3)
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
                return ray(try XCTUnwrap(filter.transform(from: raw)))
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
            XCTAssertLessThan(simd_distance(settled, ray(newRest)), 1e-5)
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
        let first = ray(try XCTUnwrap(filter.transform(from: initial)))
        filter.step(raw: resumed, isTracked: false, deadZone: 3 * radians, ramp: 4 * radians, deltaTime: 1 / 90)
        XCTAssertEqual(ray(try XCTUnwrap(filter.transform(from: resumed))), first)
        filter.step(raw: resumed, isTracked: true, deadZone: 3 * radians, ramp: 4 * radians, deltaTime: 1 / 90)
        XCTAssertLessThan(simd_distance(ray(try XCTUnwrap(filter.transform(from: resumed))), ray(resumed)), 1e-5)
        let snap = head(yaw: -111, pitch: 40)
        filter.step(raw: snap, isTracked: true, deadZone: 3 * radians, ramp: 0, deltaTime: 1 / 90)
        XCTAssertLessThan(simd_distance(ray(try XCTUnwrap(filter.transform(from: snap))), ray(snap)), 1e-5)
        filter.step(raw: initial, isTracked: true, deadZone: 0, ramp: 12 * radians, deltaTime: 1 / 90)
        XCTAssertNil(filter.transform(from: initial))
    }

    func testATurnJustBeyondTheZoneStillFinishesAndEstablishesItsNewRest() throws {
        var filter = HeadStability()
        func step(_ raw: simd_float4x4) throws -> SIMD3<Float> {
            filter.step(raw: raw, isTracked: true, deadZone: 3 * radians, ramp: 12 * radians, deltaTime: 1 / 90)
            return ray(try XCTUnwrap(filter.transform(from: raw)))
        }
        _ = try step(head(yaw: 0))
        let rest = head(yaw: 3.1)
        for _ in 0..<135 { _ = try step(rest) }
        let direction = try step(rest)
        XCTAssertLessThan(simd_distance(direction, ray(rest)), 1e-5)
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
                    let direction = ray(try XCTUnwrap(filter.transform(from: target)))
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
