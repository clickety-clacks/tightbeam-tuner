import Foundation
import simd

/// The displayed size and depth of a window as the head turns away from its real center.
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

        func scale(at outwardAngle: Float, deadZone: Float) -> Float {
            let out = outwardAngle / (edge - deadZone)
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

    var depth = ImmersiveEdgeSetting.depth.defaultValue
    var depthCurve = ImmersiveEdgeSetting.depthCurve.defaultValue
    /// Degrees from the head's forward direction, shared by both effects.
    var deadZone = ImmersiveEdgeSetting.deadZone.defaultValue

    /// Size and distance factors for a window, both evaluated at its own place.
    func effects(ofWindowAt middle: SIMD3<Float>, from eye: SIMD3<Float>, head: simd_float4x4) -> SIMD2<Float> {
        let offset = middle - eye, length = simd_length(offset)
        guard length > 0 else { return .one }
        var turned = HeadSpace.leveled(head)
        turned.columns.3 = SIMD4(0, 0, 0, 1)
        let seen = turned.inverse * SIMD4(offset, 0)
        let ray = SIMD3(seen.x, seen.y, seen.z)
        let angle = atan2(hypot(ray.x, ray.y), -ray.z)
        let deadAngle = deadZone * .pi / 180
        let beyond = max(angle - deadAngle, 0)
        // Leave the cone together. Far along one axis, recover the other axis's own falloff
        // for small offsets, tapering the correction as that offset grows beyond the dead angle.
        let fraction = angle > 0 ? beyond / angle : 0
        let angles = HeadSpace.angles(of: ray)
        let azimuth = abs(angles.x), elevation = abs(angles.y)
        func outward(_ axis: Float, across crossFraction: Float) -> Float {
            let radial = axis * fraction
            let axial = max(axis - deadAngle, 0)
            let minor = axis > deadAngle ? deadAngle / axis : 1
            return radial + (axial - radial) * min(crossFraction, 1) * minor * minor
        }
        // Bearing is undefined at the poles. Fade sideways shrinkage out as the projection vanishes.
        let projection = min(max(cos(elevation) / cos(upDown.edge), 0), 1)
        let horizontal = 1 - (1 - sideways.scale(at: outward(azimuth, across: elevation / upDown.edge), deadZone: deadAngle)) * projection
        let scale = horizontal * upDown.scale(at: outward(elevation, across: azimuth / sideways.edge), deadZone: deadAngle)

        guard depth != 0 else { return SIMD2(scale, 1) }
        // Ease from the cone to neutral at 90 degrees. Past that, the amount of push
        // depends on Depth alone, so widening the cone keeps the two endpoints the same.
        let sidewaysAngle = Float.pi / 2
        guard angle != sidewaysAngle else { return SIMD2(scale, 1) }
        let cosine = angle < sidewaysAngle
            ? cos(beyond * sidewaysAngle / (sidewaysAngle - deadAngle))
            : cos(angle)
        let nearest = min(1, SpatialTurntableController.headClearance / length)
        // The neutral point and both endpoints stay put as the response is reshaped.
        let response = WindowDepthResponse.apply(to: cosine, curve: depthCurve)
        return SIMD2(scale, max(1 - depth * response, nearest))
    }

    /// The size a window is drawn at, as a share of its real size, with its middle at `middle` as seen
    /// from `eye` by a head turned as `head` is. A head leaning to one side changes nothing.
    func scale(ofWindowAt middle: SIMD3<Float>, from eye: SIMD3<Float>, head: simd_float4x4) -> Float {
        effects(ofWindowAt: middle, from: eye, head: head).x
    }

    /// The same for a head pointing in `direction`.
    func effects(ofWindowAt middle: SIMD3<Float>, from eye: SIMD3<Float>, facing direction: SIMD3<Float>) -> SIMD2<Float> {
        let ahead = simd_normalize(direction)
        return effects(ofWindowAt: middle, from: eye, head: simd_float4x4(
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
        scaling.depth = ImmersiveEdgeSetting.depth.value(in: defaults)
        scaling.depthCurve = ImmersiveEdgeSetting.depthCurve.value(in: defaults)
        scaling.deadZone = ImmersiveEdgeSetting.deadZone.value(in: defaults)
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

/// Bends the signed cosine smoothly without amplifying rounding error near neutral.
enum WindowDepthResponse {
    static func apply(to cosine: Float, curve: Float) -> Float {
        let bend = 2 * curve - 1
        return cosine * (1 + bend * (1 - abs(cosine)))
    }

    static func halfEffectInput(curve: Float) -> Float {
        let bend = 2 * curve - 1
        // Solve input * (1 + bend * (1 - input)) == 0.5 for the positive input.
        return 1 / (1 + bend + hypot(1, bend))
    }

    static func curve(halfEffectInput input: Float) -> Float {
        let bend = (0.5 - input) / (input * (1 - input))
        return (bend + 1) / 2
    }
}

/// How window size and distance respond to the head direction. Set in Settings and read every
/// frame, so a change applies at once.
enum ImmersiveEdgeSetting: String, CaseIterable, Identifiable, Sendable {
    case sidewaysAmount, sidewaysCurve, upDownAmount, upDownCurve, depth, depthCurve, deadZone

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sidewaysAmount: "Sideways amount"
        case .sidewaysCurve: "Sideways curve"
        case .upDownAmount: "Up and down amount"
        case .upDownCurve: "Up and down curve"
        case .depth: "Depth"
        case .depthCurve: "Depth curve"
        case .deadZone: "Dead Zone"
        }
    }

    var isAmount: Bool { self == .sidewaysAmount || self == .upDownAmount }

    var defaultsKey: String { "immersiveEdgeScaling.\(rawValue)" }

    /// 60% of its size at the far edge sideways, and 75% up or down.
    var defaultValue: Float {
        switch self {
        case .sidewaysAmount: 0.4
        case .upDownAmount: 0.25
        case .depth: 0
        case .deadZone: 10
        case .sidewaysCurve, .upDownCurve, .depthCurve: 0.5
        }
    }

    /// At the most a window is a fifth of its size at the far edge, which can still be seen and taken.
    var range: ClosedRange<Float> {
        if self == .depth { return 0...0.25 }
        if self == .deadZone { return 0...30 }
        return isAmount ? 0...0.8 : 0...1
    }

    func value(in defaults: UserDefaults = .standard) -> Float {
        guard defaults.object(forKey: defaultsKey) != nil else { return defaultValue }
        return Float(defaults.double(forKey: defaultsKey))
    }
}

// Disposable edge PR check probe; no behavior change.
