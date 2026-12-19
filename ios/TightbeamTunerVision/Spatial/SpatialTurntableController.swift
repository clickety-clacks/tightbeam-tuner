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
    /// Yaw angle in radians around +Y so the window's +Z face orients toward the user's head.
    var localYaw: Float
    /// Tilt in radians about the window's own sideways axis, applied after `localYaw`: positive
    /// tips its front down, toward eyes below it.
    var localPitch: Float
    /// Logical SwiftUI attachment size in points.
    var size: CGSize
    /// True once the user has manually dragged this window to a custom 3D position.
    var hasCustomPlacement: Bool
    /// What decides where the window is this frame.
    var activity: SpatialWindowActivity = .resting

    var pose: SpatialWindowPose {
        get { SpatialWindowPose(localPosition: localPosition, localYaw: localYaw, localPitch: localPitch, hasCustomPlacement: hasCustomPlacement) }
        set {
            localPosition = newValue.localPosition
            localYaw = newValue.localYaw
            localPitch = newValue.localPitch
            hasCustomPlacement = newValue.hasCustomPlacement
        }
    }

    /// Where the window rests on the turntable: for a window being carried out of its indicator,
    /// where it was picked up from.
    var restingWindow: SpatialChatWindow {
        guard let carry = activity.carry else { return self }
        var window = self
        window.pose = carry.original
        return window
    }

    init(
        agentID: String,
        localPosition: SIMD3<Float>,
        localYaw: Float,
        localPitch: Float = 0,
        size: CGSize = SpatialTurntableController.defaultWindowSize,
        hasCustomPlacement: Bool = false
    ) {
        self.agentID = agentID
        self.localPosition = localPosition
        self.localYaw = localYaw
        self.localPitch = localPitch
        self.size = size
        self.hasCustomPlacement = hasCustomPlacement
    }
}

/// Brings the search field down on its spring while matches are listed above it, only as far as the
/// whole list needs to be seen. It may go lower as the list grows, but stays there while the list
/// shortens, so typing does not move the field, and goes back up once the list is gone. The place the
/// field was dragged to stays as it is.
struct SearchListDrop: Sendable {
    /// The highest in view a list may end, in radians above eye level: the top of the band the
    /// off-screen indicators stack in, 27° up. The very edge of the view, at about 30°, cuts it off.
    static let highestListElevation = PeripheralIndicatorLayout.stackReach + PeripheralIndicatorLayout.indicatorHalfAngles.y

    /// How far the matches reach above the field's center, in meters: `0` with none.
    var listReach: Float = 0 {
        didSet { longestReach = listReach == 0 ? 0 : max(longestReach, listReach) }
    }
    /// The furthest the matches have reached since they began to show or a hand moved the field.
    private var longestReach: Float = 0
    /// How far down the field is now, in radians at the head.
    private var angle: Float = 0
    /// The same spring the field follows the head on, moving `angle` along x.
    private var spring = SpringPoseFollower(stiffness: ImmersiveFollowSpring.hud.defaultStiffness)

    /// How far a hand must move, in meters, to take a lowered field to a place of its own.
    static let pickUpDistance: Float = 0.01

    init() { spring.snap(to: matrix_identity_float4x4) }

    /// How far down a field at `offset` from the head must come for its whole list to be seen.
    static func needed(at offset: SIMD3<Float>, listReach: Float) -> Float {
        guard listReach > 0 else { return 0 }
        // The field faces the head, so its list rises square to the line of sight.
        let list = atan(listReach / simd_length(offset))
        return max(HeadSpace.angles(of: offset).y + list - highestListElevation, 0)
    }

    mutating func step(from offset: SIMD3<Float>, stiffness: Float, deltaTime: Float) {
        var target = matrix_identity_float4x4
        target.columns.3.x = Self.needed(at: offset, listReach: longestReach)
        spring.stiffness = stiffness
        angle = spring.step(toward: target, deltaTime: deltaTime).columns.3.x
    }

    /// A hand holding the field has moved `distance` meters. True when it takes the field from where
    /// it is drawn: that is its place now, and nothing is left to ease. A pinch on a lowered field that
    /// does not really move leaves its place as it was.
    mutating func pickUp(handMoved distance: Float) -> Bool {
        let isLowered = abs(angle) > 0.001
        guard !isLowered || distance >= Self.pickUpDistance else { return false }
        angle = 0
        longestReach = listReach
        spring.snap(to: matrix_identity_float4x4)
        return true
    }

