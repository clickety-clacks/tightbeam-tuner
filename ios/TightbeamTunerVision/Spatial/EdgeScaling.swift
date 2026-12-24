import Foundation
import simd

/// The size response of one axis. Angles are degrees and the endpoint is stored in percent.
struct WindowScalingResponse: Equatable, Sendable {
    static let endpointDegrees: Float = 90

    var zoneDegrees: Float
    var rampDegrees: Float
    var endpointPercent: Float
    var shape: Float = 50

    func scale(atDegrees angle: Float) -> Float {
        let travel = max(min(abs(angle), Self.endpointDegrees) - zoneDegrees, 0)
        // Integrate a shrink rate that rises linearly through the ramp and is steady afterward.
        let eased = min(travel, rampDegrees)
        let distance = eased * eased / (2 * rampDegrees) + max(travel - rampDegrees, 0)
        let fullDistance = Self.endpointDegrees - zoneDegrees - rampDegrees / 2
        let progress = distance / fullDistance
        // Bend the existing eased progress. Its endpoints stay fixed and the derivative of
        // this map is nonnegative for every preference (0...100).
        let bend = (50 - shape) / 50
        let shaped = progress + bend * progress * (1 - progress)
        return 1 - (1 - endpointPercent / 100) * shaped
    }
}

enum WindowScalingAxis: String, CaseIterable, Identifiable, Sendable {
    case sideways, upDown

    var id: String { rawValue }
    var title: String { self == .sideways ? "Sideways" : "Up and down" }
    var zoneSetting: ImmersiveEdgeSetting { self == .sideways ? .sidewaysZone : .upDownZone }
    var rampSetting: ImmersiveEdgeSetting { self == .sideways ? .sidewaysRamp : .upDownRamp }
    var shapeSetting: ImmersiveEdgeSetting { self == .sideways ? .sidewaysShape : .upDownShape }
    var endpointSetting: ImmersiveEdgeSetting { self == .sideways ? .sidewaysEndpoint : .upDownEndpoint }

    var defaultResponse: WindowScalingResponse {
        WindowScalingResponse(zoneDegrees: zoneSetting.defaultValue, rampDegrees: rampSetting.defaultValue,
                              endpointPercent: endpointSetting.defaultValue, shape: shapeSetting.defaultValue)
    }

    func response(in defaults: UserDefaults = .standard) -> WindowScalingResponse {
        WindowScalingResponse(zoneDegrees: zoneSetting.value(in: defaults), rampDegrees: rampSetting.value(in: defaults),
                              endpointPercent: endpointSetting.value(in: defaults), shape: shapeSetting.value(in: defaults))
    }
}

/// The displayed size of a window as the head turns away from its real center.
struct EdgeScaling: Equatable, Sendable {
    /// The natural frequency, in radians per second, of the spring that follows the head.
    static let stiffness: Float = 6

    var sideways = WindowScalingAxis.sideways.defaultResponse
    var upDown = WindowScalingAxis.upDown.defaultResponse

    /// The size a window is drawn at, as a share of its real size, based on its real position.
    func scale(ofWindowAt middle: SIMD3<Float>, from eye: SIMD3<Float>, head: simd_float4x4) -> Float {
        guard let angles = Self.angles(ofWindowAt: middle, from: eye, head: head) else { return 1 }
        let degrees = angles * (180 / Float.pi)
        // Bearing is undefined at the poles. Retain the existing projection fade above 45°.
        let projection = min(max(cos(angles.y) / cos(.pi / 4), 0), 1)
        let horizontal = 1 - (1 - sideways.scale(atDegrees: degrees.x)) * projection
        return horizontal * upDown.scale(atDegrees: degrees.y)
    }

    /// A window's signed yaw and pitch in the leveled head frame, in radians.
    static func angles(ofWindowAt middle: SIMD3<Float>, from eye: SIMD3<Float>, head: simd_float4x4) -> SIMD2<Float>? {
        let offset = middle - eye
        guard simd_length_squared(offset) > 0 else { return nil }
        var turned = HeadSpace.leveled(head)
        turned.columns.3 = SIMD4(0, 0, 0, 1)
        let seen = turned.inverse * SIMD4(offset, 0)
        return HeadSpace.angles(of: SIMD3(seen.x, seen.y, seen.z))
    }

