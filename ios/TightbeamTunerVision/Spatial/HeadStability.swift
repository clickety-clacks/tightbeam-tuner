import Foundation
import simd

enum HeadStabilitySetting: String, CaseIterable, Identifiable {
    case deadZone, smoothRamp

    var id: String { rawValue }
    var defaultsKey: String { "immersiveHeadStability.\(rawValue)" }
    var title: String { self == .deadZone ? "Head stability dead zone" : "Head stability smooth ramp" }
    var defaultValue: Double { self == .deadZone ? 0 : 4 }
    var range: ClosedRange<Double> { self == .deadZone ? 0...8 : 0...12 }

    func degrees(in defaults: UserDefaults = .standard) -> Double {
        guard defaults.object(forKey: defaultsKey) != nil else { return defaultValue }
        let value = defaults.double(forKey: defaultsKey)
        return value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : defaultValue
    }
}

/// Filters only the direction of Immersive effects. The tracked eye always supplies the origin.
struct HeadStability {
    private static let turnRate: Float = 24
    private static let settledAngle: Float = 1e-4

    private var rest: SIMD3<Float>?
    private var rotation: simd_float4x4?
    private var gain: Float = 0
    private var needsNewRest = false

    /// Nil is the exact raw-tracking path. Carry the current eye position even when direction holds.
    func transform(from raw: simd_float4x4) -> simd_float4x4? {
        guard var rotation else { return nil }
        rotation.columns.3 = raw.columns.3
        return rotation
    }

    mutating func step(
        raw: simd_float4x4, isTracked: Bool, deadZone: Float, ramp: Float, deltaTime: Float
    ) {
        guard deadZone > 0 else {
            self = HeadStability()
            return
        }
        guard isTracked else {
            needsNewRest = true
            return
        }
        let ahead = Self.forward(raw)
        guard let rest, let rotation, !needsNewRest else {
            settle(at: ahead, raw: raw)
            return
        }
        let departure = Self.angle(from: rest, to: ahead) - deadZone
        guard departure > 0 || gain > 0 else { return }
        guard ramp > 0 else {
            settle(at: ahead, raw: raw)
            return
        }

        let progress = min(max(departure / ramp, 0), 1)
        // Retain the response reached during this turn so it can finish without a standing offset.
        gain = max(gain, progress * progress * (3 - 2 * progress))
        let previous = Self.forward(rotation)
        let remaining = Self.angle(from: previous, to: ahead)
        if remaining < Self.settledAngle {
            settle(at: ahead, raw: raw)
            return
        }
        // Integrate the rising response over this frame. A fixed target compounds the same
        // way across frame splits, even when the initial angular gain is small.
        let growth = expm1(Self.turnRate * deltaTime)
        let denominator = 1 + gain * growth
        let fraction = gain * growth / denominator
        gain = gain * (1 + growth) / denominator
        let turn = simd_slerp(simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)),
                             simd_quatf(from: previous, to: ahead), fraction)
        self.rotation = HeadSpace.leveled(simd_float4x4(turn) * rotation)
    }

    private mutating func settle(at direction: SIMD3<Float>, raw: simd_float4x4) {
        rest = direction
        rotation = HeadSpace.leveled(raw)
        gain = 0
        needsNewRest = false
    }

    private static func forward(_ transform: simd_float4x4) -> SIMD3<Float> {
        let column = -transform.columns.2
        return simd_normalize(SIMD3(column.x, column.y, column.z))
    }

    private static func angle(from first: SIMD3<Float>, to second: SIMD3<Float>) -> Float {
        atan2(simd_length(simd_cross(first, second)), simd_dot(first, second))
    }
}