    /// Where a field dragged to `offset` is drawn: as far from the head, and as much lower in view.
    func place(_ offset: SIMD3<Float>) -> SIMD3<Float> {
        guard angle != 0 else { return offset }
        return HeadSpace.point(at: HeadSpace.angles(of: offset) - SIMD2(0, angle), distance: simd_length(offset))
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

    /// How far below eye level the search field HUD starts, straight ahead, until it is dragged.
    nonisolated static let defaultSpotlightHUDPitch: Float = 22 * .pi / 180
    /// How far from the head the search field HUD starts, until it is dragged.
    nonisolated static let defaultSpotlightHUDDistance: Float = 1.1
    /// Straight ahead of the head and low in view, 22° below eye level and 1.1 m away.
    nonisolated static let defaultSpotlightHUDOffset = SIMD3<Float>(
        0,
        -defaultSpotlightHUDDistance * sin(defaultSpotlightHUDPitch),
        -defaultSpotlightHUDDistance * cos(defaultSpotlightHUDPitch)
    )

    /// Nearest a panel's center may come to the user's head.
    nonisolated static let headClearance: Float = 0.35

    /// Current rendered rotation of `turntableRoot` around the vertical +Y axis (radians).
    var turntableYaw: Float = 0
    /// Target rotation for smooth damped focus transitions (radians).
    var targetYaw: Float = 0
    /// Where `turntableOrigin` is heading during a focus transition.
    private(set) var targetOrigin: SIMD3<Float> = .zero
    /// World-space horizontal center of `turntableRoot` (Y stays at 0; windows carry eye height).
    var turntableOrigin: SIMD3<Float> = .zero
    /// Open spatial chat windows owned by `turntableRoot`.
    var windows: [SpatialChatWindow] = []
    /// Head-local position of the draggable Spotlight HUD (does not rotate with the turntable).
    var spotlightHUDOffset: SIMD3<Float> = SpatialTurntableController.defaultSpotlightHUDOffset
    /// The window the user is moving by hand, if any: dragging, resizing or carrying it.
    var draggingWindowAgentID: String? {
        windows.first { $0.activity != .resting }?.agentID
    }
    /// Whether a window is held by its bar or a corner, which keeps the two-fist turntable from
    /// taking hold.
    var isHoldingWindowByHand: Bool {
        windows.contains { $0.activity.isHeldByHand }
    }
    /// The window coming out of its indicator, if any.
    var carriedWindow: SpatialChatWindow? {
        windows.first { $0.activity.carry != nil }
    }
    /// Whether the two-hand fist turntable grab is currently engaged.
    var isTurntableGrabbed: Bool = false
    /// True while smoothly rotating `turntableYaw` toward `targetYaw`.
    var isAnimatingFocus: Bool = false

    /// Remembers custom dragged placements across transient close/reopen within a session.
    var savedCustomPlacements: [String: SIMD3<Float>] = [:]

    // MARK: Layout Model State

    /// The head as the model last saw it.
    private(set) var latestHeadTransform = matrix_identity_float4x4
    /// Where each window is drawn, on its spring. Never saved: a window's real place is its
    /// `localPosition`, `localYaw` and `localPitch` (its home).
    var drawn: [String: DrawnWindow] = [:]
    /// Windows opened during this visit whose room has not been made yet.
    var newlyOpenedAgentIDs: Set<String> = []
    /// This frame's peek of each peeking window, drawn only (P3).
    var peeks: [String: WindowPeek] = [:]
    /// Where each window last peeked, kept until it is back home at rest (P11).
    var peekMemory: [String: WindowPeek] = [:]
    /// The scenes in which each window's place failed, while things are still about as they were.
    var peekScenes: [String: [PeekScene]] = [:]
    /// The resting windows in the order peeks are worked out, nearest the eye first.
    var peekOrder: [String] = []
    /// The eye point, in turntable space, that this frame's peeks go around.
    var peekEye = SIMD3<Float>(0, SpatialTurntableController.defaultEyeHeight, 0)
    /// True after the model itself moved homes (room for a new window), until the workspace
    /// saves the layout.
    var layoutChangedByModel = false
    /// Carries that have finished, until the workspace hears of them.
    private var carryOutcomes: [SpatialCarryOutcome] = []
    /// Every off-screen window indicator, worked out from the drawn windows each frame.
    var indicators = ImmersiveIndicatorModel()
    /// What a two-fist grab moves, one component each: the turn (radians about +Y), the push or
    /// pull (natural logarithm of the scale of every window's distance from the head) and the lift
    /// (meters up).
    typealias Motion = SIMD3<Float>
    /// How fast the turntable still turns and pushes after the fists let go, per second, slowing to a
    /// stop like a flicked scroll view. Zero when not coasting. It never lifts: `paging` does.
    private(set) var coast: Motion = .zero
    /// The rows on their way to rest with one at head height after the fists let go.
    private(set) var paging: RowPaging?
    /// The turn's share of the coast, in radians per second about +Y.
    var coastAngularVelocity: Float { coast.x }
    /// How fast a coast slows, per second: iOS's normal scroll deceleration rate of 0.998 per
    /// millisecond, so the speed halves about every 0.35 s and a coast travels half a second's
    /// worth of its release speed.
    nonisolated static let coastDecelerationPerSecond: Float = -1000 * log(0.998)
    /// Below this speed (per second) each part of a coast has come to rest.
    nonisolated static let coastRestSpeed: Float = 0.005

    /// Where the turntable and windows were when the two-fist grab began.
    private var grabStart: TwoHandGrabStart?
    /// The turn, push or pull and lift the turntable chases on a spring, since the grab began.
    private var grabSpring = TwoHandGrabSpring()
    /// How tightly the turntable follows the fists: the spring's natural frequency in radians per
    /// second, read from Settings every frame.
    var grabSpringStiffness: Float = ImmersiveFollowSpring.turntable.defaultStiffness

    private struct TwoHandGrabStart {
        let yaw: Float
        let origin: SIMD3<Float>
        /// The user's head in world space at the grab: the turn and the push and pull are about it.
        let head: SIMD3<Float>
        var windowPositions: [String: SIMD3<Float>]
        /// The head at the grab, in the turntable's own space, where it stays during the grab.
        var localHead: SIMD3<Float> {
            SpatialTurntableController.localPoint(head, in: SpatialTurntableController.worldTransform(yaw: yaw, origin: origin))
        }
    }

    /// The turntable's motion since the grab, chasing where the fists put it on a damped spring
    /// like the one the search field follows the head on.
    private struct TwoHandGrabSpring {
        var motion: Motion = .zero
        var velocity: Motion = .zero
        var target: Motion = .zero
        /// How far the head has moved over the floor since the grab: the turntable moves with it.
        var headOffset: SIMD3<Float> = .zero
        var headOffsetVelocity: SIMD3<Float> = .zero
        var targetHeadOffset: SIMD3<Float> = .zero

        mutating func step(deltaTime: Float, stiffness omega: Float) {
            LayoutSpring.step(&motion, &velocity, toward: target, omega: omega, deltaTime: deltaTime)
            LayoutSpring.step(&headOffset, &headOffsetVelocity, toward: targetHeadOffset, omega: omega, deltaTime: deltaTime)
        }
    }

    /// How much of a turn from the rotate buttons is still to come, and how fast it is shrinking.
    private var buttonTurn: (remaining: Float, velocity: Float) = (0, 0)

    /// Natural frequency (radians per second) of the turntable's spring during a swing to the front.
    nonisolated static let focusSpringStiffness: Float = 9.5
    private let focusSnapEpsilon: Float = 0.0008
    private var focusYawVelocity: Float = 0
    private var focusOriginVelocity: SIMD3<Float> = .zero

    init() {}

    // MARK: - Window Lifecycle & Arc Placement

    /// Synchronizes `windows` with the currently open agent IDs.
    /// Existing windows keep their exact local coordinates and custom placement. A window opened
    /// during the visit always appears `defaultArcRadius` from the user's eyes, straight where
    /// their head is pointing; room is then made for it. This is the one way to open a window.
    func syncOpenWindows(
        agentIDs: [String],
        headTransform: simd_float4x4 = matrix_identity_float4x4,
        eyeHeight: Float? = nil
    ) {
        setOpenWindows(agentIDs: agentIDs, headTransform: headTransform, eyeHeight: eyeHeight, duringVisit: true)
    }

    /// Windows already open when a visit begins go back to their saved places or fan out around
    /// the user; those opened during it appear in front.
    private func setOpenWindows(
        agentIDs: [String], headTransform: simd_float4x4, eyeHeight: Float? = nil, duringVisit: Bool
    ) {
        let openSet = Set(agentIDs)
        var existingByID: [String: SpatialChatWindow] = [:]
        for window in windows where openSet.contains(window.agentID) {
            existingByID[window.agentID] = window
        }

        var nextWindows: [SpatialChatWindow] = []
        nextWindows.reserveCapacity(agentIDs.count)

        let resolvedEyeHeight = eyeHeight ?? Self.resolvedEyeHeight(from: headTransform)
        let eye = localEyePoint(from: headTransform, eyeHeight: resolvedEyeHeight)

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

            if duringVisit {
                // Its own place from now on, whatever place it had before.
                let gaze = headTransform.columns.2
                let ahead = simd_quatf(angle: -turntableYaw, axis: SIMD3(0, 1, 0)).act(-SIMD3(gaze.x, gaze.y, gaze.z))
                var opened = SpatialChatWindow(
                    agentID: agentID,
                    localPosition: eye + simd_normalize(ahead) * Self.defaultArcRadius,
                    localYaw: 0,
                    hasCustomPlacement: true
                )
                Self.aim(&opened, at: eye)
                savedCustomPlacements[agentID] = opened.localPosition
                orderedWindows.append(opened)
                nextWindows.append(opened)
                continue
            }

            if let saved = savedCustomPlacements[agentID] {
                var restored = SpatialChatWindow(
                    agentID: agentID,
                    localPosition: saved,
                    localYaw: 0,
                    hasCustomPlacement: true
                )
                Self.aim(&restored, at: eye)
                orderedWindows.append(restored)
                nextWindows.append(restored)
                continue
            }

            let slotAngle = nextAvailableArcAngle(
                existingWindows: nextWindows,
                headTransform: headTransform,
                eye: eye
            )
            // On a circle around the user's head, wherever the head now is on the turntable.
            let localPos = SIMD3(eye.x, 0, eye.z) + Self.arcPosition(
                azimuth: slotAngle,
                radius: Self.defaultArcRadius,
                height: resolvedEyeHeight
            )
            var placed = SpatialChatWindow(
                agentID: agentID,
                localPosition: localPos,
                localYaw: 0,
                hasCustomPlacement: false
            )
            Self.aim(&placed, at: eye)
            orderedWindows.append(placed)
            nextWindows.append(placed)
        }

        windows = orderedWindows

        // A window opened during the visit pops in, and room is made for it on the next frame.
        for window in windows where existingByID[window.agentID] == nil {
            if duringVisit { newlyOpenedAgentIDs.insert(window.agentID) }
            drawn[window.agentID] = DrawnWindow(window, poppingIn: duringVisit)
        }
        newlyOpenedAgentIDs.formIntersection(openSet)
        drawn = drawn.filter { openSet.contains($0.key) }
        peeks = peeks.filter { openSet.contains($0.key) }
        peekMemory = peekMemory.filter { openSet.contains($0.key) }
        peekScenes = peekScenes.filter { openSet.contains($0.key) }

        rebaseGrab(windows.map(\.agentID).filter { existingByID[$0] == nil })
    }

