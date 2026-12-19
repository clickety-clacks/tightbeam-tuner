#if DEBUG
import Foundation
import RealityKit
import simd

/// Stands in for the fist in a UI test that drags windows during a gather, since the simulator
/// tracks no hands, and tells the test where the windows are, since it does not expose the
/// Immersive Space's panels. With `TUNER_UITEST_GATHER_DRAG` set to an address, the app asks for it
/// five times a second with the windows in the query's `state`, and the answer says whether the
/// left hand is a `fist` or open. The fist goes through the same gesture as a tracked one.
@MainActor
final class UITestGatherDrag {
    struct Report: Codable {
        struct Window: Codable {
            var key: String
            /// Where its center is in the space, in meters.
            var position: [Float]
            var isDragged: Bool
            var opacity: Float
        }

        var isGathering: Bool
        var windows: [Window]
    }

    private static let address = ProcessInfo.processInfo.environment["TUNER_UITEST_GATHER_DRAG"]

    private var isFist = false
    private var untilReport: Float = 0

    /// The left fist, low and to the left in front of `head`, while the test holds it closed.
    func fist(head: simd_float4x4) -> HandJointSample? {
        guard isFist else { return nil }
        func world(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> {
            let point = head * SIMD4(x, y, z, 1)
            return SIMD3(point.x, point.y, point.z)
        }
        let palm = world(-0.16, -0.2, -0.45), knuckle = world(-0.16, -0.2, -0.5)
        return HandJointSample(
            wrist: world(-0.16, -0.2, -0.4), palmCenter: palm,
            indexKnuckle: knuckle, indexTip: palm, middleKnuckle: knuckle, middleTip: palm,
            ringKnuckle: knuckle, ringTip: palm, littleKnuckle: knuckle, littleTip: palm
        )
    }

    func report(deltaTime: Float, turntable: SpatialTurntableController, gather: GatherLook, windows: [String: Entity]) {
        guard let address = Self.address else { return }
        untilReport -= deltaTime
        guard untilReport <= 0 else { return }
        untilReport = 0.2
        let report = Report(isGathering: gather.isGathering, windows: turntable.windows.compactMap { window in
            guard let entity = windows[window.agentID] else { return nil }
            let position = entity.position(relativeTo: nil)
            return Report.Window(
                key: window.agentID, position: [position.x, position.y, position.z],
                isDragged: window.activity == .dragging,
                opacity: entity.components[OpacityComponent.self]?.opacity ?? 1
            )
        })
        guard let state = try? JSONEncoder().encode(report), var components = URLComponents(string: address) else { return }
        components.queryItems = [URLQueryItem(name: "state", value: String(decoding: state, as: UTF8.self))]
        guard let url = components.url else { return }
        Task {
            guard let (answer, _) = try? await URLSession.shared.data(from: url) else { return }
            isFist = String(decoding: answer, as: UTF8.self) == "fist"
        }
    }
}
#endif
