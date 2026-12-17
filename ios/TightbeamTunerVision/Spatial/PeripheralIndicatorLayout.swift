import CoreGraphics
import Foundation
import simd

/// Input describing one open chat window to project into the head-anchored peripheral HUD.
struct PeripheralWindowInput: Equatable, Sendable {
    let agentID: String
    let displayName: String
    let worldPosition: SIMD3<Float>
    let flameState: ChatFlameState

    init(
        agentID: String,
        displayName: String,
        worldPosition: SIMD3<Float>,
        flameState: ChatFlameState = .none
    ) {
        self.agentID = agentID
        self.displayName = displayName
        self.worldPosition = worldPosition
        self.flameState = flameState
    }
}

/// Which edge of the peripheral HUD an off-screen indicator occupies.
enum PeripheralEdgeSide: String, Equatable, Hashable, Sendable {
    case left
    case right
    case top
    case bottom
}

/// Configuration for the smooth central-FOV fade ramp and periphery layout.
struct PeripheralIndicatorConfig: Equatable, Sendable {
    /// Angular distance from central gaze (degrees) inside which indicator opacity is strictly 0.
    let innerFadeDegrees: Float
    /// Angular distance from central gaze (degrees) at or beyond which indicator opacity is 1.
    let outerFadeDegrees: Float
    /// Resting normalized edge coordinate (`0.86` leaves comfortable padding inside the HUD frame).
    let edgeInsetNormalized: CGFloat
    /// Additional outward normalized offset applied when `slideProgress == 0` so bubbles glide in.
    let slideOutExtraNormalized: CGFloat
    /// Minimum normalized vertical spacing between stacked indicators on the same left/right edge.
    let minVerticalSpacingNormalized: CGFloat
    /// Minimum normalized horizontal spacing between stacked indicators on the same top/bottom edge.
    let minHorizontalSpacingNormalized: CGFloat

    init(
        innerFadeDegrees: Float = 26.0,
        outerFadeDegrees: Float = 38.0,
        edgeInsetNormalized: CGFloat = 0.86,
        slideOutExtraNormalized: CGFloat = 0.14,
        minVerticalSpacingNormalized: CGFloat = 0.22,
        minHorizontalSpacingNormalized: CGFloat = 0.36
    ) {
        self.innerFadeDegrees = innerFadeDegrees
        self.outerFadeDegrees = outerFadeDegrees
        self.edgeInsetNormalized = edgeInsetNormalized
        self.slideOutExtraNormalized = slideOutExtraNormalized
        self.minVerticalSpacingNormalized = minVerticalSpacingNormalized
        self.minHorizontalSpacingNormalized = minHorizontalSpacingNormalized
    }
}

/// Computed peripheral indicator placement and visual state for one off-screen chat window.
struct PeripheralIndicatorItem: Identifiable, Equatable, Sendable {
    var id: String { agentID }
    let agentID: String
    let displayName: String
    let flameState: ChatFlameState
    /// Horizontal angle in head space (`0` = ahead `-Z`, `+` = right, `-` = left, `±pi` = behind).
    let azimuth: Float
    /// Vertical elevation angle in head space (`+` = above eye line, `-` = below eye line).
    let elevation: Float
    /// Great-circle angular distance from the head's central `-Z` gaze axis (radians).
    let angularDistance: Float
    /// Smoothstep continuous visibility in `[0, 1]`.
    let opacity: Float
    /// Smoothstep continuous slide-in progress in `[0, 1]` matching `opacity`.
    let slideProgress: Float
    /// Normalized HUD coordinates in `[-1, 1] x [-1, 1]` (SwiftUI Y-down: `-1` top, `+1` bottom).
    var normalizedPosition: CGPoint
    /// 2D arrow rotation angle in SwiftUI screen coordinates (`0` = right, `pi` = left, `-pi/2` = up).
    let arrowAngleRadians: Double
    /// Which periphery edge hosts this indicator.
    let edgeSide: PeripheralEdgeSide
    /// True when the target window sits in the rear hemisphere (`local.z > 0`).
    let isBehindUser: Bool
}

/// Pure deterministic projection and layout engine for video-game-style peripheral off-screen
/// window indicators.
enum PeripheralIndicatorLayout {
    static let visibilityThreshold: Float = 0.001