    /// Lays out the windows around the user's head for a new visit to the Immersive Space: the
    /// first agent straight ahead, the rest fanned to either side in order.
    func arrangeAroundHead(agentIDs: [String], headTransform: simd_float4x4) {
        latestHeadTransform = headTransform
        recenterOrigin(toHeadTransform: headTransform)
        // Nothing still moving from an earlier visit.
        coast = .zero
        paging = nil
        buttonTurn = (0, 0)
        isAnimatingFocus = false
        windows = []
        drawn = [:]
        peeks = [:]
        peekMemory = [:]
        peekScenes = [:]
        peekOrder = []
        newlyOpenedAgentIDs = []
        setOpenWindows(agentIDs: agentIDs, headTransform: headTransform, duringVisit: false)
    }

    /// How big the window is drawn, in points: what it covers depends on it.
    func setSize(_ size: CGSize, for agentID: String) {
        guard let index = index(of: agentID), windows[index].size != size else { return }
        windows[index].size = size
    }

    /// Returns the window state for an agent ID if currently open.
    func window(for agentID: String) -> SpatialChatWindow? {
        windows.first { $0.agentID == agentID }
    }

    // MARK: - Individual 3D Window Placement

    /// Moves a single chat window freely in `turntableRoot` local space (X/Y/Z), turning and
    /// tilting it to face the user's head without disturbing any other window.
    func moveWindow(
        agentID: String,
        toLocalPosition position: SIMD3<Float>,
        headTransform: simd_float4x4
    ) {
        guard let index = windows.firstIndex(where: { $0.agentID == agentID }) else { return }
        guard position.x.isFinite, position.y.isFinite, position.z.isFinite else { return }
        latestHeadTransform = headTransform
        let head = turntableWorldTransform.inverse * headTransform.columns.3
        let placed = Self.clearOfHead(position, head: SIMD3(head.x, head.y, head.z))
        windows[index].localPosition = placed
        Self.aim(&windows[index], at: localEyePoint(from: headTransform))
        windows[index].hasCustomPlacement = true
        savedCustomPlacements[agentID] = placed
        // Put here: drawn here at once, keeping any pop-in under way.
        drawn[agentID, default: DrawnWindow(windows[index])].snapPose(to: windows[index])
        peeks[agentID] = nil
    }

