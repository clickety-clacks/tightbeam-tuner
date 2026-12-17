import CoreGraphics
import Foundation
import Observation
import simd

/// Spatial placement state for one open agent chat window inside the turntable root entity.
struct SpatialChatWindow: Identifiable, Equatable, Sendable {
    var id: String { agentID }
    let agentID: String
    /// Position in `turntableRoot` local space (meters, Y-up, -Z forward).
    var localPosition: SIMD3<Float>
    /// Yaw angle in radians around +Y so the window's +Z face orients toward the user.
    var localYaw: Float
    /// Logical SwiftUI attachment size in points.
    var size: CGSize
    /// True once the user has manually dragged this window to a custom 3D position.
    var hasCustomPlacement: Bool

    init(
        agentID: String,
        localPosition: SIMD3<Float>,
        localYaw: Float,
        size: CGSize = SpatialTurntableController.defaultWindowSize,
        hasCustomPlacement: Bool = false
    ) {
        self.agentID = agentID
        self.localPosition = localPosition
        self.localYaw = localYaw
        self.size = size
        self.hasCustomPlacement = hasCustomPlacement
    }
}

/// Deterministic state and 3D math controller for the immersive turntable, individual chat window
/// placement, focus-rotation animation, and head-anchored Spotlight HUD offset.
@MainActor
@Observable
final class SpatialTurntableController {
    nonisolated static let defaultArcRadius: Float = 1.55
    nonisolated static let defaultEyeHeight: Float = 1.35
    nonisolated static let arcSpacingRadians: Float = 36.0 * .pi / 180.0
    nonisolated static let defaultWindowSize = CGSize(width: 680, height: 760)

    /// Default lower-left / front-left head-space offset (~1.17m away) keeping central gaze clear.
    nonisolated static let defaultSpotlightHUDOffset = SIMD3<Float>(-0.38, -0.14, -1.10)

    /// Nearest a panel's center may come to the user's head.
    nonisolated static let headClearance: Float = 0.35

    /// Current rendered rotation of `turntableRoot` around the vertical +Y axis (radians).
    var turntableYaw: Float = 0
    /// Target rotation for smooth damped focus transitions (radians).
    var targetYaw: Float = 0
    /// World-space horizontal center of `turntableRoot` (Y stays at 0; windows carry eye height).
    var turntableOrigin: SIMD3<Float> = .zero
    /// Open spatial chat windows owned by `turntableRoot`.
    var windows: [SpatialChatWindow] = []
    /// Head-local position of the draggable Spotlight HUD (does not rotate with the turntable).
    var spotlightHUDOffset: SIMD3<Float> = SpatialTurntableController.defaultSpotlightHUDOffset
    /// Agent ID currently being individually dragged, used to inhibit two-hand turntable grabs.
    var draggingWindowAgentID: String?
    /// Whether the two-hand fist turntable grab is currently engaged.
    var isTurntableGrabbed: Bool = false
    /// True while smoothly rotating `turntableYaw` toward `targetYaw`.
    var isAnimatingFocus: Bool = false

    /// Remembers custom dragged placements across transient close/reopen within a session.
    private var savedCustomPlacements: [String: (position: SIMD3<Float>, yaw: Float)] = [:]

    /// Exponential damping rate (1/seconds) for smooth focus swing animations.
    private let focusResponseRate: Float = 9.5
    private let focusSnapEpsilon: Float = 0.0008

    init() {}

    // MARK: - Window Lifecycle & Arc Placement

