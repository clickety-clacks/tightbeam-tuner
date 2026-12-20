import Foundation
import simd

/// How much smaller windows are drawn the further they are from the way the head points: one falloff
/// sideways and one up and down, multiplied together. It is only how a window is drawn: its real size
/// stays as it is. It goes by the window's own place, and peeking, spreading, Tile Row and the room made
/// for a new window go by the size it gives, so nothing they do changes it.
struct EdgeScaling: Equatable, Sendable {
    /// How far off the head's direction, either way, a window is still full size, in radians: about
    /// half the width of a chat at its usual distance, so reading one does not change it.
    static let fullSizeAngle: Float = 10 * .pi / 180
    /// The natural frequency, in radians per second, of the spring each window's scale follows the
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
            let out = (abs(angle) - EdgeScaling.fullSizeAngle) / (edge - EdgeScaling.fullSizeAngle)
            return 1 - amount * pow(min(max(out, 0), 1), pow(4, curve))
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

    /// Size and distance factors for a window, both evaluated at its own place.
    func effects(ofWindowAt middle: SIMD3<Float>, from eye: SIMD3<Float>, head: simd_float4x4) -> SIMD2<Float> {
        let offset = middle - eye
        var turned = HeadSpace.leveled(head)
        turned.columns.3 = SIMD4(0, 0, 0, 1)
        let seen = turned.inverse * SIMD4(offset, 0)
        let angles = HeadSpace.angles(of: SIMD3(seen.x, seen.y, seen.z))
        // Bearing is undefined at the vertical poles. Outside the vertical falloff, blend
        // sideways shrinkage with the length of the horizontal projection.
        let projection = min(max(cos(angles.y) / cos(upDown.edge), 0), 1)
        let horizontal = 1 - (1 - sideways.scale(at: angles.x)) * projection
        let scale = horizontal * upDown.scale(at: angles.y)

        let length = simd_length(offset)
        guard depth != 0, length > 0 else { return SIMD2(scale, 1) }
        // Keep a steady distance while reading. The effect crosses neutral at 90 degrees,
        // and grows in the periphery, including behind and above the user.
        let cosine = min((-seen.z / length) / cos(Self.fullSizeAngle), 1)
        let nearest = min(1, SpatialTurntableController.headClearance / length)
        return SIMD2(scale, max(1 - depth * cosine, nearest))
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
        return scaling
    }
}

/// How windows shrink away from the head's direction. Set in Settings, remembered, and read every
/// frame, so a change applies at once.
enum ImmersiveEdgeSetting: String, CaseIterable, Identifiable, Sendable {
    case sidewaysAmount, sidewaysCurve, upDownAmount, upDownCurve, depth

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sidewaysAmount: "Sideways amount"
        case .sidewaysCurve: "Sideways curve"
        case .upDownAmount: "Up and down amount"
        case .upDownCurve: "Up and down curve"
        case .depth: "Depth"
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
        case .sidewaysCurve, .upDownCurve: 0.5
        }
    }

    /// At the most a window is a fifth of its size at the far edge, which can still be seen and taken.
    var range: ClosedRange<Float> {
        if self == .depth { return 0...0.25 }
        return isAmount ? 0...0.8 : 0...1
    }

    func value(in defaults: UserDefaults = .standard) -> Float {
        guard defaults.object(forKey: defaultsKey) != nil else { return defaultValue }
        return Float(defaults.double(forKey: defaultsKey))
    }
}