    /// Puts a window back exactly where it was, as a carry that was cancelled leaves it.
    private func restore(_ index: Int, to pose: SpatialWindowPose) {
        windows[index].pose = pose
        savedCustomPlacements[windows[index].agentID] = pose.hasCustomPlacement ? pose.localPosition : nil
        drawn[windows[index].agentID, default: DrawnWindow(windows[index])].snapPose(to: windows[index])
    }

    // MARK: - Moving Windows by Hand

    func index(of agentID: String) -> Int? {
        windows.firstIndex { $0.agentID == agentID }
    }

    /// The hand takes a window by its bar. Whatever was moving it lets go of it, and any other
    /// window still held by its bar or a corner is put down: one drag moves one window, so a hold
    /// whose end never arrived cannot outlive the next drag.
    @discardableResult
    func beginDrag(agentID: String) -> Bool {
        guard let index = index(of: agentID) else { return false }
        endHandMoves()
        commitDrawnPose(at: index)
        windows[index].activity = .dragging
        return true
    }

    /// The hand takes a window by a bottom corner to resize it. Any other window still held by its
    /// bar or a corner is put down, as for `beginDrag`.
    @discardableResult
    func beginResize(agentID: String) -> Bool {
        guard let index = index(of: agentID) else { return false }
        endHandMoves()
        commitDrawnPose(at: index)
        windows[index].activity = .resizing
        return true
    }

    /// The hand lets go: every window held by its bar or a corner rests on the turntable again,
    /// including one whose own drag ended without telling us.
    func endHandMoves() {
        for index in windows.indices where windows[index].activity.isHeldByHand {
            windows[index].activity = .resting
        }
    }

    /// A long pinch on a window's indicator picks the window up. One window at a time.
    @discardableResult
    func beginCarry(
        agentID: String,
        flagSize: CGSize,
        pointsLeft: Bool,
        grabOffset: SIMD3<Float>,
        hand: SIMD3<Float>
    ) -> Bool {
        guard carriedWindow == nil, let index = index(of: agentID) else { return false }
        // Its own place, which a peeking window is not drawn in: a cancelled carry goes back there.
        let original = windows[index].pose
        commitDrawnPose(at: index)
        windows[index].activity = .carried(SpatialWindowCarry(
            flagSize: flagSize,
            pointsLeft: pointsLeft,
            original: original,
            grabOffset: grabOffset,
            hand: hand
        ))
        return true
    }

    /// The pinch carrying a window has moved.
    func moveCarry(agentID: String, hand: SIMD3<Float>) {
        updateCarry(agentID) { carry in
            if carry.phase == .carrying { carry.hand = hand }
        }
    }

    /// The pinch carrying a window opened: the window finishes where it was let go.
    func releaseCarry(agentID: String, hand: SIMD3<Float>? = nil) {
        updateCarry(agentID) { carry in
            guard carry.phase == .carrying else { return }
            if let hand { carry.hand = hand }
            carry.phase = .placing
        }
    }

    /// The system took the pinch away: the window goes back into its indicator.
    func cancelCarry(agentID: String) {
        updateCarry(agentID) { carry in
            if carry.phase == .carrying { carry.phase = .returning }
        }
    }

    /// Of the indicators that have faded from the layout, the ones to take out of the scene: all
    /// but the one whose pinch is carrying its window, which stays (hidden) until that pinch opens
    /// or is cancelled, so the pinch can still end.
    func indicatorsToRemove(_ faded: some Sequence<String>) -> [String] {
        let held = windows.first { $0.activity.carry?.phase == .carrying }?.agentID
        return faded.filter { $0 != held }
    }