    /// Synchronizes `windows` with the currently open agent IDs.
    /// Existing windows keep their exact local coordinates and custom placement; newly opened
    /// windows restore any saved custom placement or claim the next open curved-arc slot.
    func syncOpenWindows(
        agentIDs: [String],
        headTransform: simd_float4x4 = matrix_identity_float4x4,
        eyeHeight: Float? = nil
    ) {
        let openSet = Set(agentIDs)
        var existingByID: [String: SpatialChatWindow] = [:]
        for window in windows where openSet.contains(window.agentID) {
            existingByID[window.agentID] = window
        }

        var nextWindows: [SpatialChatWindow] = []
        nextWindows.reserveCapacity(agentIDs.count)

        let resolvedEyeHeight = eyeHeight ?? Self.resolvedEyeHeight(from: headTransform)

        // First preserve all already-open windows so newly added windows avoid their occupied slots.
        for agentID in agentIDs {
            if let existing = existingByID[agentID] {
                nextWindows.append(existing)
            }
        }

        // Now insert newly opened windows in their requested order.
        var orderedWindows: [SpatialChatWindow] = []
        orderedWindows.reserveCapacity(agentIDs.count)

        for agentID in agentIDs {
            if let existing = existingByID[agentID] {
                orderedWindows.append(existing)
                continue
            }

            if let saved = savedCustomPlacements[agentID] {
                let restored = SpatialChatWindow(
                    agentID: agentID,
                    localPosition: saved.position,
                    localYaw: saved.yaw,
                    hasCustomPlacement: true
                )
                orderedWindows.append(restored)
                nextWindows.append(restored)
                continue
            }

            let slotAngle = nextAvailableArcAngle(
                existingWindows: nextWindows,
                headTransform: headTransform
            )
            let localPos = Self.arcPosition(
                azimuth: slotAngle,
                radius: Self.defaultArcRadius,
                height: resolvedEyeHeight
            )
            let localYaw = Self.facingCenterYaw(for: localPos)
            let placed = SpatialChatWindow(
                agentID: agentID,
                localPosition: localPos,
                localYaw: localYaw,
                hasCustomPlacement: false
            )
            orderedWindows.append(placed)
            nextWindows.append(placed)
        }

        windows = orderedWindows
    }

    /// Lays out the windows around the user's head for a new visit to the Immersive Space: the
    /// first agent straight ahead, the rest fanned to either side in order.
    func arrangeAroundHead(agentIDs: [String], headTransform: simd_float4x4) {
        recenterOrigin(toHeadTransform: headTransform)
        windows = []
        syncOpenWindows(agentIDs: agentIDs, headTransform: headTransform)
    }

    /// Returns the window state for an agent ID if currently open.
    func window(for agentID: String) -> SpatialChatWindow? {
        windows.first { $0.agentID == agentID }
    }

    // MARK: - Individual 3D Window Placement

    /// Moves a single chat window freely in `turntableRoot` local space (X/Y/Z), reorienting it
    /// toward the center without disturbing any other window.
    func moveWindow(
        agentID: String,
        toLocalPosition position: SIMD3<Float>,
        headTransform: simd_float4x4? = nil
    ) {
        guard let index = windows.firstIndex(where: { $0.agentID == agentID }) else { return }
        guard position.x.isFinite, position.y.isFinite, position.z.isFinite else { return }
        var placed = position
        if let headTransform {
            let head = turntableWorldTransform.inverse * headTransform.columns.3
            placed = Self.clearOfHead(position, head: SIMD3(head.x, head.y, head.z))
        }
        // Directly above or below the center there is no direction to face: keep the last one.
        let yaw = hypot(placed.x, placed.z) < 1e-3
            ? windows[index].localYaw
            : Self.facingCenterYaw(for: placed)
        windows[index].localPosition = placed
        windows[index].localYaw = yaw
        windows[index].hasCustomPlacement = true
        savedCustomPlacements[agentID] = (placed, yaw)
    }

    // MARK: - Turntable Rotation & Shortest-Path Focus

    /// Computes the exact shortest-path yaw delta in `[-pi, pi]` that swings `agentID`'s current
    /// turntable-local position directly in front of the user's forward gaze and starts smooth
    /// damped rotation toward `targetYaw`.
    @discardableResult
    func focusWindow(
        agentID: String,
        headTransform: simd_float4x4 = matrix_identity_float4x4
    ) -> Float? {
        guard let target = window(for: agentID) else { return nil }

        // World azimuth of a local point after turntable rotation R_y(yaw) is (localAzimuth - yaw).
        let desiredYaw = Self.horizontalAzimuth(of: target.localPosition) - azimuthAheadOfHead(
            radius: hypot(target.localPosition.x, target.localPosition.z),
            headTransform: headTransform
        )
        let delta = Self.shortestAngleDelta(from: turntableYaw, to: desiredYaw)

        targetYaw = turntableYaw + delta
        isAnimatingFocus = abs(delta) > focusSnapEpsilon
        if !isAnimatingFocus {
            turntableYaw = targetYaw
        }
        return delta
    }

