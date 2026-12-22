import Foundation
import simd

/// A pose that follows another on a damped spring. What rides on it stays with its target, but
/// quick movements of the target do not make it wiggle: it swings after the target and settles,
/// with a slight natural overshoot.
struct SpringPoseFollower: Sendable {
    /// How much the spring is damped. Under 1, so it settles with a slight overshoot (about 5%).
    static let dampingRatio: Float = 0.7
    /// Longest step the spring integrates at once, so it stays stable at any frame rate.
    private static let maxSubstep: Float = 1.0 / 240.0

    /// The spring's natural frequency in radians per second: higher is tighter.
    var stiffness: Float

    private var position: SIMD3<Float>?
    private var velocity: SIMD3<Float> = .zero
    private var rotation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    private var angularVelocity: SIMD3<Float> = .zero

    init(stiffness: Float) {
        self.stiffness = stiffness
    }

    /// The following pose, or nil before it has a target.
    var transform: simd_float4x4? {
        guard let position else { return nil }
        var matrix = simd_float4x4(rotation)
        matrix.columns.3 = SIMD4(position, 1)
        return matrix
    }

    /// Springs toward `target` for a frame `deltaTime` seconds long. The first target is taken as
    /// it is, so the follow starts where the target already is.
    @discardableResult
    mutating func step(toward target: simd_float4x4, deltaTime: Float) -> simd_float4x4 {
        let targetPosition = SIMD3(target.columns.3.x, target.columns.3.y, target.columns.3.z)
        let targetRotation = Self.rotation(of: target)
        guard var position else {
            snap(to: target)
            return transform ?? target
        }

        let omega = max(stiffness, 0)
        let damping = 2 * Self.dampingRatio * omega
        var remaining = max(deltaTime, 0)
        while remaining > 0 {
            let dt = min(remaining, Self.maxSubstep)
            remaining -= dt

            velocity += (omega * omega * (targetPosition - position) - damping * velocity) * dt
            position += velocity * dt

            var error = targetRotation * rotation.inverse
            if error.real < 0 { error = simd_quatf(vector: -error.vector) }
            let angle = error.angle
            let errorVector = angle > 1e-6 ? simd_normalize(error.axis) * angle : SIMD3<Float>.zero
            angularVelocity += (omega * omega * errorVector - damping * angularVelocity) * dt
            let turn = simd_length(angularVelocity) * dt
            if turn > 1e-9 {
                rotation = (simd_quatf(angle: turn, axis: simd_normalize(angularVelocity)) * rotation).normalized
            }
        }
        self.position = position
        return transform ?? target
    }

    /// Jumps to `target` at rest.
    mutating func snap(to target: simd_float4x4) {
        position = SIMD3(target.columns.3.x, target.columns.3.y, target.columns.3.z)
        rotation = Self.rotation(of: target)
        velocity = .zero
        angularVelocity = .zero
    }

    mutating func reset() {
        position = nil
        velocity = .zero
        angularVelocity = .zero
    }

    private static func rotation(of matrix: simd_float4x4) -> simd_quatf {
        simd_quatf(simd_float3x3(
            SIMD3(matrix.columns.0.x, matrix.columns.0.y, matrix.columns.0.z),
            SIMD3(matrix.columns.1.x, matrix.columns.1.y, matrix.columns.1.z),
            SIMD3(matrix.columns.2.x, matrix.columns.2.y, matrix.columns.2.z)
        )).normalized
    }
}

/// How tightly each element of the Immersive Space follows on its spring. Set in Settings,
/// remembered, and read every frame, so a change applies at once.
enum ImmersiveFollowSpring: String, CaseIterable, Identifiable, Sendable {
    case hud
    case indicators
    case palmPanel
    case turntable

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hud: "Search field"
        case .indicators: "Off-screen window indicators"
        case .palmPanel: "Arm list"
        case .turntable: "Turntable, following the fists"
        }
    }

    var defaultsKey: String { "immersiveSpring.\(rawValue)" }

    /// Natural frequency in radians per second. The search field is loosest; the arm list is a
    /// little tighter, so it stays with the hand; the turntable is tighter still, so the windows
    /// stay with the fists, about a tenth of a second behind a steady turn.
    var defaultStiffness: Float {
        switch self {
        case .hud: 6
        case .indicators: 6
        case .palmPanel: 10
        case .turntable: 14
        }
    }

    /// From a slow drift that takes a few seconds to settle, to so tight it is nearly rigid at the
    /// headset's frame rate.
    static let stiffnessRange: ClosedRange<Float> = 2...30

    /// The springs set in Settings → Following. The Agent Bar sits on General Forward instead, and
    /// `hud` remains only as the fixed spring its field comes down on while its matches need room.
    static let followingSettings: [ImmersiveFollowSpring] = [.indicators, .palmPanel]

    func stiffness(in defaults: UserDefaults = .standard) -> Float {
        guard defaults.object(forKey: defaultsKey) != nil else { return defaultStiffness }
        return Float(defaults.double(forKey: defaultsKey))
    }
}