    /// Indicators no longer shown take their pinches with them, and no pinch will open on them:
    /// a window still held by one of them is put down where it is.
    func indicatorsRemoved(_ agentIDs: some Sequence<String>) {
        for agentID in agentIDs { releaseCarry(agentID: agentID) }
    }

    private func updateCarry(_ agentID: String, _ change: (inout SpatialWindowCarry) -> Void) {
        guard let index = index(of: agentID), var carry = windows[index].activity.carry else { return }
        change(&carry)
        windows[index].activity = .carried(carry)
    }

    /// What has finished as carried windows stepped since last asked.
    func takeCarryOutcomes() -> [SpatialCarryOutcome] {
        defer { carryOutcomes = [] }
        return carryOutcomes
    }

    /// Moves every carried window toward the hand (or back into its indicator), growing it out of
    /// its flag as it goes, and puts down each one whose growth has settled.
    private func stepCarries(deltaTime: Float) {
        for index in windows.indices {
            guard var carry = windows[index].activity.carry else { continue }
            let agentID = windows[index].agentID
            carry.morph.target = carry.phase == .returning ? 0 : 1
            carry.morph.step(deltaTime: deltaTime)
            let target = carry.hand - carry.grabOffset
            let world = IndicatorWindowMorph.position(
                carry.morph.progress,
                from: indicators.worldPose(of: agentID)?.position ?? target,
                to: target
            )
            windows[index].activity = .carried(carry)
            moveWindow(agentID: agentID, toLocalPosition: Self.localPoint(world, in: turntableWorldTransform), headTransform: latestHeadTransform)

            guard carry.morph.isSettled else { continue }
            switch carry.phase {
            case .carrying:
                break
            case .placing:
                windows[index].activity = .resting
                carryOutcomes.append(.placed(agentID: agentID))
            case .returning:
                restore(index, to: carry.original)
                windows[index].activity = .resting
                carryOutcomes.append(.returned(agentID: agentID))
            }
        }
    }

    // MARK: - Turntable Rotation & Shortest-Path Focus

    /// Swings `agentID`'s window straight ahead of the user's gaze by the shortest way round, and
    /// brings the whole ring of windows back around the user if they have moved since, every
    /// window turning to face the user's head as it goes.
    @discardableResult
    func focusWindow(
        agentID: String,
        headTransform: simd_float4x4 = matrix_identity_float4x4
    ) -> Float? {
        guard let target = window(for: agentID) else { return nil }
        latestHeadTransform = headTransform
        // A window just opened is already in front, where the user is looking.
        guard !isPoppingIn(agentID) else { return 0 }

        // The ring ends centred under the head, so the window's direction from the turntable's
        // center is then its direction from the head. World azimuth of a local point after
        // turntable rotation R_y(yaw) is (localAzimuth - yaw).
        let desiredYaw = Self.horizontalAzimuth(of: target.localPosition)
            - Self.headForwardAzimuth(from: headTransform)
        let delta = Self.shortestAngleDelta(from: turntableYaw, to: desiredYaw)

        targetYaw = turntableYaw + delta
        targetOrigin = Self.floorPoint(below: headTransform)
        if !isAnimatingFocus {
            focusYawVelocity = 0
            focusOriginVelocity = .zero
        }
        isAnimatingFocus = true
        stopTurning()
        // Every window turns to face the head as the swing goes: see `faceLiveEye`.
        return delta
    }

    /// Turns the turntable by `deltaYaw` more (from the rotate buttons), on its spring as `step`
    /// runs. The windows turn around the user, wherever they now are.
    func applyManualTurntableDelta(
        _ deltaYaw: Float,
        headTransform: simd_float4x4 = matrix_identity_float4x4
    ) {
        guard deltaYaw.isFinite, abs(deltaYaw) > 0 else { return }
        latestHeadTransform = headTransform
        isAnimatingFocus = false
        coast = .zero
        buttonTurn.remaining += deltaYaw
    }

    /// Ends a two-fist move at once: the rows go straight to where they were going to rest, and the
    /// windows are drawn springing there.
    func finishPaging() {
        guard let rise = paging?.finish() else { return }
        paging = nil
        for index in windows.indices where windows[index].activity == .resting {
            windows[index].localPosition.y += rise
            if windows[index].hasCustomPlacement { savedCustomPlacements[windows[index].agentID] = windows[index].localPosition }
        }
    }

    /// Stops a coast, and a turn from the rotate buttons, where they are.
    func stopTurning() {
        coast = .zero
        buttonTurn = (0, 0)
    }

    /// Springs what is left of a turn from the rotate buttons toward none.
    private func stepButtonTurn(deltaTime: Float) {
        var left = buttonTurn
        LayoutSpring.step(&left.remaining, &left.velocity, toward: 0, omega: max(grabSpringStiffness, 0), deltaTime: deltaTime)
        if abs(left.remaining) <= focusSnapEpsilon, abs(left.velocity) <= focusSnapEpsilon { left = (0, 0) }
        let turned = buttonTurn.remaining - left.remaining
        buttonTurn = left
        turn(by: turned, about: Self.floorPoint(below: latestHeadTransform))
    }

    /// Turns the turntable by `deltaYaw` about the vertical line through `pivot`.
    private func turn(by deltaYaw: Float, about pivot: SIMD3<Float>) {
        turntableYaw += deltaYaw
        targetYaw = turntableYaw
        let turn = simd_quatf(angle: deltaYaw, axis: SIMD3<Float>(0, 1, 0))
        turntableOrigin = pivot + turn.act(turntableOrigin - pivot)
    }