    /// Azimuth around the turntable's center at which a window `radius` away lies straight ahead of
    /// the user, who may have walked away from the center since the windows were placed.
    private func azimuthAheadOfHead(radius: Float, headTransform: simd_float4x4) -> Float {
        let gaze = Self.headForwardAzimuth(from: headTransform)
        let forward = SIMD2<Float>(sin(gaze), -cos(gaze))
        let head = SIMD2(headTransform.columns.3.x - turntableOrigin.x, headTransform.columns.3.z - turntableOrigin.z)
        let along = simd_dot(head, forward)
        let discriminant = along * along - simd_length_squared(head) + radius * radius
        let distance = -along + max(discriminant, 0).squareRoot()
        // From outside the circle of windows, the gaze can miss it altogether.
        guard discriminant >= 0, distance > 0 else { return gaze }
        let ahead = head + forward * distance
        return atan2(ahead.x, -ahead.y)
    }

    /// Applies an immediate manual rotation increment (from two-hand fist grab or simulator fallback).
    func applyManualTurntableDelta(_ deltaYaw: Float) {
        guard deltaYaw.isFinite, abs(deltaYaw) > 0 else { return }
        isAnimatingFocus = false
        turntableYaw += deltaYaw
        targetYaw = turntableYaw
    }

    /// Advances smooth damped turntable animation by `deltaTime` seconds.
    func step(deltaTime: Float) {
        guard isAnimatingFocus, !isTurntableGrabbed else { return }
        let clampedDt = min(max(deltaTime, 0), 0.1)
        guard clampedDt > 0 else { return }

        let remaining = targetYaw - turntableYaw
        if abs(remaining) <= focusSnapEpsilon {
            turntableYaw = targetYaw
            isAnimatingFocus = false
            return
        }

        let alpha = 1.0 - exp(-focusResponseRate * clampedDt)
        turntableYaw += remaining * alpha

        if abs(targetYaw - turntableYaw) <= focusSnapEpsilon {
            turntableYaw = targetYaw
            isAnimatingFocus = false
        }
    }

    // MARK: - Spotlight HUD Head-Space Offset

    /// Puts the head-anchored Spotlight HUD wherever the user drags it, short of their own head.
    func setSpotlightHUDOffset(_ offset: SIMD3<Float>) {
        guard offset.x.isFinite, offset.y.isFinite, offset.z.isFinite else { return }
        spotlightHUDOffset = Self.clearOfHead(offset, head: .zero)
    }

    // MARK: - World-Space Transforms

    /// The world-space 4x4 transform matrix of `turntableRoot`.
    var turntableWorldTransform: simd_float4x4 {
        let rotation = simd_float4x4(simd_quatf(angle: turntableYaw, axis: SIMD3<Float>(0, 1, 0)))
        var transform = rotation
        transform.columns.3 = SIMD4<Float>(turntableOrigin.x, turntableOrigin.y, turntableOrigin.z, 1.0)
        return transform
    }

    /// Computes a window's current world-space position (`turntableWorldTransform * localPosition`).
    func worldPosition(for window: SpatialChatWindow) -> SIMD3<Float> {
        let world4 = turntableWorldTransform * SIMD4<Float>(window.localPosition, 1.0)
        return SIMD3<Float>(world4.x, world4.y, world4.z)
    }

    /// Centers the turntable's horizontal XZ origin around the user's current head position.
    func recenterOrigin(toHeadTransform headTransform: simd_float4x4) {
        turntableOrigin = SIMD3<Float>(headTransform.columns.3.x, 0, headTransform.columns.3.z)
    }

    // MARK: - Deterministic Spatial Math Helpers

    /// Wraps an angle in radians into `[-pi, pi]`.
    nonisolated static func normalizeAngle(_ radians: Float) -> Float {
        var wrapped = radians.truncatingRemainder(dividingBy: 2.0 * .pi)
        if wrapped > .pi {
            wrapped -= 2.0 * .pi
        } else if wrapped < -.pi {
            wrapped += 2.0 * .pi
        }
        return wrapped
    }