    /// Smooth cubic Hermite ramp (`0` at/below `edge0`, `1` at/above `edge1`).
    static func smoothstep(edge0: Float, edge1: Float, value: Float) -> Float {
        guard edge1 > edge0 else {
            return value >= edge1 ? 1.0 : 0.0
        }
        let t = min(max((value - edge0) / (edge1 - edge0), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    /// Evaluates a single open chat window against the user's current head transform, even when it
    /// is inside the central FOV (`opacity == 0`), useful for inspection and deterministic testing.
    static func evaluate(
        window: PeripheralWindowInput,
        headTransform: simd_float4x4,
        config: PeripheralIndicatorConfig = PeripheralIndicatorConfig()
    ) -> PeripheralIndicatorItem {
        let local4 = headTransform.inverse * SIMD4<Float>(window.worldPosition, 1.0)
        let local = SIMD3<Float>(local4.x, local4.y, local4.z)

        let azimuth = atan2(local.x, -local.z)
        let horizontalDistance = hypot(local.x, -local.z)
        let elevation = atan2(local.y, horizontalDistance)

        let totalDistance = simd_length(local)
        let angularDistance: Float
        if totalDistance > 1e-5 {
            let forwardCosine = min(max(-local.z / totalDistance, -1.0), 1.0)
            angularDistance = acos(forwardCosine)
        } else {
            angularDistance = 0
        }

        let innerRad = config.innerFadeDegrees * .pi / 180.0
        let outerRad = config.outerFadeDegrees * .pi / 180.0
        let ramp = smoothstep(edge0: innerRad, edge1: outerRad, value: angularDistance)
        let isBehind = local.z > 0

        let edgeSide: PeripheralEdgeSide
        if isBehind || abs(azimuth) >= abs(elevation) {
            edgeSide = azimuth >= 0 ? .right : .left
        } else {
            edgeSide = elevation >= 0 ? .top : .bottom
        }

        let slideExtra = CGFloat(1.0 - ramp) * config.slideOutExtraNormalized
        let normalizedPosition: CGPoint
        let arrowAngleRadians: Double

        switch edgeSide {
        case .right:
            let x = config.edgeInsetNormalized + slideExtra
            let y = clampCGFloat(CGFloat(-elevation / (.pi / 3.0)), min: -0.74, max: 0.74)
            normalizedPosition = CGPoint(x: x, y: y)
            if isBehind {
                arrowAngleRadians = 0.0
            } else {
                // Point right with gentle tilt toward elevation.
                arrowAngleRadians = Double(clampFloat(-elevation * 0.45, min: -0.55, max: 0.55))
            }

        case .left:
            let x = -(config.edgeInsetNormalized + slideExtra)
            let y = clampCGFloat(CGFloat(-elevation / (.pi / 3.0)), min: -0.74, max: 0.74)
            normalizedPosition = CGPoint(x: x, y: y)
            if isBehind {
                arrowAngleRadians = .pi
            } else {
                arrowAngleRadians = .pi - Double(clampFloat(-elevation * 0.45, min: -0.55, max: 0.55))
            }

        case .top:
            let x = clampCGFloat(CGFloat(azimuth / (.pi / 3.0)), min: -0.72, max: 0.72)
            let y = -(config.edgeInsetNormalized + slideExtra)
            normalizedPosition = CGPoint(x: x, y: y)
            arrowAngleRadians = -.pi / 2.0 + Double(clampFloat(azimuth * 0.45, min: -0.55, max: 0.55))

        case .bottom:
            let x = clampCGFloat(CGFloat(azimuth / (.pi / 3.0)), min: -0.72, max: 0.72)
            let y = config.edgeInsetNormalized + slideExtra
            normalizedPosition = CGPoint(x: x, y: y)
            arrowAngleRadians = .pi / 2.0 - Double(clampFloat(azimuth * 0.45, min: -0.55, max: 0.55))
        }

        return PeripheralIndicatorItem(
            agentID: window.agentID,
            displayName: window.displayName,
            flameState: window.flameState,
            azimuth: azimuth,
            elevation: elevation,
            angularDistance: angularDistance,
            opacity: ramp,
            slideProgress: ramp,
            normalizedPosition: normalizedPosition,
            arrowAngleRadians: arrowAngleRadians,
            edgeSide: edgeSide,
            isBehindUser: isBehind
        )
    }

    /// Projects all open chat windows into head-local space, filters out windows safely inside the
    /// central FOV, and applies gentle edge overlap separation so stacked bubbles stay legible.
    static func layout(
        windows: [PeripheralWindowInput],
        headTransform: simd_float4x4,
        config: PeripheralIndicatorConfig = PeripheralIndicatorConfig()
    ) -> [PeripheralIndicatorItem] {
        var visible = windows
            .map { evaluate(window: $0, headTransform: headTransform, config: config) }
            .filter { $0.opacity > visibilityThreshold }

        separateVerticalEdge(
            items: &visible,
            side: .left,
            minSpacing: config.minVerticalSpacingNormalized
        )
        separateVerticalEdge(
            items: &visible,
            side: .right,
            minSpacing: config.minVerticalSpacingNormalized
        )
        separateHorizontalEdge(
            items: &visible,
            side: .top,
            minSpacing: config.minHorizontalSpacingNormalized
        )
        separateHorizontalEdge(
            items: &visible,
            side: .bottom,
            minSpacing: config.minHorizontalSpacingNormalized
        )

        return visible
    }

    /// Convenience helper combining `SpatialTurntableController` windows with live flame states.
    @MainActor
    static func layout(
        controller: SpatialTurntableController,
        headTransform: simd_float4x4,
        displayNameForAgent: (String) -> String,
        flameStateForAgent: (String) -> ChatFlameState,
        config: PeripheralIndicatorConfig = PeripheralIndicatorConfig()
    ) -> [PeripheralIndicatorItem] {
        let inputs = controller.windows.map { window in
            PeripheralWindowInput(
                agentID: window.agentID,
                displayName: displayNameForAgent(window.agentID),
                worldPosition: controller.worldPosition(for: window),
                flameState: flameStateForAgent(window.agentID)
            )
        }
        return layout(windows: inputs, headTransform: headTransform, config: config)
    }

    // MARK: - Overlap Separation

    private static func separateVerticalEdge(
        items: inout [PeripheralIndicatorItem],
        side: PeripheralEdgeSide,
        minSpacing: CGFloat
    ) {
        let indices = items.indices
            .filter { items[$0].edgeSide == side }
            .sorted { lhs, rhs in
                let ly = items[lhs].normalizedPosition.y
                let ry = items[rhs].normalizedPosition.y
                if abs(ly - ry) > 1e-4 {
                    return ly < ry
                }
                return items[lhs].agentID < items[rhs].agentID
            }

        guard indices.count > 1 else { return }

        var coords = indices.map { items[$0].normalizedPosition.y }
        relax1D(&coords, minSpacing: minSpacing, lowerBound: -0.82, upperBound: 0.82)

        for (offset, itemIndex) in indices.enumerated() {
            items[itemIndex].normalizedPosition.y = coords[offset]
        }
    }

    private static func separateHorizontalEdge(
        items: inout [PeripheralIndicatorItem],
        side: PeripheralEdgeSide,
        minSpacing: CGFloat
    ) {
        let indices = items.indices
            .filter { items[$0].edgeSide == side }
            .sorted { lhs, rhs in
                let lx = items[lhs].normalizedPosition.x
                let rx = items[rhs].normalizedPosition.x
                if abs(lx - rx) > 1e-4 {
                    return lx < rx
                }
                return items[lhs].agentID < items[rhs].agentID
            }

        guard indices.count > 1 else { return }

        var coords = indices.map { items[$0].normalizedPosition.x }
        relax1D(&coords, minSpacing: minSpacing, lowerBound: -0.80, upperBound: 0.80)

        for (offset, itemIndex) in indices.enumerated() {
            items[itemIndex].normalizedPosition.x = coords[offset]
        }
    }

    private static func relax1D(
        _ values: inout [CGFloat],
        minSpacing: CGFloat,
        lowerBound: CGFloat,
        upperBound: CGFloat
    ) {
        guard values.count > 1 else { return }
        let availableSpan = upperBound - lowerBound
        let effectiveSpacing = min(minSpacing, availableSpan / CGFloat(values.count - 1))

        for _ in 0..<8 {
            for i in 0..<(values.count - 1) {
                let gap = values[i + 1] - values[i]
                if gap < effectiveSpacing {
                    let push = (effectiveSpacing - gap) * 0.5
                    values[i] -= push
                    values[i + 1] += push
                }
            }
            // Clamp from top down, then bottom up to keep order and bounds intact.
            values[0] = max(lowerBound, min(upperBound, values[0]))
            for i in 1..<values.count {
                values[i] = max(values[i], values[i - 1] + effectiveSpacing)
            }
            values[values.count - 1] = min(upperBound, values[values.count - 1])
            for i in stride(from: values.count - 2, through: 0, by: -1) {
                values[i] = min(values[i], values[i + 1] - effectiveSpacing)
                values[i] = max(lowerBound, values[i])
            }
        }
    }

    private static func clampCGFloat(_ value: CGFloat, min low: CGFloat, max high: CGFloat) -> CGFloat {
        Swift.min(Swift.max(value, low), high)
    }

    private static func clampFloat(_ value: Float, min low: Float, max high: Float) -> Float {
        Swift.min(Swift.max(value, low), high)
    }
}