    // MARK: - Two-Fist Grab

    /// Takes hold of the turntable, stopping any coast or settling push where it is: later grab
    /// updates are measured from where everything is now.
    func beginTwoHandGrab(headTransform: simd_float4x4) {
        // Both hands are fists, so neither is pinching: a window still waiting on a pinch to open
        // is put down where it is.
        for window in windows where window.activity.carry?.phase == .carrying {
            releaseCarry(agentID: window.agentID)
        }
        isTurntableGrabbed = true
        isAnimatingFocus = false
        coast = .zero
        paging = nil
        buttonTurn = (0, 0)
        targetYaw = turntableYaw
        grabSpring = TwoHandGrabSpring()
        latestHeadTransform = headTransform
        let head = headTransform.columns.3
        grabStart = TwoHandGrabStart(
            yaw: turntableYaw,
            origin: turntableOrigin,
            head: SIMD3(head.x, head.y, head.z),
            windowPositions: Dictionary(uniqueKeysWithValues: windows.map { ($0.agentID, $0.localPosition) })
        )
    }

    /// Where the fists now put the turntable, all since the grab began: turned by `rotation`
    /// (radians about +Y) about the user, each window's distance from the user's head scaled by
    /// `separationScale`, and everything on it raised by `lift` meters. The turntable chases that
    /// on its spring as `step` runs.
    func updateTwoHandGrab(rotation: Float, separationScale: Float, lift: Float = 0, headTransform: simd_float4x4) {
        guard isTurntableGrabbed, rotation.isFinite, lift.isFinite, separationScale.isFinite, separationScale > 0 else { return }
        grabSpring.target = Motion(rotation, log(separationScale), lift)
        latestHeadTransform = headTransform
    }

    /// Lets go of the turntable. It keeps turning and pushing at the speed its spring was moving,
    /// coasting and slowing to a stop, and the rows go on by at the speed they were until one rests at
    /// head height, so it all carries on from where it was without a jump.
    func endTwoHandGrab() {
        guard isTurntableGrabbed else { return }
        isTurntableGrabbed = false
        grabStart = nil
        coast = Self.stillMoving(Motion(grabSpring.velocity.x, grabSpring.velocity.y, 0))
        let eye = localEyePoint(from: latestHeadTransform)
        paging = RowPaging(rows: rows(around: eye).map { $0.height - eye.y }, velocity: grabSpring.velocity.z)
    }

    /// `velocity` with each part that has come to rest at zero.
    private static func stillMoving(_ velocity: Motion) -> Motion {
        var moving = velocity
        for part in 0..<3 where !(abs(velocity[part]) >= coastRestSpeed && velocity[part].isFinite) { moving[part] = 0 }
        return moving
    }

    /// Advances the two-fist turntable's spring by `deltaTime` and puts the windows where it is.
    private func stepGrabSpring(deltaTime: Float) {
        guard let start = grabStart else { return }
        // Turn about the vertical line through the head, and carry the whole turntable along
        // with the head as it moves: the turntable is about the user, wherever they go.
        let pivot = SIMD3<Float>(start.head.x, 0, start.head.z)
        grabSpring.targetHeadOffset = Self.floorPoint(below: latestHeadTransform) - pivot
        grabSpring.step(deltaTime: deltaTime, stiffness: max(grabSpringStiffness, 0))
        let turn = simd_quatf(angle: grabSpring.motion.x, axis: SIMD3<Float>(0, 1, 0))
        turntableYaw = start.yaw + grabSpring.motion.x
        targetYaw = turntableYaw
        turntableOrigin = pivot + grabSpring.headOffset + turn.act(start.origin - pivot)

        // Measured from the grab, so pulling the windows in to the head and pushing them out again
        // restores their proportions.
        let grabHead = start.localHead
        moveContents { window in
            start.windowPositions[window.agentID].map {
                grabHead + ($0 - grabHead) * exp(grabSpring.motion.y) + SIMD3(0, grabSpring.motion.z, 0)
            }
        }
    }

    /// Moves what rests on the turntable to where `place` puts it (nil leaves it), none nearer the
    /// head than `headClearance`. Each window's drawn place moves with it: this motion is already
    /// smooth.
    private func moveContents(_ place: (SpatialChatWindow) -> SIMD3<Float>?) {
        let head = latestHeadTransform.columns.3
        let localHead = Self.localPoint(SIMD3(head.x, head.y, head.z), in: turntableWorldTransform)
        for index in windows.indices where windows[index].activity == .resting {
            guard let position = place(windows[index]) else { continue }
            let placed = Self.clearOfHead(position, head: localHead)
            drawn[windows[index].agentID]?.position += placed - windows[index].localPosition
            windows[index].localPosition = placed
            if windows[index].hasCustomPlacement {
                savedCustomPlacements[windows[index].agentID] = placed
            }
        }
    }

    /// Measures windows whose places were set during a grab, by opening or making room, as if they
    /// had been there since it began, so the grab carries on from where they are without a jump.
    func rebaseGrab(_ agentIDs: some Sequence<String>) {
        guard var start = grabStart else { return }
        for agentID in agentIDs {
            guard let window = window(for: agentID) else { continue }
            let offset = window.localPosition - SIMD3(0, grabSpring.motion.z, 0) - start.localHead
            start.windowPositions[agentID] = start.localHead + offset / exp(grabSpring.motion.y)
        }
        grabStart = start
    }

    /// One frame of the layout model, from the head last seen.
    func step(deltaTime: Float) {
        step(deltaTime: deltaTime, headTransform: latestHeadTransform)
    }