    /// The same for a head pointing in the given direction.
    func scale(ofWindowAt middle: SIMD3<Float>, from eye: SIMD3<Float>, facing direction: SIMD3<Float>) -> Float {
        let ahead = simd_normalize(direction)
        return scale(ofWindowAt: middle, from: eye, head: simd_float4x4(
            simd_quatf(angle: atan2(-ahead.x, -ahead.z), axis: SIMD3(0, 1, 0)) * simd_quatf(angle: asin(min(max(ahead.y, -1), 1)), axis: SIMD3(1, 0, 0))
        ))
    }

    static func current(in defaults: UserDefaults = .standard) -> EdgeScaling {
        EdgeScaling(sideways: WindowScalingAxis.sideways.response(in: defaults),
                    upDown: WindowScalingAxis.upDown.response(in: defaults))
    }
}

/// Scaling preferences, read live by Settings and the Immersive layout.
enum ImmersiveEdgeSetting: String, CaseIterable, Identifiable, Sendable {
    case sidewaysZone, sidewaysRamp, sidewaysShape, sidewaysEndpoint
    case upDownZone, upDownRamp, upDownShape, upDownEndpoint

    var id: String { rawValue }
    var defaultsKey: String { "immersiveEdgeScaling.\(rawValue)" }

    var title: String {
        switch self {
        case .sidewaysZone: "Sideways full-size zone"
        case .sidewaysRamp: "Sideways ease-in ramp"
        case .sidewaysShape: "Sideways shrink sooner or later"
        case .sidewaysEndpoint: "Sideways size at 90°"
        case .upDownZone: "Up and down full-size zone"
        case .upDownRamp: "Up and down ease-in ramp"
        case .upDownShape: "Up and down shrink sooner or later"
        case .upDownEndpoint: "Up and down size at 90°"
        }
    }

    var defaultValue: Float {
        switch self {
        case .sidewaysZone, .upDownZone: 10
        case .sidewaysRamp, .upDownRamp: 10
        case .sidewaysShape, .upDownShape: 50
        case .sidewaysEndpoint: 60
        case .upDownEndpoint: 75
        }
    }

    var range: ClosedRange<Float> {
        switch self {
        case .sidewaysZone, .upDownZone: 0...40
        case .sidewaysRamp, .upDownRamp: 1...30
        case .sidewaysShape, .upDownShape: 0...100
        case .sidewaysEndpoint, .upDownEndpoint: 20...100
        }
    }

    func value(in defaults: UserDefaults = .standard) -> Float {
        let value: Float
        if defaults.object(forKey: defaultsKey) != nil {
            value = Float(defaults.double(forKey: defaultsKey))
        } else {
            value = previousValue(in: defaults) ?? defaultValue
        }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    /// Until an axis is edited, inherit a saved value that has a direct interpretation.
    /// The former shape coefficients have no equivalent ramp width.
    private func previousValue(in defaults: UserDefaults) -> Float? {
        let key: String
        switch self {
        case .sidewaysZone, .upDownZone: key = "immersiveEdgeScaling.deadZone"
        case .sidewaysEndpoint: key = "immersiveEdgeScaling.sidewaysAmount"
        case .upDownEndpoint: key = "immersiveEdgeScaling.upDownAmount"
        case .sidewaysRamp, .upDownRamp, .sidewaysShape, .upDownShape: return nil
        }
        guard defaults.object(forKey: key) != nil else { return nil }
        let value = defaults.double(forKey: key)
        switch self {
        case .sidewaysEndpoint, .upDownEndpoint: return Float(100 * (1 - value))
        default: return Float(value)
        }
    }
}

/// Depth: the window on the head ray is drawn this far from the head, read live by Settings and
/// the Immersive layout. Whether it is on and how far are saved apart, so each is kept while the
/// other changes.
enum DepthSetting {
    static let enabledKey = "immersiveEdgeScaling.depthEnabled"
    /// Centimeters from the head.
    static let targetKey = "immersiveEdgeScaling.depthTarget"
    /// The earlier Depth: meters to bring the window nearer, by however far it was. No distance from
    /// the head matches that for every window, so it only says whether Depth was on.
    static let legacyRelativeKey = "immersiveEdgeScaling.depthDistance"

    static let targetRange: ClosedRange<Float> = 35...200
    static let defaultTarget: Float = 100

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: enabledKey) != nil { return defaults.bool(forKey: enabledKey) }
        return defaults.double(forKey: legacyRelativeKey) > 0
    }

    static func targetCentimeters(in defaults: UserDefaults = .standard) -> Float {
        guard defaults.object(forKey: targetKey) != nil else { return defaultTarget }
        return min(max(Float(defaults.double(forKey: targetKey)), targetRange.lowerBound), targetRange.upperBound)
    }
}
