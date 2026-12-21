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
/// `x,y,z,x,y,z`, with spaces between poses. The arm is drawn as the headset shows a real one: over
/// what is behind it, or beneath everything while the app hides the hands.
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
            var isLaidOut: Bool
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
        var areHandsHidden: Bool
        /// The middle of each piece of the ring's line.
        var ring: [[Float]]
        var lineOpacity: Float
        var flags: [Flag]
    }

    private var time: Float = 0
    private var untilReport: Float = 0
    private var palm: SIMD3<Float>?
    private var isHidden = false
    private var drawnArm: Entity?

    /// Which of the poses this is, and for how long it has been held, in seconds.
    var index: Int { min(Int(time / Self.holdTime), Self.poses.count - 1) }
    var held: Float { time - Float(index) * Self.holdTime }

    /// Where the palm is in the room this frame. The arm is drawn on `head`, the one the indicators
    /// ride on.
    mutating func palm(deltaTime: Float, on head: Entity, isHidden: Bool) -> SIMD3<Float>? {
        guard !Self.poses.isEmpty else { return nil }
        time += deltaTime
        self.isHidden = isHidden
        let pose = Self.poses[index], axis = head.transformMatrix(relativeTo: nil).columns.2
        // The way the head faces, level with the floor.
        let level = simd_quatf(angle: atan2(axis.x, axis.z), axis: SIMD3(0, 1, 0))
        let palm = head.position(relativeTo: nil) + level.act(pose.palm)
        self.palm = palm
        let arm = drawnArm ?? Self.makeArm()
        drawnArm = arm
        if arm.parent !== head { head.addChild(arm) }
        arm.setPosition(palm, relativeTo: nil)
        arm.setOrientation(level * simd_quatf(from: SIMD3(0, 1, 0), to: pose.forearm), relativeTo: nil)
        var skin = UnlitMaterial(color: UIColor(red: 0.72, green: 0.52, blue: 0.42, alpha: 1))
        // Anything drawn after it, however far behind it, is then drawn over it.
        skin.writesDepth = !isHidden
        for part in arm.children { (part as? ModelEntity)?.model?.materials = [skin] }
        return palm
    }

    private static func makeArm() -> Entity {
        let arm = Entity()
        arm.name = "uitest-arm"
        arm.addChild(ModelEntity(mesh: .generateSphere(radius: 0.045), materials: []))
        let forearm = ModelEntity(mesh: .generateCylinder(height: 0.3, radius: 0.033), materials: [])
        forearm.position.y = -0.17
        arm.addChild(forearm)
        return arm
    }

    mutating func report(
        deltaTime: Float, head: simd_float4x4, ring: [SIMD3<Float>], lineOpacity: Float,
        flags: [String: (entity: Entity, model: PeripheralIndicatorModel)]
    ) {
        guard let address = Self.address, let palm, lineOpacity > 0 else { return }
        untilReport -= deltaTime
        guard untilReport <= 0 else { return }
        untilReport = 0.5
        func room(_ point: SIMD3<Float>, in matrix: simd_float4x4) -> [Float] {
            let point = matrix * SIMD4(point, 1)
            return [point.x, point.y, point.z].map { ($0 * 100_000).rounded() / 100_000 }
        }
        let eyes = GatherBadgeClearance.Eyes(head: head)
        func array(_ point: SIMD3<Float>) -> [Float] { room(point, in: matrix_identity_float4x4) }
        let report = Report(
            pose: index, held: held,
            eye: array(eyes.center), eyes: [array(eyes.left), array(eyes.right)], palm: array(palm), areHandsHidden: isHidden,
            ring: ring.map(array), lineOpacity: lineOpacity,
            flags: flags.map { name, flag in
                let size = flag.model.flagSize
                let half = SIMD2(Float(size.width), Float(size.height)) / 2 / ImmersiveSpotlightHUD.pointsPerMeter
                let matrix = flag.entity.transformMatrix(relativeTo: nil)
                return Report.Flag(
                    name: name, isRight: flag.model.side == .right,
                    opacity: flag.entity.components[OpacityComponent.self]?.opacity ?? 1,
                    isLaidOut: size.width > 0 && size.height > 0,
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