    /// One frame of the layout model, in order: the turntable, the windows' real places, windows
    /// carried by hand, room for windows just opened, peeks, and every window's spring toward where
    /// those put it. Each stage reads only what the ones before it wrote; rendering reads
    /// `drawnWindow`, `drawnOrientation`, `drawnScale` and the turntable.
    func step(deltaTime: Float, headTransform: simd_float4x4) {
        latestHeadTransform = headTransform
        let clampedDt = min(max(deltaTime, 0), 0.1)
        guard clampedDt > 0 else { return }
        stepTurntable(deltaTime: clampedDt)
        faceLiveEye()
        stepCarries(deltaTime: clampedDt)
        makeRoomForOpenedWindows()
        updatePeeks(eye: localEyePoint(from: latestHeadTransform))
        stepWindowSprings(deltaTime: clampedDt)
    }

    /// True while the fists, a coast, the rotate buttons or a swing to the front move the turntable.
    var isTurntableManipulated: Bool {
        isTurntableGrabbed || coast != .zero || paging != nil || isAnimatingFocus || buttonTurn != (0, 0)
    }

    private func stepTurntable(deltaTime: Float) {
        if grabStart != nil {
            stepGrabSpring(deltaTime: deltaTime)
        }
        guard !isTurntableGrabbed else { return }
        if coast != .zero {
            stepCoast(deltaTime: deltaTime)
        }
        if paging != nil {
            stepPaging(deltaTime: deltaTime)
        }
        if buttonTurn != (0, 0) {
            stepButtonTurn(deltaTime: deltaTime)
        }
        if isAnimatingFocus {
            stepFocus(deltaTime: deltaTime)
        }
    }

    /// Springs the turntable toward where a swing to the front is taking it.
    private func stepFocus(deltaTime: Float) {
        var yaw = SIMD2(turntableYaw, 0), yawVelocity = SIMD2(focusYawVelocity, 0)
        LayoutSpring.step(&yaw, &yawVelocity, toward: SIMD2(targetYaw, 0), omega: Self.focusSpringStiffness, deltaTime: deltaTime)
        LayoutSpring.step(&turntableOrigin, &focusOriginVelocity, toward: targetOrigin, omega: Self.focusSpringStiffness, deltaTime: deltaTime)
        turntableYaw = yaw.x
        focusYawVelocity = yawVelocity.x
        if abs(targetYaw - turntableYaw) <= focusSnapEpsilon, abs(focusYawVelocity) <= focusSnapEpsilon,
           simd_distance(targetOrigin, turntableOrigin) <= focusSnapEpsilon, simd_length(focusOriginVelocity) <= focusSnapEpsilon {
            turntableYaw = targetYaw
            turntableOrigin = targetOrigin
            focusYawVelocity = 0
            focusOriginVelocity = .zero
            isAnimatingFocus = false
        }
    }

    /// Every resting window faces the user's head from where it is, wherever they go.
    private func faceLiveEye() {
        let eye = localEyePoint(from: latestHeadTransform)
        for index in windows.indices where windows[index].activity == .resting {
            Self.aim(&windows[index], at: eye)
        }
    }

    /// Whether the model moved windows' real places itself since last asked, so they need saving.
    func takeLayoutChange() -> Bool {
        defer { layoutChangedByModel = false }
        return layoutChangedByModel
    }

    /// Advances a coast by `deltaTime`: each speed decays exponentially, and the motion is the
    /// exact distance that decaying speed covers in the step. The turn and the push are about the
    /// user's head where it now is.
    private func stepCoast(deltaTime: Float) {
        let k = Self.coastDecelerationPerSecond
        let decay = exp(-k * deltaTime)
        let motion = coast * ((1 - decay) / k)
        coast = Self.stillMoving(coast * decay)
        turn(by: motion.x, about: Self.floorPoint(below: latestHeadTransform))
        guard motion.y != 0 else { return }
        paging?.scale(by: exp(motion.y))
        let head = latestHeadTransform.columns.3
        let localHead = Self.localPoint(SIMD3(head.x, head.y, head.z), in: turntableWorldTransform)
        moveContents { localHead + ($0.localPosition - localHead) * exp(motion.y) }
    }

    /// Moves the rows on by `deltaTime`, on their way to rest with one at head height.
    private func stepPaging(deltaTime: Float) {
        guard let rise = paging?.step(deltaTime: deltaTime) else { return }
        moveContents { $0.localPosition + SIMD3(0, rise, 0) }
        if paging?.isAtRest == true { paging = nil }
    }

    // MARK: - Spotlight HUD Head-Space Offset

    /// The lowest the search field HUD may be dragged in view, in radians below eye level: the
    /// bottom of the band the off-screen indicators stack in, 27° below eye level.
    static var lowestSpotlightHUDElevation: Float {
        -(PeripheralIndicatorLayout.stackReach + PeripheralIndicatorLayout.indicatorHalfAngles.y)
    }

    /// Puts the head-anchored Spotlight HUD wherever the user drags it, short of their own head
    /// and with the bottom of its field no lower in view than the indicators' band.
    func setSpotlightHUDOffset(_ offset: SIMD3<Float>) {
        guard offset.x.isFinite, offset.y.isFinite, offset.z.isFinite else { return }
        let fieldHalfHeight = Float(ImmersiveSpotlightHUD.fieldHeight / 2) / ImmersiveSpotlightHUD.pointsPerMeter
        let lowestY = hypot(offset.x, offset.z) * tan(Self.lowestSpotlightHUDElevation) + fieldHalfHeight
        var offset = offset
        offset.y = max(offset.y, lowestY)
        spotlightHUDOffset = Self.clearOfHead(offset, head: .zero)
    }

