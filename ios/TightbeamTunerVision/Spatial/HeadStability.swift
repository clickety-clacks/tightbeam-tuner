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

/// Filters the viewpoint for app-driven window effects. Tracking keeps its own pose.
struct HeadStability {
    private static let turnRate: Float = 24
    private static let settledAngle: Float = 1e-3

    private var rest: simd_float4x4?
    private(set) var transform: simd_float4x4?
    private var gain: Float = 0
    private var needsNewRest = false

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
        guard let rest, let transform else {
            settle(at: raw)
            return
        }
        let departure = Self.separation(from: rest, to: raw, ahead: ahead) - deadZone
        let reseed = needsNewRest && departure > 0
        needsNewRest = false
        guard departure > 0 || gain > 0 else { return }
        guard ramp > 0, !reseed else {
            settle(at: raw)
            return
        }

        let progress = min(max(departure / ramp, 0), 1)
        // Retain the response reached during this turn so it can finish without a standing offset.
        gain = max(gain, progress * progress * (3 - 2 * progress))
        let previous = Self.forward(transform)
        let remaining = Self.separation(from: transform, to: raw, ahead: ahead)
        if remaining < Self.settledAngle {
            // Reseat on the current effect pose so ordinary sway can finish a turn
            // without an eye-position or direction jump.
            self.rest = transform
            gain = 0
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
        var moved = HeadSpace.leveled(simd_float4x4(turn) * transform)
        moved.columns.3 = transform.columns.3 + (raw.columns.3 - transform.columns.3) * fraction
        self.transform = moved
    }

    private mutating func settle(at raw: simd_float4x4) {
        let pose = HeadSpace.leveled(raw)
        rest = pose
        transform = pose
        gain = 0
        needsNewRest = false
    }

    private static func forward(_ transform: simd_float4x4) -> SIMD3<Float> {
        let column = -transform.columns.2
        return simd_normalize(SIMD3(column.x, column.y, column.z))
    }

    private static func separation(from pose: simd_float4x4, to raw: simd_float4x4, ahead: SIMD3<Float>) -> Float {
        let forward = Self.forward(pose)
        let turn = atan2(simd_length(simd_cross(forward, ahead)), simd_dot(forward, ahead))
        // Convert eye travel to its angular equivalent at the nearest allowed window distance.
        let shift = atan2(simd_distance(pose.columns.3, raw.columns.3), SpatialTurntableController.headClearance)
        return max(turn, shift)
    }
}
