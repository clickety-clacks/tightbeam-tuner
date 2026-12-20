import RealityKit
import simd

/// Where something other than a window stands in the Immersive Space: level, in the space's own
/// coordinates, as the windows' places are. It keeps its place across visits and launches.
struct RoomPlacement: Codable, Equatable {
    var position: SIMD3<Float>
    /// The turn about the vertical, in radians. At `0` it faces the way the user entered.
    var yaw: Float

    static let defaultDistance: Float = 0.8

    enum Direction: String, Codable {
        case front, left
    }

    /// In easy view and reach of the eyes, in front of the windows, turned to the viewer.
    static func inFront(of head: simd_float4x4, distance: Float = defaultDistance, below: Float = 0.12) -> RoomPlacement {
        let level = HeadSpace.leveled(head)
        let back = SIMD3(level.columns.2.x, 0, level.columns.2.z)
        let toward = simd_length(back) > 1e-4 ? simd_normalize(back) : SIMD3(0, 0, 1)
        let eyes = SIMD3(head.columns.3.x, head.columns.3.y, head.columns.3.z)
        return RoomPlacement(
            position: eyes - toward * distance - SIMD3(0, below, 0), yaw: atan2(toward.x, toward.z)
        )
    }

    mutating func move(_ direction: Direction, distance: Float, from head: simd_float4x4) {
        let front = Self.inFront(of: head, distance: distance)
        let left = SIMD3(-cos(front.yaw), 0, sin(front.yaw))
        position = direction == .front ? front.position : Self.inFront(of: head, distance: 0).position + left * distance
    }

    var transform: Transform {
        Transform(rotation: simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)), translation: position)
    }
}
