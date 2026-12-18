import simd

/// A head pose that eases after the real one. What rides on it stays pinned to the head, but quick
/// head movements do not make it wiggle: it glides to catch up with where the user is looking and
/// standing.
///
/// Two easing stages in a row make a critically damped follow: it starts moving gently, does not
/// overshoot, and quick back-and-forth head movements mostly cancel out before they reach it.
struct LazyHeadFollower: Sendable {
    /// How quickly each easing stage closes its gap, per second. Together the two stages catch up
    /// with about 96% of a head movement within one second.
    static let responseRate: Float = 5

    private var intermediate: Pose?
    private var current: Pose?

    /// The eased head pose, or nil before the first head pose arrives.
    var transform: simd_float4x4? { current?.matrix }

    /// Moves the eased pose toward `head` for a frame `deltaTime` seconds long. The first pose is
    /// taken as it is, so the follow starts where the user already is.
    @discardableResult
    mutating func step(toward head: simd_float4x4, deltaTime: Float) -> simd_float4x4 {
        let target = Pose(head)
        guard let intermediate, let current else {
            self.intermediate = target
            self.current = target
            return head
        }
        let blend = 1 - exp(-Self.responseRate * max(deltaTime, 0))
        let nextIntermediate = intermediate.blended(toward: target, by: blend)
        let next = current.blended(toward: nextIntermediate, by: blend)
        self.intermediate = nextIntermediate
        self.current = next
        return next.matrix
    }

    mutating func reset() {
        intermediate = nil
        current = nil
    }

    private struct Pose: Sendable {
        var position: SIMD3<Float>
        var rotation: simd_quatf

        init(_ matrix: simd_float4x4) {
            position = SIMD3(matrix.columns.3.x, matrix.columns.3.y, matrix.columns.3.z)
            rotation = simd_quatf(simd_float3x3(
                SIMD3(matrix.columns.0.x, matrix.columns.0.y, matrix.columns.0.z),
                SIMD3(matrix.columns.1.x, matrix.columns.1.y, matrix.columns.1.z),
                SIMD3(matrix.columns.2.x, matrix.columns.2.y, matrix.columns.2.z)
            )).normalized
        }

        init(position: SIMD3<Float>, rotation: simd_quatf) {
            self.position = position
            self.rotation = rotation
        }

        var matrix: simd_float4x4 {
            var matrix = simd_float4x4(rotation)
            matrix.columns.3 = SIMD4(position, 1)
            return matrix
        }

        func blended(toward target: Pose, by blend: Float) -> Pose {
            Pose(
                position: position + (target.position - position) * blend,
                rotation: simd_slerp(rotation, target.rotation, blend).normalized
            )
        }
    }
}
