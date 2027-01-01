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
    var hasSettingsTabs: Bool { agentID == VisionAppModel.settingsWindowKey }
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
    /// The highest in view a list may end, in radians above straight ahead of the head. The very
    /// edge of the view, at about 30°, cuts it off.
    static let highestListElevation: Float = 27 * .pi / 180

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
    /// `headUp` is the up of the head the view is round, in the field's frame, which stays level: the
    /// top of the view goes up and down in that frame as the head tilts.
    static func needed(at offset: SIMD3<Float>, listReach: Float, headUp: SIMD3<Float> = SIMD3(0, 1, 0)) -> Float {
        // A head tilted far enough up has the whole way up in view.
        guard listReach > 0, let highest = HeadSpace.levelElevation(
            ofViewElevation: highestListElevation, toward: offset, headUp: headUp
        ) else { return 0 }
        // The field faces the head, so its list rises square to the line of sight.
        let list = atan(listReach / simd_length(offset))
        return max(HeadSpace.angles(of: offset).y + list - highest, 0)
    }

    mutating func step(
        from offset: SIMD3<Float>, headUp: SIMD3<Float> = SIMD3(0, 1, 0), stiffness: Float, deltaTime: Float
    ) {
        var target = matrix_identity_float4x4
        target.columns.3.x = Self.needed(at: offset, listReach: longestReach, headUp: headUp)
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

    /// Where a field dragged to `offset` is drawn: as far from the head, and as much lower in view,
    /// though its matches never bring its middle below `floor`, an elevation from level in radians.
    func place(_ offset: SIMD3<Float>, noLowerThan floor: Float? = nil) -> SIMD3<Float> {
        let angles = HeadSpace.angles(of: offset)
        let drop = floor.map { min(angle, max(angles.y - $0, 0)) } ?? angle
        guard drop != 0 else { return offset }
        return HeadSpace.point(at: angles - SIMD2(0, drop), distance: simd_length(offset))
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

    /// World-space horizontal center of `turntableRoot` (Y stays at 0; windows carry eye height). The
    /// turntable itself never turns: each row of windows on it turns on its own, which moves the
    /// windows, so where they are is all there is to remember of it.
    var turntableOrigin: SIMD3<Float> = .zero
    /// Open spatial chat windows owned by `turntableRoot`.
    var windows: [SpatialChatWindow] = []
    /// Where the draggable Agent Bar sits in its frame on General Forward: straight ahead at its saved
    /// horizontal distance, at its saved height relative to the head (does not rotate with the turntable).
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
    /// True while a window is swinging to the front.
    var isAnimatingFocus: Bool { swing != nil }

    /// Remembers custom dragged placements across transient close/reopen within a session.
    var savedCustomPlacements: [String: SIMD3<Float>] = [:]

    // MARK: Layout Model State

    /// The head as the model last saw it.
    var latestHeadTransform = matrix_identity_float4x4
    @ObservationIgnored private var headStability = HeadStability()
    @ObservationIgnored var headStabilityZone: Float = 0
    @ObservationIgnored var headStabilityRamp: Float = 0

    var stabilizedHeadTransform: simd_float4x4? { headStability.transform }
    var effectEye: SIMD3<Float> { localEyePoint(from: stabilizedHeadTransform ?? latestHeadTransform) }
    /// Where each window is drawn, on its spring. Never saved: a window's real place is its
    /// `localPosition`, `localYaw` and `localPitch` (its home).
    var drawn: [String: DrawnWindow] = [:]
    /// Windows opened during this visit whose room has not been made yet.
    var newlyOpenedAgentIDs: Set<String> = []
    /// Where each resting window stands this frame beside its own place, drawn only (V3).
    var temporaryPlaces: [String: TemporaryPlace] = [:]
    /// Where the eyes were, in turntable space, when the windows were last arranged: rows stand round
    /// here, so that they do not jostle with every movement of the head.
    var standingFits: [String: RowFit] = [:]
    var layoutEye = SIMD3<Float>(0, SpatialTurntableController.defaultEyeHeight, 0)
    /// How far each two windows are over one another because the user put them so, in radians round
    /// the user (`RowCircle`).
    var overlaps: [WindowPair: Float] = [:]
    /// The windows put somewhere since the last frame, by hand or as a visit begins.
    enum Placement: Equatable { case released, resolved }
    var putDown: [String: Placement] = [:]
    /// How far the turntable is pulled in past where nothing can come nearer, as a share of the distance
    /// (its natural logarithm): it gives a little, and springs back once the fists let go.
    private(set) var pullGive: Float = 0
    /// Where each window last peeked, kept until it is back home at rest (P11).
    var peekMemory: [String: WindowPeek] = [:]
    /// The scenes in which each window's place failed, while things are still about as they were.
    var peekScenes: [String: [PeekScene]] = [:]
    /// The resting windows in the order peeks are worked out, nearest the eye first.
    var peekOrder: [String] = []
    /// How windows are drawn smaller away from the head's direction, read from Settings every frame.
    var edgeScaling = EdgeScaling()
    /// Whether the panel on the head ray is drawn at `depthTargetDistance` from the head.
    var depthEnabled = false
    /// How many meters from the head the panel on the head ray is drawn, if it is farther than that.
    /// Kept while Depth is off, so a window easing back out still has the distance it eases from.
    var depthTargetDistance = DepthSetting.defaultTarget / 100
    /// The single window whose visible panel acquired focused Depth.
    @ObservationIgnored var depthTargetID: String?
    /// What a hand has hold of, while it drags or resizes a window.
    var handHold: HandHold?
    /// The window a hand holds still, where the hand was when it began to, and for how long it has.
    var hold: DragHold?
    /// How long a window is held still before room opens for it, in seconds, read from Settings every frame.
    var holdTime: Float = ImmersiveRowSetting.hold.defaultValue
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
    /// How fast everything is still pushed out or pulled in after the fists let go, per second, slowing
    /// to a stop like a flicked scroll view. Zero when not coasting.
    private(set) var pushCoast: Float = 0
    /// The rows turning on their own, each at its own speed, after the fists let go of them or from the
    /// rotate buttons.
    private(set) var rowTurns: [RowTurn] = []
    /// The rows on their way to rest with one at the level after the fists let go.
    private(set) var paging: RowPaging?

    /// The windows the hand has taken while the turntable was moving by itself. They stay where they are
    /// put down, and do not go on with the others.
    private var takenByHand: Set<String> = []

    struct RowTurn: Equatable, Sendable {
        /// The windows that turn.
        var agentIDs: Set<String>
        /// In radians per second about +Y.
        var velocity: Float = 0
        /// How much of a turn from the rotate buttons is still to come, or nil for a coast.
        var remaining: Float?
    }
    /// How fast a coast slows, per second: iOS's normal scroll deceleration rate of 0.998 per
    /// millisecond, so the speed halves about every 0.35 s and a coast travels half a second's
    /// worth of its release speed.
    nonisolated static let coastDecelerationPerSecond: Float = -1000 * log(0.998)
    /// Below this speed (per second) each part of a coast has come to rest.
    nonisolated static let coastRestSpeed: Float = 0.005
    /// Individual windows in free motion, in meters per second along the turntable's axes.
    private(set) var windowCoasts: [String: SIMD3<Float>] = [:]

    /// Where the turntable and windows were when the two-fist grab began.
    private var grabStart: TwoHandGrabStart?
    /// The turn, push or pull and lift the turntable chases on a spring, since the grab began.
    private var grabSpring = TwoHandGrabSpring()
    /// How tightly the turntable follows the fists: the spring's natural frequency in radians per
    /// second, read from Settings every frame.
    var grabSpringStiffness: Float = ImmersiveFollowSpring.turntable.defaultStiffness

    /// The level rows rest at, in meters above the eyes. Every row is brought to this level, and the
    /// current row is the one nearest to it. Set in Settings (`setRowLevel`).
    var rowLevel: Float = ImmersiveRowSetting.height.defaultValue
    /// How hard a row holds on to the level as the next is pulled to it, read from Settings every frame.
    var rowPull: Float = ImmersiveRowSetting.force.defaultValue

    /// How far the fists have pulled past the stop, which they do not have to push back out.
    private var pullSlack: Float = 0

    private struct TwoHandGrabStart {
        let origin: SIMD3<Float>
        /// The user's head in world space at the grab.
        let head: SIMD3<Float>
        /// What the turn and the push and pull are about, in the turntable's own space, where it stays
        /// during the grab: the middle of the level rows rest at.
        let center: SIMD3<Float>
        var windowPositions: [String: SIMD3<Float>]
        /// The level rows rest at as the fists closed: moved while they hold everything, the rows page to
        /// it once they let go.
        let rowLevel: Float
        /// The windows in the row the user looked at as the fists closed.
        var turning: Set<String>?
        /// How far each window has turned since, with its row, in radians about +Y.
        var turned: [String: Float] = [:]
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

    /// A window swinging to the front: what is left to move, and how fast that is changing.
    private struct Swing {
        let targetID: String
        let targetAzimuth: Float
        /// The windows of its row, which turn with it.
        var agentIDs: Set<String>
        /// The row's turn (radians about +Y) and everything's rise (meters).
        var left: SIMD2<Float>
        var leftVelocity: SIMD2<Float>
        /// Where `turntableOrigin` is heading.
        var origin: SIMD3<Float>
        var originVelocity: SIMD3<Float>
    }
    private var swing: Swing?

    /// Natural frequency (radians per second) of the turntable's spring during a swing to the front.
    nonisolated static let focusSpringStiffness: Float = 9.5
    private let focusSnapEpsilon: Float = 0.0008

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
        if let depthTargetID, !openSet.contains(depthTargetID) { self.depthTargetID = nil }
        finishWindowCoasts(Set(windowCoasts.keys).subtracting(openSet))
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
                let ahead = -SIMD3(gaze.x, gaze.y, gaze.z)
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
                height: levelPoint(around: eye).y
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
        temporaryPlaces = temporaryPlaces.filter { openSet.contains($0.key) }
        overlaps = overlaps.filter { openSet.contains($0.key.first) && openSet.contains($0.key.second) }
        putDown = putDown.filter { openSet.contains($0.key) }
        peekMemory = peekMemory.filter { openSet.contains($0.key) }
        peekScenes = peekScenes.filter { openSet.contains($0.key) }

        rebaseGrab(windows.map(\.agentID).filter { existingByID[$0] == nil })
    }

    /// Lays out the windows around the user's head for a new visit to the Immersive Space: the
    /// first agent straight ahead, the rest fanned to either side in order.
    func arrangeAroundHead(agentIDs: [String], headTransform: simd_float4x4) {
        latestHeadTransform = headTransform
        headStability = HeadStability()
        recenterOrigin(toHeadTransform: headTransform)
        // Nothing still moving from an earlier visit.
        pushCoast = 0
        rowTurns = []
        windowCoasts = [:]
        depthTargetID = nil
        paging = nil
        swing = nil
        windows = []
        drawn = [:]
        pullGive = 0
        temporaryPlaces = [:]
        overlaps = [:]
        layoutEye = localEyePoint(from: headTransform)
        peekMemory = [:]
        peekScenes = [:]
        peekOrder = []
        newlyOpenedAgentIDs = []
        handHold = nil
        hold = nil
        setOpenWindows(agentIDs: agentIDs, headTransform: headTransform, duringVisit: false)
        putDown = Dictionary(uniqueKeysWithValues: agentIDs.map { ($0, .released) })
    }

    /// How big the window is drawn, in points.
    func setSize(_ size: CGSize, for agentID: String) {
        guard let index = index(of: agentID), windows[index].size != size else { return }
        windows[index].size = size
        if windows[index].activity == .resting, windowCoasts[agentID] == nil {
            putDown[agentID] = putDown[agentID] ?? .released
        }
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
        headTransform: simd_float4x4,
        facingFrom drawnCenter: SIMD3<Float>? = nil
    ) {
        guard let index = windows.firstIndex(where: { $0.agentID == agentID }) else { return }
        guard position.x.isFinite, position.y.isFinite, position.z.isFinite else { return }
        windowCoasts[agentID] = nil
        latestHeadTransform = headTransform
        let head = turntableWorldTransform.inverse * headTransform.columns.3
        let placed = Self.clearOfHead(position, head: SIMD3(head.x, head.y, head.z))
        windows[index].localPosition = placed
        Self.aim(&windows[index], at: localEyePoint(from: headTransform), from: placed == position ? drawnCenter : nil)
        windows[index].hasCustomPlacement = true
        savedCustomPlacements[agentID] = placed
        // Put here: drawn here at once, keeping any pop-in under way.
        drawn[agentID, default: DrawnWindow(windows[index])].snapPose(to: windows[index])
        temporaryPlaces[agentID] = nil
        if windows[index].activity == .resting { putDown[agentID] = putDown[agentID] ?? .released }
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
        endHandMoves(committingSpace: false)
        take(index)
        windows[index].activity = .dragging
        return true
    }

    /// The hand takes a window by a bottom corner to resize it. Any other window still held by its
    /// bar or a corner is put down, as for `beginDrag`.
    @discardableResult
    func beginResize(agentID: String) -> Bool {
        guard let index = index(of: agentID) else { return false }
        endHandMoves(committingSpace: false)
        take(index)
        windows[index].activity = .resizing
        return true
    }

    /// The hand takes a window from where it is drawn.
    private func take(_ index: Int) {
        let agentID = windows[index].agentID
        if windowCoasts[agentID] != nil {
            finishWindowCoast(agentID)
            putDown[agentID] = nil
        }
        commitDrawnPose(at: index)
        if isTurntableManipulated { takenByHand.insert(agentID) }
    }

    /// The hand lets go: every window held by its bar or a corner rests on the turntable again,
    /// including one whose own drag ended without telling us.
    struct WindowDragRelease {
        let agentID: String
        let velocity: SIMD3<Float>
    }

    func endHandMoves(committingSpace: Bool = true, release: WindowDragRelease? = nil) {
        if !committingSpace { hold = nil }
        for index in windows.indices where windows[index].activity.isHeldByHand {
            let agentID = windows[index].agentID
            finishDrawnGrip(at: index)
            if committingSpace, windows[index].activity == .dragging, handHold?.agentID == agentID,
               let release, release.agentID == agentID,
               release.velocity.x.isFinite, release.velocity.y.isFinite, release.velocity.z.isFinite,
               simd_length(release.velocity) > Self.coastRestSpeed {
                if hold?.agentID == agentID { hold = nil }
                putDown[agentID] = nil
                windowCoasts[agentID] = release.velocity
            } else {
                takeOpenSpace(agentID)
                putDown[agentID] = putDown[agentID] ?? .released
            }
            windows[index].activity = .resting
        }
        handHold = nil
    }

    /// A long pinch on a window's indicator picks the window up. One window at a time.
    @discardableResult
    func beginCarry(
        agentID: String,
        flagSize: CGSize,
        grabOffset: SIMD3<Float>,
        hand: SIMD3<Float>
    ) -> Bool {
        guard carriedWindow == nil, let index = index(of: agentID) else { return false }
        // Its own place, which a peeking window is not drawn in: a cancelled carry goes back there.
        let original = windows[index].pose
        take(index)
        windows[index].activity = .carried(SpatialWindowCarry(
            flagSize: flagSize,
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

    /// The pinch carrying a window opened: the window finishes at the row distance it was carried to.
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

    /// Moves every carried window toward the hand's target at row distance (or back into its indicator), growing it out of
    /// its flag as it goes, and puts down each one whose growth has settled.
    private func stepCarries(deltaTime: Float) {
        for index in windows.indices {
            guard var carry = windows[index].activity.carry else { continue }
            let agentID = windows[index].agentID
            carry.morph.target = carry.phase == .returning ? 0 : 1
            carry.morph.step(deltaTime: deltaTime)
            let hand = Self.localPoint(carry.hand - carry.grabOffset, in: turntableWorldTransform)
            let target = indicatorCarryTarget(for: windows[index], at: hand)
            let indicator = indicators.worldPose(of: agentID).map {
                Self.localPoint($0.position, in: turntableWorldTransform)
            }
            let position = IndicatorWindowMorph.position(
                carry.morph.progress,
                from: indicator ?? target,
                to: target
            )
            windows[index].activity = .carried(carry)
            moveWindow(agentID: agentID, toLocalPosition: position, headTransform: latestHeadTransform)

            guard carry.morph.isSettled else { continue }
            switch carry.phase {
            case .carrying:
                break
            case .placing:
                takeOpenSpace(agentID)
                putDown[agentID] = putDown[agentID] ?? .released
                windows[index].activity = .resting
                carryOutcomes.append(.placed(agentID: agentID))
            case .returning:
                restore(index, to: carry.original)
                windows[index].activity = .resting
                carryOutcomes.append(.returned(agentID: agentID))
            }
            // It joins a two-fist move under way from where it is.
            rebaseGrab([agentID])
        }
    }

    // MARK: - Turntable Rotation & Shortest-Path Focus

    /// Swings `agentID`'s window to the requested heading by the shortest way round, and
    /// brings the turntable back around the user if they have moved since, every window turning to face
    /// the user's head as it goes. Only the window's own row turns. If that is not the current row it
    /// comes to the level, and the other rows go up or down with it.
    @discardableResult
    func focusWindow(
        agentID: String,
        headTransform: simd_float4x4 = matrix_identity_float4x4,
        centeringAzimuth: Float? = nil
    ) -> Float? {
        guard let target = window(for: agentID) else { return nil }
        latestHeadTransform = headTransform
        // A window just opened is already in front, where the user is looking.
        guard !isPoppingIn(agentID) else { return 0 }
        // The fists have hold of everything.
        guard !isTurntableGrabbed else { return nil }
        let eye = localEyePoint(from: headTransform)
        guard let row = rows().first(where: { $0.agentIDs.contains(agentID) }) else { return nil }

        // The turntable ends centred under the head, so the window's direction from the turntable's
        // center is then its direction from the head. Turning by +yaw takes yaw off an azimuth.
        settlePull()
        layoutEye = SIMD3(0, eye.y, 0)
        let targetAzimuth = centeringAzimuth ?? Self.headForwardAzimuth(from: headTransform)
        let turn = Self.shortestAngleDelta(from: targetAzimuth, to: standingAzimuth(of: target))
        // Rows already on their way somewhere else go on to this one.
        let isRising = paging != nil || (swing?.left.y ?? 0) != 0
        let rise = row == currentRow(eye: eye) && !isRising ? 0 : levelPoint(around: eye).y - row.height
        var next = Swing(
            targetID: agentID, targetAzimuth: targetAzimuth,
            agentIDs: row.agentIDs, left: SIMD2(turn, rise),
            leftVelocity: SIMD2(0, swing?.leftVelocity.y ?? -(paging?.velocity ?? 0)),
            origin: Self.floorPoint(below: headTransform), originVelocity: swing?.originVelocity ?? .zero
        )
        if let swing, swing.agentIDs == row.agentIDs {
            next.leftVelocity.x = swing.leftVelocity.x
        } else if let swing {
            rowTurns.append(RowTurn(agentIDs: swing.agentIDs, velocity: -swing.leftVelocity.x, remaining: swing.left.x))
        }
        pushCoast = 0
        paging = nil
        stopTurning(row.agentIDs)
        takenByHand = []
        swing = next
        // Every window turns to face the head as the swing goes: see `faceLiveEye`.
        return turn
    }

    /// Turns the current row by `deltaYaw` more (from the rotate buttons), on its spring as `step`
    /// runs. The windows turn around the user, wherever they now are.
    func applyManualTurntableDelta(
        _ deltaYaw: Float,
        headTransform: simd_float4x4 = matrix_identity_float4x4
    ) {
        guard deltaYaw.isFinite, abs(deltaYaw) > 0 else { return }
        latestHeadTransform = headTransform
        guard let row = currentRow(eye: localEyePoint(from: headTransform)) else { return }
        settlePull()
        pushCoast = 0
        var turn = RowTurn(agentIDs: row.agentIDs, remaining: deltaYaw)
        if let already = rowTurns.first(where: { $0.remaining != nil && $0.agentIDs == row.agentIDs }) {
            turn.velocity = already.velocity
            turn.remaining = deltaYaw + (already.remaining ?? 0)
        }
        stopTurning(row.agentIDs)
        takenByHand.subtract(row.agentIDs)
        rowTurns.append(turn)
    }

    /// Stops any coast, or turn from the rotate buttons, of these windows where they are.
    func stopTurning(_ agentIDs: Set<String>) {
        for index in rowTurns.indices { rowTurns[index].agentIDs.subtract(agentIDs) }
        rowTurns.removeAll { $0.agentIDs.isEmpty }
    }

    /// Turns each row that is turning on its own by as much as it turns in `deltaTime`: a coast's speed
    /// decays exponentially and it turns by exactly what that covers; a turn from the rotate buttons
    /// springs toward none left. They turn about the user's head where it now is.
    private func stepRowTurns(deltaTime: Float) {
        let k = Self.coastDecelerationPerSecond, decay = exp(-k * deltaTime)
        let pivot = localEyePoint(from: latestHeadTransform)
        for index in rowTurns.indices {
            var row = rowTurns[index]
            let turned: Float
            if var left = row.remaining {
                var leftVelocity = -row.velocity
                LayoutSpring.step(&left, &leftVelocity, toward: 0, omega: max(grabSpringStiffness, 0), deltaTime: deltaTime)
                if abs(left) <= focusSnapEpsilon, abs(leftVelocity) <= focusSnapEpsilon { (left, leftVelocity) = (0, 0) }
                turned = (row.remaining ?? 0) - left
                row.remaining = left
                row.velocity = -leftVelocity
            } else {
                turned = row.velocity * (1 - decay) / k
                row.velocity = Self.stillMoving(row.velocity * decay)
            }
            rowTurns[index] = row
            turn(row.agentIDs, by: turned, about: pivot)
        }
        rowTurns.removeAll { $0.velocity == 0 && ($0.remaining ?? 0) == 0 }
    }

    /// Turns `agentIDs` by `angle` about the vertical line through `pivot`, in turntable space.
    private func turn(_ agentIDs: Set<String>, by angle: Float, about pivot: SIMD3<Float>) {
        moveContents {
            agentIDs.contains($0.agentID) ? Self.turned($0.localPosition, by: angle, about: pivot) : nil
        }
    }

    /// `point` pushed out, or pulled in, `scale` times as far round from the vertical line through
    /// `center`, the middle of the level rows rest at: the turntable zooms as a cylinder, so every window
    /// keeps its height and rows keep the gaps between them. The layout sets the drawn clearance so the
    /// real places keep their proportions.
    nonisolated static func pushed(_ point: SIMD3<Float>, by scale: Float, about center: SIMD3<Float>) -> SIMD3<Float> {
        let offset = point - center
        return center + SIMD3(offset.x * scale, offset.y, offset.z * scale)
    }

    nonisolated static func turned(
        _ point: SIMD3<Float>, by angle: Float, about pivot: SIMD3<Float>, axis: SIMD3<Float> = SIMD3(0, 1, 0)
    ) -> SIMD3<Float> {
        pivot + simd_quatf(angle: angle, axis: axis).act(point - pivot)
    }

    // MARK: - Row Level

    /// Changes the level rows rest at, as its slider in Settings moves. The current row, or the one on
    /// its way to the level, springs to the new one, and the other rows go up or down with it. While the
    /// fists hold everything, it goes there once they let go.
    func setRowLevel(_ level: Float) {
        guard level != rowLevel, level.isFinite else { return }
        let eye = localEyePoint(from: latestHeadTransform), rise = level - rowLevel
        let rows = rows(), current = currentRow(eye: eye)
        rowLevel = level
        guard !isTurntableGrabbed else { return }
        if paging != nil {
            paging?.raiseLevel(by: rise)
        } else if let swing, let row = rows.first(where: { !$0.agentIDs.isDisjoint(with: swing.agentIDs) }) {
            self.swing?.left.y = levelPoint(around: eye).y - row.height
        } else {
            paging = RowPaging(
                rows: rows.map { $0.height - levelPoint(around: eye).y }, velocity: 0, pull: rowPull,
                ending: current.flatMap(rows.firstIndex)
            )
        }
    }

    // MARK: - Two-Fist Grab

    /// Takes hold of the turntable, stopping any coast or settling push where it is: later grab
    /// updates are measured from where everything is now.
    func beginTwoHandGrab(headTransform: simd_float4x4) {
        hold = nil
        // Both hands are fists, so neither is pinching: a window still waiting on a pinch to open
        // is put down where it is.
        for window in windows where window.activity.carry?.phase == .carrying {
            releaseCarry(agentID: window.agentID)
        }
        isTurntableGrabbed = true
        // Taking hold stops every row, whichever is at the level.
        swing = nil
        pushCoast = 0
        rowTurns = []
        paging = nil
        takenByHand = []
        grabSpring = TwoHandGrabSpring()
        latestHeadTransform = headTransform
        settlePutDown()
        layoutEye = localEyePoint(from: headTransform)
        settlePull()
        pullSlack = 0
        let head = headTransform.columns.3
        grabStart = TwoHandGrabStart(
            origin: turntableOrigin,
            head: SIMD3(head.x, head.y, head.z),
            center: levelMiddle,
            windowPositions: Dictionary(uniqueKeysWithValues: windows.map { ($0.agentID, $0.localPosition) }),
            rowLevel: rowLevel,
            turning: rowLookedAt(from: headTransform)?.agentIDs
        )
    }

    /// Where the fists now put the turntable, all since the grab began: the row the user looked at as
    /// the fists closed turned by `rotation` (radians about +Y) about the user, each window's distance from the middle of that level
    /// scaled by `separationScale`, and everything on it raised by `lift` meters. The turntable chases that
    /// on its spring as `step` runs.
    func updateTwoHandGrab(rotation: Float, separationScale: Float, lift: Float = 0, headTransform: simd_float4x4) {
        guard isTurntableGrabbed, rotation.isFinite, lift.isFinite, separationScale.isFinite, separationScale > 0 else { return }
        // Pulled on past where nothing can come nearer, it gives a little and then no more, and the
        // fists push out from there at once.
        let pull = log(separationScale)
        let pullFloor = grabSpring.motion.y + log(max(nearestPull(), 1e-3))
        pullSlack = max(pullSlack, pullFloor - Self.longestOverpull - pull)
        let past = max(pullFloor - pull - pullSlack, 0)
        grabSpring.target = Motion(rotation, pull + pullSlack + past * (1 - Self.overpullGive), lift)
        latestHeadTransform = headTransform
    }

    /// How much farther the fists can pull once nothing can come nearer, and how much of that the
    /// turntable gives, both as natural logarithms of the distance.
    nonisolated static let longestOverpull: Float = 0.3
    nonisolated static let overpullGive: Float = 0.15

    /// Takes the turntable back out, at once, from past where nothing can come nearer: every window's own
    /// place moves out in proportion, and it stands where it stood.
    private func settlePull() {
        pullGive = 0
        let limit = nearestPull()
        guard limit > 1 + 1e-5 else { return }
        let middle = levelMiddle
        moveContents(carryingRowFits: false) { Self.pushed($0.localPosition, by: limit, about: middle) }
    }

    /// The row the fists turn, the same one until they let go. If everything was still being put down
    /// when they closed, it is the one the user looks at once something is.
    private func windowsTurnedByFists() -> Set<String> {
        guard let start = grabStart else { return [] }
        if let turning = start.turning { return turning }
        let turning = rowLookedAt(from: latestHeadTransform)?.agentIDs
        grabStart?.turning = turning
        return turning ?? []
    }

    /// Lets go of the turntable. The row the fists turned keeps turning, and everything pushing, at the speed the
    /// spring was moving, coasting and slowing to a stop, and rows the fists raised or lowered, or whose level
    /// moved meanwhile, go on by at the speed they were until one rests at the level, so it all carries on
    /// from where it was without a jump.
    func endTwoHandGrab() {
        guard isTurntableGrabbed else { return }
        let turning = windowsTurnedByFists()
        let levelMoved = grabStart.map { $0.rowLevel != rowLevel } ?? false
        isTurntableGrabbed = false
        grabStart = nil
        let eye = localEyePoint(from: latestHeadTransform), level = levelPoint(around: eye), speed = grabSpring.velocity
        pushCoast = Self.stillMoving(speed.y)
        if !turning.isEmpty, Self.stillMoving(speed.x) != 0 {
            rowTurns.append(RowTurn(agentIDs: turning, velocity: speed.x))
        }
        // A push coasting on leaves every height, so every row, as it is, and a zoom or a turn alone pages
        // none of them: only a lift, or the level moving while the fists held everything, does, and then
        // one of these ends at the level.
        guard grabSpring.motion.z != 0 || speed.z != 0 || levelMoved else { return }
        paging = RowPaging(rows: rows().map { $0.height - level.y }, velocity: speed.z, pull: rowPull, followsGrab: true)
    }

    /// `velocity`, or zero once it has come to rest.
    private static func stillMoving(_ velocity: Float) -> Float {
        abs(velocity) >= coastRestSpeed && velocity.isFinite ? velocity : 0
    }

    /// Advances the two-fist turntable's spring by `deltaTime` and puts the windows where it is.
    private func stepGrabSpring(deltaTime: Float) {
        // The fists turn one row; the others stay as they are.
        let turning = windowsTurnedByFists()
        guard var start = grabStart else { return }
        // Turn about the vertical line through the head, and carry the whole turntable along
        // with the head as it moves: the turntable is about the user, wherever they go.
        let turnBefore = grabSpring.motion.x
        let pullBefore = grabSpring.motion.y
        grabSpring.targetHeadOffset = Self.floorPoint(below: latestHeadTransform) - SIMD3(start.head.x, 0, start.head.z)
        grabSpring.step(deltaTime: deltaTime, stiffness: max(grabSpringStiffness, 0))
        turntableOrigin = start.origin + grabSpring.headOffset

        let turn = grabSpring.motion.x - turnBefore
        for agentID in turning { start.turned[agentID, default: 0] += turn }
        grabStart = start

        // Measured from the grab, so pulling the windows in to the user and pushing them out again
        // restores their proportions.
        let center = start.center
        moveContents(carryingRowFits: grabSpring.motion.y == pullBefore) { window in
            start.windowPositions[window.agentID].map {
                let turned = Self.turned($0, by: start.turned[window.agentID] ?? 0, about: center)
                return Self.pushed(turned, by: exp(grabSpring.motion.y), about: center) + SIMD3(0, grabSpring.motion.z, 0)
            }
        }
        measurePullGive()
    }

    /// Works out how far past where nothing can come nearer everything is pulled now, and returns the
    /// least multiple of the distances from here at which it is not.
    @discardableResult
    private func measurePullGive() -> Float {
        let limit = nearestPull()
        pullGive = log(max(limit, 1))
        return limit
    }

    private func movesWithTurntable(_ window: SpatialChatWindow) -> Bool {
        window.activity == .resting && !takenByHand.contains(window.agentID)
    }

    /// Carries the rendered pose with an already-smooth turntable movement, keeping any
    /// displacement and velocity of the window's own spring.
    private func moveContents(carryingRowFits: Bool = true, _ place: (SpatialChatWindow) -> SIMD3<Float>?) {
        let moves = windows.indices.compactMap { index -> (Int, SIMD3<Float>)? in
            let window = windows[index]
            guard movesWithTurntable(window), let position = place(window), position != window.localPosition else { return nil }
            return (index, position)
        }
        guard !moves.isEmpty else { return }
        let priorRows = standingRows()
        let before = spread(priorRows)
        for (index, position) in moves { setPlace(index, to: position) }
        let nextRows = standingRows(windows.filter { $0.activity == .resting }, carrying: carryingRowFits ? priorRows : [])
        rememberStandingFits(nextRows)
        let after = spread(nextRows)
        for (agentID, target) in after where !takenByHand.contains(agentID) {
            guard let start = before[agentID], var state = drawn[agentID],
                  start.localPosition != target.localPosition else { continue }
            let angle = Self.shortestAngleDelta(
                from: Self.horizontalAzimuth(of: target.localPosition - levelMiddle),
                to: Self.horizontalAzimuth(of: start.localPosition - levelMiddle)
            )
            let turn = simd_quatf(angle: angle, axis: SIMD3(0, 1, 0))
            state.position = target.localPosition + turn.act(state.position - start.localPosition)
            state.velocity = turn.act(state.velocity)
            state.angles.x += angle
            drawn[agentID] = state
        }
    }

    /// Puts a resting window's own place at `position`.
    func setPlace(_ index: Int, to position: SIMD3<Float>) {
        windows[index].localPosition = position
        let agentID = windows[index].agentID
        if windows[index].hasCustomPlacement, windowCoasts[agentID] == nil { savedCustomPlacements[agentID] = position }
    }

    /// Measures windows whose places were set during a grab, by opening or making room, as if they
    /// had been there since it began, so the grab carries on from where they are without a jump.
    func rebaseGrab(_ agentIDs: some Sequence<String>) {
        guard var start = grabStart else { return }
        for agentID in agentIDs {
            guard let window = window(for: agentID) else { continue }
            let place = window.localPosition - SIMD3(0, grabSpring.motion.z, 0)
            start.windowPositions[agentID] = Self.pushed(place, by: 1 / exp(grabSpring.motion.y), about: start.center)
            start.turned[agentID] = 0
        }
        grabStart = start
    }

    /// One frame of the layout model, from the head last seen.
    func step(deltaTime: Float) {
        step(deltaTime: deltaTime, headTransform: latestHeadTransform)
    }

    /// One frame of the layout model, in order: the turntable, the windows' real places, windows
    /// carried by hand, windows put down and room for windows just opened or held still, how near each row stands, how big
    /// each window is drawn there, the window in the hand, where every window stands for now, and its spring
    /// toward that. Each stage reads only what the ones before it wrote: a window's size goes by its own place,
    /// and what it makes room for by the sizes, never back. Rendering reads `drawnWindow`,
    /// `drawnOrientation`, `drawnScale` and the turntable.
    func step(deltaTime: Float, headTransform: simd_float4x4, isHeadTracked: Bool = true) {
        latestHeadTransform = headTransform
        let clampedDt = min(max(deltaTime, 0), 0.1)
        guard clampedDt > 0 else { return }
        headStability.step(raw: headTransform, isTracked: isHeadTracked, deadZone: headStabilityZone,
                           ramp: headStabilityRamp, deltaTime: clampedDt)
        // Depth stays off through the frame that advances a coast to its final resting pose.
        let allowsDepth = !isDraggingOrCoasting
        stepTurntable(deltaTime: clampedDt)
        stepWindowCoasts(deltaTime: clampedDt)
        faceLiveEye()
        stepCarries(deltaTime: clampedDt)
        settlePutDown()
        let depthTarget = stepViewEffects(deltaTime: clampedDt, allowsDepth: allowsDepth)
        followHand()
        makeRoomForOpenedWindows()
        stepHold(deltaTime: clampedDt)
        updateTemporaryPlaces(depthTarget: depthTarget)
        stepWindowSprings(deltaTime: clampedDt)
    }

    /// True while the fists, a coast, the rotate buttons or a swing to the front move the windows.
    var isTurntableManipulated: Bool {
        isTurntableGrabbed || pushCoast != 0 || pullGive > 0 || !rowTurns.isEmpty || paging != nil || swing != nil
    }

    /// Motion driven by a drag, including the coast and row settling handed off at release.
    /// Button turns, explicit focus, resizing and changes to the resting row level are separate.
    private var isDraggingOrCoasting: Bool {
        windows.contains { $0.activity == .dragging } || !windowCoasts.isEmpty
            || isTurntableGrabbed || pushCoast != 0 || pullGive > 0
            || rowTurns.contains { $0.remaining == nil } || paging?.followsGrab == true
    }

    private func stepTurntable(deltaTime: Float) {
        if grabStart != nil {
            stepGrabSpring(deltaTime: deltaTime)
        }
        guard !isTurntableGrabbed else { return }
        stepRowTurns(deltaTime: deltaTime)
        stepPushCoast(deltaTime: deltaTime)
        stepPaging(deltaTime: deltaTime)
        stepSwing(deltaTime: deltaTime)
        if !isTurntableManipulated { takenByHand = [] }
    }

    /// Springs a swing to the front on toward its end.
    private func stepSwing(deltaTime: Float) {
        guard var swing else { return }
        if let target = windows.first(where: { $0.agentID == swing.targetID && movesWithTurntable($0) }) {
            swing.left.x = Self.shortestAngleDelta(from: swing.targetAzimuth, to: standingAzimuth(of: target))
        }
        let before = swing.left
        LayoutSpring.step(&swing.left, &swing.leftVelocity, toward: .zero, omega: Self.focusSpringStiffness, deltaTime: deltaTime)
        LayoutSpring.step(&turntableOrigin, &swing.originVelocity, toward: swing.origin, omega: Self.focusSpringStiffness, deltaTime: deltaTime)
        // The visible gap can still widen while Depth eases, after the turn is nearly at rest.
        let depthIsSettled = swing.agentIDs.allSatisfy { id in
            guard let state = drawn[id], let depth = state.viewEffects?.y else { return true }
            return state.viewEffectsVelocity.y == 0 && (depth == 0 || depth == 1)
        }
        let isOver = abs(swing.left).max() <= focusSnapEpsilon && abs(swing.leftVelocity).max() <= focusSnapEpsilon
            && simd_distance(swing.origin, turntableOrigin) <= focusSnapEpsilon && simd_length(swing.originVelocity) <= focusSnapEpsilon
            && depthIsSettled
        if isOver {
            swing.left = .zero
            turntableOrigin = swing.origin
        }
        let moved = before - swing.left
        turn(swing.agentIDs, by: moved.x, about: .zero)
        if moved.y != 0 { moveContents { $0.localPosition + SIMD3(0, moved.y, 0) } }
        self.swing = isOver ? nil : swing
    }

    /// Ends a swing to the front, and the rows' way to rest after a two-fist move, at once: every
    /// window's own place goes straight to where it was going, and it is drawn springing there from
    /// where it is. `staying` windows stay where they are in the room.
    func finishMoves(staying: Set<String> = []) {
        guard paging != nil || swing != nil else { return }
        var rise: Float = 0, shift = SIMD3<Float>.zero, turn: Float = 0, turning: Set<String> = []
        // How fast everything moves now, which its springs carry on from, and how fast the row turns.
        var velocity = SIMD3<Float>.zero, turnVelocity: Float = 0
        if var paging {
            velocity.y = paging.velocity
            rise = paging.finish()
        }
        if let swing {
            velocity = swing.originVelocity - SIMD3(0, swing.leftVelocity.y, 0)
            turnVelocity = -swing.leftVelocity.x
            rise = swing.left.y
            shift = swing.origin - turntableOrigin
            (turn, turning) = (swing.left.x, swing.agentIDs)
            turntableOrigin = swing.origin
        }
        (paging, swing) = (nil, nil)
        for index in windows.indices where windows[index].activity == .resting {
            let agentID = windows[index].agentID
            drawn[agentID]?.position -= shift
            if staying.contains(agentID) || takenByHand.contains(agentID) {
                setPlace(index, to: windows[index].localPosition - shift)
            } else {
                let turns = turning.contains(agentID)
                if let state = drawn[agentID] {
                    let round = simd_cross(SIMD3(0, turns ? turnVelocity : 0, 0), state.position)
                    drawn[agentID]?.velocity += velocity + round
                }
                let turned = Self.turned(windows[index].localPosition, by: turns ? turn : 0, about: .zero)
                setPlace(index, to: turned + SIMD3(0, rise, 0))
            }
        }
    }

    /// Lets go of the turntable and puts everything on its way to rest there, as the space closes.
    func comeToRest() {
        endTwoHandGrab()
        finishMoves()
        settlePull()
        if !windowCoasts.isEmpty {
            finishWindowCoasts()
            settlePutDown()
        }
    }

    /// When saving a visit mid-coast, keep the last committed anchor until the ordinary drop settles.
    func placementForSaving(_ window: SpatialChatWindow) -> SpatialChatWindow {
        var placement = window.restingWindow
        if windowCoasts[window.agentID] != nil, let saved = savedCustomPlacements[window.agentID] {
            placement.localPosition = saved
        }
        return placement
    }

    /// Cede kinetic movement to an explicit placement, or stop the moving windows as the space closes.
    func finishWindowCoasts(_ agentIDs: Set<String>? = nil) {
        for agentID in agentIDs ?? Set(windowCoasts.keys) where windowCoasts[agentID] != nil {
            finishWindowCoast(agentID)
        }
    }

    private func finishWindowCoast(_ agentID: String) {
        windowCoasts[agentID] = nil
        guard let index = index(of: agentID) else { return }
        savedCustomPlacements[agentID] = windows[index].localPosition
        putDown[agentID] = .released
    }

    /// Integrate the same velocity damping as a row coast. The pose spring still handles facing,
    /// spread and peek, so their offsets and velocities never contribute to the release.
    private func stepWindowCoasts(deltaTime: Float) {
        guard !windowCoasts.isEmpty else { return }
        let k = Self.coastDecelerationPerSecond
        let decay = exp(-k * deltaTime)
        let head = latestHeadTransform.columns.3
        let eye = SIMD3(head.x, head.y, head.z) - turntableOrigin
        for (agentID, velocity) in windowCoasts {
            guard let index = index(of: agentID) else {
                windowCoasts[agentID] = nil
                continue
            }
            let previous = windows[index].localPosition
            let start = Self.clearOfHead(previous, head: eye)
            let speed = simd_length(velocity)
            let direction = velocity / speed
            let travel = speed * (1 - decay) / k
            let offset = start - eye
            let towardEye = -simd_dot(offset, direction)
            // Find the first point on the existing clearance sphere, even if the frame's full step
            // would have passed through it. The window comes to rest there.
            let outside = max(0, simd_length_squared(offset) - Self.headClearance * Self.headClearance)
            let intersection = towardEye * towardEye - outside
            let contact = towardEye > 0 && intersection > 0 ? outside / (towardEye + sqrt(intersection)) : .infinity
            let position = start + direction * min(travel, contact)
            windows[index].localPosition = position
            drawn[agentID]?.position += position - previous
            rebaseGrab([agentID])
            if contact <= travel || speed * decay <= Self.coastRestSpeed {
                finishWindowCoast(agentID)
            } else {
                windowCoasts[agentID] = velocity * decay
            }
        }
    }

    /// Every resting window faces the viewpoint used by the layout and its effects.
    private func faceLiveEye() {
        let eye = effectEye
        for index in windows.indices where windows[index].activity == .resting {
            Self.aim(&windows[index], at: eye)
        }
    }

    /// Whether the model moved windows' real places itself since last asked, so they need saving.
    func takeLayoutChange() -> Bool {
        defer { layoutChangedByModel = false }
        return layoutChangedByModel
    }

    /// Advances a push or pull coasting on by `deltaTime`: its speed decays exponentially, and the
    /// motion is the exact distance that covers, about the level where the fists had it. Once nothing can
    /// come nearer, a spring stops it and takes it back there.
    private func stepPushCoast(deltaTime: Float) {
        guard pushCoast != 0 || pullGive > 0 else { return }
        let pulled: Float
        if pullGive > 0 {
            var left = -pullGive
            LayoutSpring.step(&left, &pushCoast, toward: 0, omega: RowPaging.settleStiffness, deltaTime: deltaTime)
            if left > -0.0005, abs(pushCoast) < 0.01 || left >= 0 { (left, pushCoast) = (0, 0) }
            pulled = left + pullGive
            pullGive = -left
        } else {
            let k = Self.coastDecelerationPerSecond, decay = exp(-k * deltaTime)
            pulled = pushCoast * (1 - decay) / k
            pushCoast = Self.stillMoving(pushCoast * decay)
        }
        let middle = levelMiddle
        moveContents(carryingRowFits: false) { Self.pushed($0.localPosition, by: exp(pulled), about: middle) }
        if pushCoast < 0, pullGive == 0, measurePullGive() > 1 { pushCoast *= Self.overpullGive }
    }

    /// Moves the rows on by `deltaTime`, on their way to rest with one at the level.
    private func stepPaging(deltaTime: Float) {
        guard let rise = paging?.step(deltaTime: deltaTime) else { return }
        moveContents { $0.localPosition + SIMD3(0, rise, 0) }
        if paging?.isAtRest == true { paging = nil }
    }

    // MARK: - Spotlight HUD Head-Space Offset

    /// Where the head-anchored Spotlight HUD goes for an `offset` it is dragged to or shown at: short
    /// of the user's own head, and with the bottom of its field no lower in view than the bottom of
    /// the safe area, where the bottom indicators sit: `bottomSafeArea` radians below straight ahead
    /// of the head they ride on. `headUp` is that head's up in the HUD's frame, which stays level:
    /// straight up while the head is level, and leaning as the head tilts up or down, which takes
    /// the bottom of the safe area up or down in view with it.
    static func placedSpotlightHUDOffset(
        _ offset: SIMD3<Float>, bottomSafeArea: Float, headUp: SIMD3<Float> = SIMD3(0, 1, 0)
    ) -> SIMD3<Float> {
        var offset = offset
        // A head tilted far enough down has the whole way down inside the safe area.
        if let lowest = HeadSpace.levelElevation(ofViewElevation: -bottomSafeArea, toward: offset, headUp: headUp) {
            offset.y = max(offset.y, hypot(offset.x, offset.z) * tan(lowest) + spotlightFieldHalfHeight)
        }
        return clearOfHead(offset, head: .zero)
    }

    /// Half the height of the HUD's field, in meters.
    private static var spotlightFieldHalfHeight: Float {
        Float(ImmersiveSpotlightHUD.fieldHeight / 2) / ImmersiveSpotlightHUD.pointsPerMeter
    }

    /// The lowest the middle of a field at `offset` may be brought, as far from the head, while its
    /// matches are listed: the elevation from level, in radians, that has its bottom edge on the
    /// bottom of the safe area (`placedSpotlightHUDOffset`). Nil where that takes in the whole way down.
    static func lowestSpotlightHUDElevation(
        at offset: SIMD3<Float>, bottomSafeArea: Float, headUp: SIMD3<Float> = SIMD3(0, 1, 0)
    ) -> Float? {
        HeadSpace.levelElevation(ofViewElevation: -bottomSafeArea, toward: offset, headUp: headUp).map {
            $0 + asin(min(spotlightFieldHalfHeight * cos($0) / simd_length(offset), 1))
        }
    }

    /// Puts the head-anchored Spotlight HUD wherever the user drags it, within
    /// `placedSpotlightHUDOffset` for the bottom of the safe area in effect.
    func setSpotlightHUDOffset(
        _ offset: SIMD3<Float>, bottomSafeArea: Float = ViewSafeArea().bottom, headUp: SIMD3<Float> = SIMD3(0, 1, 0)
    ) {
        guard offset.x.isFinite, offset.y.isFinite, offset.z.isFinite else { return }
        spotlightHUDOffset = Self.placedSpotlightHUDOffset(offset, bottomSafeArea: bottomSafeArea, headUp: headUp)
        isSpotlightHUDPlaced = true
    }

    /// Whether the HUD has been dragged, or put back where it was dragged on an earlier visit.
    private(set) var isSpotlightHUDPlaced = false

    /// Where the HUD is for the bottom of the safe area now in effect: where it was dragged or
    /// restored, kept above that bottom as it changes, or its default spot if it never was.
    func spotlightHUDOffset(bottomSafeArea: Float, headUp: SIMD3<Float> = SIMD3(0, 1, 0)) -> SIMD3<Float> {
        guard isSpotlightHUDPlaced else { return spotlightHUDOffset }
        return Self.placedSpotlightHUDOffset(spotlightHUDOffset, bottomSafeArea: bottomSafeArea, headUp: headUp)
    }

    nonisolated static let spotlightHUDOffsetKey = "immersiveHUDOffset.v1"

    /// Remembers where the HUD was dragged, so the next Immersive visit, even after a relaunch,
    /// puts it there again.
    func saveSpotlightHUDOffset(in defaults: UserDefaults = .standard) {
        let offset = spotlightHUDOffset
        defaults.set([Double(offset.x), Double(offset.y), Double(offset.z)], forKey: Self.spotlightHUDOffsetKey)
    }

    /// Puts the HUD where it was last dragged to, or leaves it at its default if it never was.
    /// The bar sits on General Forward, so only its distance and height are kept: a placement saved
    /// off to one side by an earlier build keeps its horizontal distance and height, straight ahead.
    func restoreSpotlightHUDOffset(from defaults: UserDefaults = .standard) {
        guard let stored = defaults.array(forKey: Self.spotlightHUDOffsetKey) as? [Double], stored.count == 3 else { return }
        let offset = SIMD3(0, Float(stored[1]), -Float(hypot(stored[0], stored[2])))
        guard offset.y.isFinite, offset.z.isFinite else { return }
        // Where it was dropped, however the head was tilted then: `spotlightHUDOffset(bottomSafeArea:headUp:)`
        // keeps it above the bottom of the safe area as that is in view now.
        spotlightHUDOffset = Self.clearOfHead(offset, head: .zero)
        isSpotlightHUDPlaced = true
    }

    // MARK: - World-Space Transforms

    /// The world-space 4x4 transform matrix of `turntableRoot`.
    var turntableWorldTransform: simd_float4x4 {
        var transform = matrix_identity_float4x4
        transform.columns.3 = SIMD4(turntableOrigin, 1)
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
    nonisolated static func aim(_ window: inout SpatialChatWindow, at eye: SIMD3<Float>, from drawnCenter: SIMD3<Float>? = nil) {
        let toEye = eye - (drawnCenter ?? window.localPosition)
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
        let baseLocalAzimuth = Self.headForwardAzimuth(from: headTransform)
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