    /// Exact shortest signed angular difference from `current` to `target` in `[-pi, pi]`.
    nonisolated static func shortestAngleDelta(from current: Float, to target: Float) -> Float {
        normalizeAngle(target - current)
    }

    /// Horizontal azimuth in radians where `0` is forward (`-Z`), `+pi/2` is right (`+X`),
    /// and `-pi/2` is left (`-X`).
    nonisolated static func horizontalAzimuth(of vector: SIMD3<Float>) -> Float {
        atan2(vector.x, -vector.z)
    }

    /// Extracts the user's horizontal gaze azimuth in world space from a head transform matrix.
    nonisolated static func headForwardAzimuth(from headTransform: simd_float4x4) -> Float {
        let forwardX = -headTransform.columns.2.x
        let forwardZ = -headTransform.columns.2.z
        if hypot(forwardX, forwardZ) < 1e-4 {
            return 0
        }
        return atan2(forwardX, -forwardZ)
    }

    /// Computes the local Y rotation so a +Z-facing panel at `localPosition` faces the origin.
    nonisolated static func facingCenterYaw(for localPosition: SIMD3<Float>) -> Float {
        if hypot(localPosition.x, localPosition.z) < 1e-4 {
            return 0
        }
        return atan2(-localPosition.x, -localPosition.z)
    }

    /// Position along a horizontal circle of radius `radius` at azimuth `azimuth` (0 = `-Z`).
    nonisolated static func arcPosition(azimuth: Float, radius: Float, height: Float) -> SIMD3<Float> {
        SIMD3<Float>(
            radius * sin(azimuth),
            height,
            -radius * cos(azimuth)
        )
    }

    /// Alternating slot index sequence: 0, +1, -1, +2, -2, +3, -3, ...
    nonisolated static func alternatingSlotOffset(for ordinal: Int) -> Int {
        guard ordinal > 0 else { return 0 }
        let step = (ordinal + 1) / 2
        return ordinal.isMultiple(of: 2) ? -step : step
    }

    /// Pushes a position that is on top of the user's head out to `headClearance` from it.
    nonisolated static func clearOfHead(_ position: SIMD3<Float>, head: SIMD3<Float>) -> SIMD3<Float> {
        let offset = position - head
        let distance = simd_length(offset)
        guard distance < headClearance else { return position }
        let direction = distance > 1e-4 ? offset / distance : SIMD3<Float>(0, 0, -1)
        return head + direction * headClearance
    }

    private static func resolvedEyeHeight(from headTransform: simd_float4x4) -> Float {
        let headY = headTransform.columns.3.y
        return headY > 0.4 ? headY : defaultEyeHeight
    }

    /// Selects the first unoccupied alternating arc slot relative to the user's current gaze
    /// expressed in `turntableRoot` local coordinates.
    private func nextAvailableArcAngle(
        existingWindows: [SpatialChatWindow],
        headTransform: simd_float4x4
    ) -> Float {
        let baseLocalAzimuth = Self.normalizeAngle(
            Self.headForwardAzimuth(from: headTransform) + turntableYaw
        )
        let occupiedAzimuths = existingWindows.map { Self.horizontalAzimuth(of: $0.localPosition) }
        let minSeparation = Self.arcSpacingRadians * 0.55

        for ordinal in 0..<20 {
            let slotIndex = Self.alternatingSlotOffset(for: ordinal)
            let candidate = Self.normalizeAngle(
                baseLocalAzimuth + Float(slotIndex) * Self.arcSpacingRadians
            )
            let overlaps = occupiedAzimuths.contains { occupied in
                abs(Self.shortestAngleDelta(from: occupied, to: candidate)) < minSeparation
            }
            if !overlaps {
                return candidate
            }
        }

        let fallbackSlot = Self.alternatingSlotOffset(for: existingWindows.count)
        return Self.normalizeAngle(
            baseLocalAzimuth + Float(fallbackSlot) * Self.arcSpacingRadians
        )
    }
}