    nonisolated static let spotlightHUDOffsetKey = "immersiveHUDOffset.v1"

    /// Remembers where the HUD was dragged, so the next Immersive visit, even after a relaunch,
    /// puts it there again.
    func saveSpotlightHUDOffset(in defaults: UserDefaults = .standard) {
        let offset = spotlightHUDOffset
        defaults.set([Double(offset.x), Double(offset.y), Double(offset.z)], forKey: Self.spotlightHUDOffsetKey)
    }

    /// Puts the HUD where it was last dragged to, or leaves it at its default if it never was.
    func restoreSpotlightHUDOffset(from defaults: UserDefaults = .standard) {
        guard let stored = defaults.array(forKey: Self.spotlightHUDOffsetKey) as? [Double], stored.count == 3 else { return }
        setSpotlightHUDOffset(SIMD3(Float(stored[0]), Float(stored[1]), Float(stored[2])))
    }

    // MARK: - World-Space Transforms

    /// The world-space 4x4 transform matrix of `turntableRoot`.
    var turntableWorldTransform: simd_float4x4 {
        Self.worldTransform(yaw: turntableYaw, origin: turntableOrigin)
    }

    nonisolated static func worldTransform(yaw: Float, origin: SIMD3<Float>) -> simd_float4x4 {
        var transform = simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0)))
        transform.columns.3 = SIMD4<Float>(origin.x, origin.y, origin.z, 1.0)
        return transform
    }

    /// Computes a window's current world-space position (`turntableWorldTransform * localPosition`).
    func worldPosition(for window: SpatialChatWindow) -> SIMD3<Float> {
        let world4 = turntableWorldTransform * SIMD4<Float>(window.localPosition, 1.0)
        return SIMD3<Float>(world4.x, world4.y, world4.z)
    }

    /// Centers the turntable's horizontal XZ origin around the user's current head position.
    func recenterOrigin(toHeadTransform headTransform: simd_float4x4) {
        turntableOrigin = Self.floorPoint(below: headTransform)
    }

    // MARK: - Deterministic Spatial Math Helpers

    nonisolated static func floorPoint(below headTransform: simd_float4x4) -> SIMD3<Float> {
        SIMD3<Float>(headTransform.columns.3.x, 0, headTransform.columns.3.z)
    }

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

    /// How near straight up or down, in radians, counts as overhead or underfoot.
    nonisolated static let overheadAngle: Float = 2 * .pi / 180

    /// Turns and tilts `window` so its +Z face points straight at `eye`. Directly above or below
    /// the eye there is no way round to face, so it keeps its turn and only tilts.
    nonisolated static func aim(_ window: inout SpatialChatWindow, at eye: SIMD3<Float>) {
        let toEye = eye - window.localPosition
        // Straight overhead or underfoot every way round is as level as any other, and the least
        // movement of the head would spin the window; there it keeps its turn and only tilts.
        if hypot(toEye.x, toEye.z) > tan(overheadAngle) * abs(toEye.y) {
            window.localYaw = atan2(toEye.x, toEye.z)
        }
        window.localPitch = atan2(-toEye.y, toEye.x * sin(window.localYaw) + toEye.z * cos(window.localYaw))
    }

    /// The rotation of a window in `turntableRoot` local space: its turn, then its tilt.
    nonisolated static func orientation(of window: SpatialChatWindow) -> simd_quatf {
        simd_quatf(angle: window.localYaw, axis: SIMD3<Float>(0, 1, 0))
            * simd_quatf(angle: window.localPitch, axis: SIMD3<Float>(1, 0, 0))
    }

    /// The point windows face: the head's position, at the eye height the turntable reads from it.
    nonisolated static func eyePoint(from headTransform: simd_float4x4) -> SIMD3<Float> {
        SIMD3(headTransform.columns.3.x, resolvedEyeHeight(from: headTransform), headTransform.columns.3.z)
    }

    nonisolated static func localPoint(_ world: SIMD3<Float>, in transform: simd_float4x4) -> SIMD3<Float> {
        let local = transform.inverse * SIMD4(world, 1)
        return SIMD3(local.x, local.y, local.z)
    }

    /// The head's eye point in `turntableRoot` local space now.
    func localEyePoint(from headTransform: simd_float4x4, eyeHeight: Float? = nil) -> SIMD3<Float> {
        var eye = Self.eyePoint(from: headTransform)
        if let eyeHeight { eye.y = eyeHeight }
        return Self.localPoint(eye, in: turntableWorldTransform)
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

    nonisolated private static func resolvedEyeHeight(from headTransform: simd_float4x4) -> Float {
        let headY = headTransform.columns.3.y
        return headY > 0.4 ? headY : defaultEyeHeight
    }

    /// Selects the first unoccupied alternating arc slot around the user's head, relative to
    /// their current gaze, as an azimuth about the head in `turntableRoot` local coordinates.
    private func nextAvailableArcAngle(
        existingWindows: [SpatialChatWindow],
        headTransform: simd_float4x4,
        eye: SIMD3<Float>
    ) -> Float {
        let baseLocalAzimuth = Self.normalizeAngle(
            Self.headForwardAzimuth(from: headTransform) + turntableYaw
        )
        let occupiedAzimuths = existingWindows.map { Self.horizontalAzimuth(of: $0.localPosition - eye) }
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
