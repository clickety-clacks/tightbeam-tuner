import Foundation
import simd

struct WindowScalingSample: Equatable {
    let angles: SIMD2<Float>
    let drawnScale: Float
}

/// The displayed size of a window as the head turns away from its real center.
struct EdgeScaling: Equatable, Sendable {
    /// The natural frequency, in radians per second, of the spring each window's size and depth follow the
    /// head on: as loose as the search field, so a small movement of the head hardly shows.
    static let stiffness: Float = 6

    /// How the scale falls off one way round.
    struct Falloff: Equatable, Sendable {
        /// How much smaller a window is at the far edge, as a share of its size: zero for none.
        var amount: Float
        /// From `0`, shrinking steadily from the center, to `1`, staying near full size and dropping
        /// off toward the edge.
        var curve: Float
        /// The far edge, in radians from the head's direction. No smaller beyond it.
        let edge: Float

        func scale(at angle: Float) -> Float {
            let out = abs(angle) / edge
            return 1 - amount * WindowResponsePower.apply(to: min(max(out, 0), 1), curve: curve)
        }
    }

    var sideways = Falloff(
        amount: ImmersiveEdgeSetting.sidewaysAmount.defaultValue, curve: ImmersiveEdgeSetting.sidewaysCurve.defaultValue,
        edge: .pi / 2
    )
    var upDown = Falloff(
        amount: ImmersiveEdgeSetting.upDownAmount.defaultValue, curve: ImmersiveEdgeSetting.upDownCurve.defaultValue,
        edge: .pi / 4
    )

    static func angles(ofWindowAt middle: SIMD3<Float>, from eye: SIMD3<Float>, head: simd_float4x4) -> SIMD2<Float> {
        var rotation = HeadSpace.leveled(head)
        rotation.columns.3 = SIMD4(0, 0, 0, 1)
        let ray = rotation.inverse * SIMD4(middle - eye, 0)
        return HeadSpace.angles(of: SIMD3(ray.x, ray.y, ray.z))
    }

    func scale(at angles: SIMD2<Float>) -> Float {
        // Bearing is undefined at the poles. Fade sideways shrinkage out as the projection vanishes.
        let projection = min(max(cos(angles.y) / cos(upDown.edge), 0), 1)
        let horizontal = 1 - (1 - sideways.scale(at: angles.x)) * projection
        return horizontal * upDown.scale(at: angles.y)
    }

    /// Sample the size at the saved center, in the head's direction without its roll.
    func scale(ofWindowAt middle: SIMD3<Float>, from eye: SIMD3<Float>, head: simd_float4x4) -> Float {
        guard middle != eye else { return 1 }
        return scale(at: Self.angles(ofWindowAt: middle, from: eye, head: head))
    }

    /// The same for a head pointing in the given direction.
    func scale(ofWindowAt middle: SIMD3<Float>, from eye: SIMD3<Float>, facing direction: SIMD3<Float>) -> Float {
        let ahead = simd_normalize(direction)
        return scale(ofWindowAt: middle, from: eye, head: simd_float4x4(
            simd_quatf(angle: atan2(-ahead.x, -ahead.z), axis: SIMD3(0, 1, 0)) * simd_quatf(angle: asin(min(max(ahead.y, -1), 1)), axis: SIMD3(1, 0, 0))
        ))
    }

    /// As Settings has it.
    static func current(in defaults: UserDefaults = .standard) -> EdgeScaling {
        var scaling = EdgeScaling()
        scaling.sideways.amount = ImmersiveEdgeSetting.sidewaysAmount.value(in: defaults)
        scaling.sideways.curve = ImmersiveEdgeSetting.sidewaysCurve.value(in: defaults)
        scaling.upDown.amount = ImmersiveEdgeSetting.upDownAmount.value(in: defaults)
        scaling.upDown.curve = ImmersiveEdgeSetting.upDownCurve.value(in: defaults)
        return scaling
    }
}

/// Power shaping shared by the runtime falloffs and the editor's half-effect handle.
enum WindowResponsePower {
    static func apply(to input: Float, curve: Float) -> Float {
        curve == 0 ? input : pow(input, pow(4, curve))
    }

    static func halfEffectInput(curve: Float) -> Float {
        pow(0.5, 1 / pow(4, curve))
    }

    static func curve(halfEffectInput input: Float) -> Float {
        log(log(0.5) / log(input)) / log(4)
    }
}

/// How window size and distance respond to the head direction. Set in Settings and read every
/// frame, so a change applies at once.
enum ImmersiveEdgeSetting: String, CaseIterable, Identifiable, Sendable {
    case sidewaysAmount, sidewaysCurve, upDownAmount, upDownCurve, depthDistance

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sidewaysAmount: "Sideways amount"
        case .sidewaysCurve: "Sideways curve"
        case .upDownAmount: "Up and down amount"
        case .upDownCurve: "Up and down curve"
        case .depthDistance: "Depth"
        }
    }

    var isAmount: Bool { self == .sidewaysAmount || self == .upDownAmount }

    var defaultsKey: String { "immersiveEdgeScaling.\(rawValue)" }

    /// 60% of its size at the far edge sideways, and 75% up or down.
    var defaultValue: Float {
        switch self {
        case .sidewaysAmount: 0.4
        case .upDownAmount: 0.25
        case .depthDistance: 0
        case .sidewaysCurve, .upDownCurve: 0.5
        }
    }

    /// At the most a window is a fifth of its size at the far edge, which can still be seen and taken.
    var range: ClosedRange<Float> {
        // Depth is in meters, saved separately from the former relative strength.
        if self == .depthDistance { return 0...0.4 }
        return isAmount ? 0...0.8 : 0...1
    }

    func value(in defaults: UserDefaults = .standard) -> Float {
        guard defaults.object(forKey: defaultsKey) != nil else { return defaultValue }
        return Float(defaults.double(forKey: defaultsKey))
    }
}
