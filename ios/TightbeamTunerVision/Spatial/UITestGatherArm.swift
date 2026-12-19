#if DEBUG
import Foundation
import RealityKit
import UIKit
import simd

/// Stands in for a fist and its forearm in UI tests of the one-fist gather, since the simulator
/// tracks no hands, and tells the test what is drawn, since the Immersive Space's panels are not
/// exposed to it.
///
/// `TUNER_UITEST_FORCE_GATHER` holds a fist low in front of the head. `TUNER_UITEST_GATHER_ARM`
/// holds the arm in each of its poses in turn for `holdTime`, the last for good: the palm's place
/// from the head in meters and the way the forearm points, level with the floor, as
/// `x,y,z,x,y,z`, with spaces between poses. The arm is drawn, so a capture shows what it covers.
/// With `TUNER_UITEST_GATHER_ARM_REPORT` set to an address, the app asks for it twice a second
/// with what it has drawn in the query's `state`.
@MainActor
struct UITestGatherArm {
    static let holdTime: Float = 10

    private struct Pose {
        var palm: SIMD3<Float>
        var forearm: SIMD3<Float>
    }

    private static let poses: [Pose] = {
        let environment = ProcessInfo.processInfo.environment
        let poses = (environment["TUNER_UITEST_GATHER_ARM"] ?? "").split(separator: " ").compactMap { pose -> Pose? in
            let parts = pose.split(separator: ",").compactMap { Float($0) }
            guard parts.count == 6 else { return nil }
            return Pose(palm: SIMD3(parts[0], parts[1], parts[2]), forearm: simd_normalize(SIMD3(parts[3], parts[4], parts[5])))
        }
        guard poses.isEmpty, environment["TUNER_UITEST_FORCE_GATHER"] != nil else { return poses }
        return [Pose(palm: SIMD3(0.06, -0.12, -0.42), forearm: simd_normalize(SIMD3(-0.15, 0.3, -0.2)))]
    }()
    private static let address = ProcessInfo.processInfo.environment["TUNER_UITEST_GATHER_ARM_REPORT"]

    struct Report: Codable {
        struct Flag: Codable {
            var name: String
            var isRight: Bool
            var opacity: Float
            /// Bottom left, bottom right, top right and top left as the eye sees it, with no flame.
            var corners: [[Float]]
        }

        /// Which of the poses this is, and for how long it has been held, in seconds.
        var pose: Int
        var held: Float
        /// Everything here is in meters in the room.
        var eye: [Float]
        /// The left and the right one; `eye` is midway.
        var eyes: [[Float]]
        var palm: [Float]
        var forearm: [Float]
        /// The arm as the app takes it to be: centers and radii of balls.
        var arm: [[Float]]
        /// The middle of each piece of the ring's line.
        var ring: [[Float]]
        var lineOpacity: Float
        var flags: [Flag]
    }

    private var time: Float = 0
    private var untilReport: Float = 0
    private var hand: HandJointSample?
    private var drawnArm: Entity?

    /// Which of the poses this is, and for how long it has been held, in seconds.
    var index: Int { min(Int(time / Self.holdTime), Self.poses.count - 1) }
    var held: Float { time - Float(index) * Self.holdTime }

    /// The hand in `head`'s space this frame, drawn on `parent`, which is there too.
    mutating func hand(deltaTime: Float, head: simd_float4x4, on parent: Entity) -> HandJointSample? {
        guard !Self.poses.isEmpty else { return nil }
        time += deltaTime
        let pose = Self.poses[index]
        // The way the head faces, level with the floor.
        let yaw = atan2(head.columns.2.x, head.columns.2.z)
        let room = head.inverse * Transform(
            rotation: simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)),
            translation: SIMD3(head.columns.3.x, head.columns.3.y, head.columns.3.z)
        ).matrix
        let hand = Self.fist(pose).mapped { point in
            let point = room * SIMD4(point, 1)
            return SIMD3(point.x, point.y, point.z)
        }
        self.hand = hand
        draw(hand, on: parent)
        return hand
    }

    private static func fist(_ pose: Pose) -> HandJointSample {
        let (palm, along) = (pose.palm, pose.forearm)
        let level = simd_cross(along, abs(along.y) < 0.95 ? SIMD3(0, 1, 0) : SIMD3(0, 0, 1))
        let across = simd_normalize(level)
        let wrist = palm - along * 0.05
        return HandJointSample(
            wrist: wrist, palmCenter: palm,
            indexKnuckle: palm + along * 0.033 - across * 0.025, indexTip: palm + along * 0.01 - across * 0.02,
            middleKnuckle: palm + along * 0.035, middleTip: palm + along * 0.01,
            ringKnuckle: palm + along * 0.032 + across * 0.02, ringTip: palm + along * 0.01 + across * 0.018,
            littleKnuckle: palm + along * 0.028 + across * 0.038, littleTip: palm + along * 0.008 + across * 0.034,
            forearm: wrist - along * 0.12
        )
    }

    private mutating func draw(_ hand: HandJointSample, on parent: Entity) {
        let arm = drawnArm ?? {
            let skin = SimpleMaterial(color: UIColor(red: 0.72, green: 0.52, blue: 0.42, alpha: 1), roughness: 0.9, isMetallic: false)
            let arm = Entity()
            arm.name = "uitest-arm"
            arm.addChild(ModelEntity(mesh: .generateSphere(radius: 0.045), materials: [skin]))
            let forearm = ModelEntity(mesh: .generateCylinder(height: 0.3, radius: 0.033), materials: [skin])
            forearm.position.y = -0.17
            arm.addChild(forearm)
            return arm
        }()
        if arm.parent !== parent { parent.addChild(arm) }
        arm.position = hand.palmCenter
        arm.orientation = simd_quatf(from: SIMD3(0, 1, 0), to: hand.forearmDirection)
        drawnArm = arm
    }

    mutating func report(
        deltaTime: Float, head: simd_float4x4, ring: [SIMD3<Float>], lineOpacity: Float,
        flags: [String: (entity: Entity, model: PeripheralIndicatorModel)]
    ) {
        guard let address = Self.address, let hand, lineOpacity > 0 else { return }
        untilReport -= deltaTime
        guard untilReport <= 0 else { return }
        untilReport = 0.5
        func room(_ point: SIMD3<Float>, in matrix: simd_float4x4) -> [Float] {
            let point = matrix * SIMD4(point, 1)
            return [point.x, point.y, point.z].map { ($0 * 100_000).rounded() / 100_000 }
        }
        let forearm = head * SIMD4(hand.forearmDirection, 0)
        let report = Report(
            pose: index, held: held,
            eye: room(.zero, in: head), eyes: PeripheralIndicatorRing.eyes.map { room($0, in: head) }, palm: room(hand.palmCenter, in: head), forearm: [forearm.x, forearm.y, forearm.z],
            arm: PeripheralIndicatorRing.armBalls(hand).map { room($0.center, in: head) + [$0.radius] },
            ring: ring.map { room($0, in: matrix_identity_float4x4) }, lineOpacity: lineOpacity,
            flags: flags.map { name, flag in
                let half = SIMD2(Float(flag.model.flagSize.width), Float(flag.model.flagSize.height)) / 2 / ImmersiveSpotlightHUD.pointsPerMeter
                let matrix = flag.entity.transformMatrix(relativeTo: nil)
                return Report.Flag(
                    name: name, isRight: flag.model.side == .right,
                    opacity: flag.entity.components[OpacityComponent.self]?.opacity ?? 1,
                    corners: [SIMD2<Float>(-1, -1), SIMD2(1, -1), SIMD2(1, 1), SIMD2(-1, 1)].map { room(SIMD3($0 * half, 0), in: matrix) }
                )
            }
        )
        guard let state = try? JSONEncoder().encode(report), var components = URLComponents(string: address) else { return }
        components.queryItems = [URLQueryItem(name: "state", value: String(decoding: state, as: UTF8.self))]
        if let url = components.url { URLSession.shared.dataTask(with: url).resume() }
    }
}
#endif
