import QuartzCore
import RealityKit
import SwiftUI
import simd

/// Active drag baseline captured at the start of a 3D drag gesture.
private enum ActiveSpatialDrag {
    /// Where the hand has the window, and how large, is the layout model's (`HandHold`).
    case chatWindow(agentID: String)
    case chatResize(agentID: String)
    /// The bar's field and the hand where the drag began, in the space the head is tracked in.
    case spotlightHUD(startBar: SIMD3<Float>, startGesturePoint: SIMD3<Float>)
}

/// A pinch that began on a gather surface, before the hand opens or the system cancels it.
private struct GatherWindowPinch {
    enum Phase: Equatable { case pending, dragged, invalidated }

    let entity: Entity
    let agentID: String
    var phase: Phase = .pending
}

/// Recent hand points in scene meters. The window, its attachment and the head can all move
/// independently of these points. Including the release sample lets a pause erase old motion.
@MainActor
private struct WindowDragMotion {
    struct Sample {
        let position: SIMD3<Float>
        let time: TimeInterval
    }

    let entity: Entity
    private var samples: [Sample] = []
    private static let history: TimeInterval = 0.08

    init(entity: Entity) { self.entity = entity }

    mutating func record(_ sample: Sample) {
        if let last = samples.last {
            if sample.time < last.time { return }
            if sample.time == last.time { samples.removeLast() }
        }
        samples.append(sample)
        let cutoff = sample.time - Self.history
        if let first = samples.lastIndex(where: { $0.time <= cutoff }), first > 0 {
            samples.removeFirst(first)
        }
    }

    mutating func release(at sample: Sample) -> SIMD3<Float>? {
        guard let recorded = samples.last, sample.time >= recorded.time else { return nil }
        record(sample)
        guard samples.count > 1, let first = samples.first, let last = samples.last else { return nil }
        let cutoff = last.time - Self.history
        let startTime = max(first.time, cutoff)
        let next = samples[1]
        let fraction = Float((startTime - first.time) / (next.time - first.time))
        let start = first.position + (next.position - first.position) * fraction
        let moved = last.position - start
        guard simd_length(moved) >= GatherGrabSurface.pickUpDistance else { return nil }
        return moved / Float(last.time - startTime)
    }
}

/// One off-screen indicator and the entity that carries it.
@MainActor
private struct IndicatorEntity {
    let entity: Entity
    let model: PeripheralIndicatorModel
}

/// What one chat window's views share during a visit: its size, which its own SwiftUI layout
/// follows, and requests from the reload button under it.
@MainActor
@Observable
private final class ImmersiveChatPanelState {
    var size: CGSize
    var reloadRequests = 0
    var heldResizeCorner: ChatResizeCorner?
    var popover: ImmersiveChatPopover?
    @ObservationIgnored var popoverCardFrame: CGRect = .zero
    /// While a fist gathers the indicators, a pinch drags the window instead of pressing in it.
    var isGathering = false
    /// How far the window has come out of its off-screen indicator when a long pinch picks it up
    /// (`IndicatorWindowMorph`): `1` when it is simply a window.
    var morph: Float = 1
    var morphFlagSize: CGSize = .zero
    @ObservationIgnored var appliedCarryOutline: CGSize?
    /// The way the indicator's point goes, as the window comes out of it and goes back in.
    var morphDirection = SIMD2<Float>(1, 0)

    init(size: CGSize) {
        self.size = size
    }
}

/// Where each window was left in the Immersive Space, kept across visits and launches: its center
/// in the space's own coordinates (the space starts where the user stands) and its size. Chat
/// windows are kept by agent, browser windows by the address they were opened with, and while
/// they are open also by their own key, so two with one address each keep their place.
private enum ImmersiveChatLayoutStore {
    struct Placement {
        var position: SIMD3<Float>
        var size: CGSize
    }

    static let chatKey = "immersiveChatLayout.v1"
    static let browserKey = "immersiveBrowserLayout.v1"
    /// How far round the windows that were open are over one another because the user put them so, by
    /// window (`SpatialTurntableController.savedOverlaps`).
    static let overlapsKey = "immersiveWindowOverlaps.v1"

    private static var defaults: UserDefaults {
        #if DEBUG
        if let suite = UITestGatherDrag.layoutSuite, let isolated = UserDefaults(suiteName: suite) { return isolated }
        #endif
        return .standard
    }

    static func loadOverlaps() -> [String: [String: Float]] {
        let stored = defaults.dictionary(forKey: overlapsKey) as? [String: [String: Double]] ?? [:]
        return stored.mapValues { $0.mapValues { Float($0) } }
    }

    static func saveOverlaps(_ overlaps: [String: [String: Float]]) {
        defaults.set(overlaps.mapValues { $0.mapValues { Double($0) } }, forKey: overlapsKey)
    }

    static func load(_ key: String) -> [String: Placement] {
        let stored = defaults.dictionary(forKey: key) as? [String: [Double]] ?? [:]
        return stored.compactMapValues { v in
            guard v.count == 5 else { return nil }
            return Placement(position: SIMD3(Float(v[0]), Float(v[1]), Float(v[2])), size: CGSize(width: v[3], height: v[4]))
        }
    }

    static func save(_ placements: [String: Placement], as key: String) {
        let stored = placements.mapValues { p in
            [Double(p.position.x), Double(p.position.y), Double(p.position.z), p.size.width, p.size.height]
        }
        defaults.set(stored, forKey: key)
    }
}

/// A popover the message field asked for, with the frame of its button in the window.
private struct ImmersiveChatPopover {
    let id = UUID()
    let content: AnyView
    let source: CGRect
}

/// Collision-only dismissal surface. While the card is open, a near shell catches taps anywhere
/// around the user except through an opening projected from the exact visible card bounds.
private struct ComposerPopoverOutsideTarget: Component {}

@MainActor
private final class ComposerPopoverOutsideSurface {
    let root = Entity()
    private let panels: [Entity] = (0..<9).map { _ in
        let entity = Entity()
        let shape = ShapeResource.generateBox(size: SIMD3(repeating: 1))
        entity.components.set(CollisionComponent(shapes: [shape]))
        entity.components.set(InputTargetComponent(allowedInputTypes: .indirect))
        entity.components.set(ComposerPopoverOutsideTarget())
        return entity
    }

    init() {
        panels.forEach { root.addChild($0) }
    }

    func remove() {
        root.removeFromParent()
    }

    #if DEBUG
    func testOutsideTap(through card: SIMD3<Float>) -> (passed: Bool, diagnostic: String) {
        guard let scene = root.scene else {
            return (false, "outside surface has no scene, parent=\(root.parent != nil)")
        }
        let eye = root.position(relativeTo: nil)
        func surfaceHits(_ point: SIMD3<Float>) -> [Float] {
            scene.raycast(from: eye, to: point, query: .all).filter {
                $0.entity.components.has(ComposerPopoverOutsideTarget.self)
            }.map(\.distance)
        }
        // The projected card center passes through the front aperture. A right-facing ray next
        // to the head crosses the shell even if there is no window or scene object in that direction.
        let outside = root.convert(position: SIMD3(0.9, 0, 0), to: nil)
        let insideHits = surfaceHits(card), outsideHits = surfaceHits(outside)
        let front = root.convert(position: SIMD3(0.25, 0.15, -0.5), to: nil)
        let diagnostic = "eye=\(eye) card=\(card) inside=\(insideHits) outside=\(outsideHits) front=\(surfaceHits(front)) active=\(root.isActive)"
        return (insideHits.isEmpty && !outsideHits.isEmpty, diagnostic)
    }
    #endif

    func place(parent: Entity, panel: Entity, card: CGRect, panelSize: CGSize, eye: SIMD3<Float>) {
        let ppm = ImmersiveSpotlightHUD.pointsPerMeter
        let cardPosition = SIMD3(
            Float(card.midX - panelSize.width / 2) / ppm,
            Float(panelSize.height / 2 - card.midY) / ppm,
            24 / ppm
        )
        let orientation = panel.orientation(relativeTo: nil)
        let delta = orientation.inverse.act(panel.convert(position: cardPosition, to: nil) - eye)
        let depth = -delta.z
        guard depth > 0.08 else { remove(); return }

        // A plane parallel to the card gives an exact rectangular aperture under projection.
        let distance = min(0.35, depth / 2)
        let fraction = distance / depth
        let scale = panel.scale(relativeTo: nil).x
        let center = SIMD2(delta.x, delta.y) * fraction
        let half = SIMD2(Float(card.width), Float(card.height)) / (2 * ppm) * (scale * fraction)
        let lower = center - half, upper = center + half
        let extent = max(0.45, abs(lower.x) + 0.03, abs(upper.x) + 0.03,
                         abs(lower.y) + 0.03, abs(upper.y) + 0.03)

        func plate(_ index: Int, _ x: Float, _ y: Float, _ z: Float, _ width: Float, _ height: Float, _ deep: Float) {
            panels[index].position = SIMD3(x, y, z)
            panels[index].scale = SIMD3(width, height, deep)
        }

        let thickness: Float = 0.004
        let width = 2 * extent
        plate(0, (lower.x - extent) / 2, 0, -distance, lower.x + extent, width, thickness)
        plate(1, (upper.x + extent) / 2, 0, -distance, extent - upper.x, width, thickness)
        plate(2, center.x, (lower.y - extent) / 2, -distance, upper.x - lower.x, lower.y + extent, thickness)
        plate(3, center.x, (upper.y + extent) / 2, -distance, upper.x - lower.x, extent - upper.y, thickness)
        // The five other sides cover rays that don't cross the front plane.
        let middle = (extent - distance) / 2
        let length = extent + distance + thickness
        plate(4, -extent, 0, middle, thickness, width, length)
        plate(5, extent, 0, middle, thickness, width, length)
        plate(6, 0, -extent, middle, width, thickness, length)
        plate(7, 0, extent, middle, width, thickness, length)
        plate(8, 0, 0, extent, width, width, thickness)

        if root.parent == nil { parent.addChild(root) }
        root.setPosition(eye, relativeTo: nil)
        root.setOrientation(orientation, relativeTo: nil)
    }
}

/// Mutable RealityKit scene graph holder kept in `@State` across SwiftUI view updates.
@MainActor
private final class ImmersiveSceneRig {
    /// Follows the head on a spring; the search field HUD rides on it.
    let composerPopoverOutsideSurface = ComposerPopoverOutsideSurface()
    var composerPopoverOwner: String?

    func dismissComposerPopover() {
        if let owner = composerPopoverOwner { chatPanelStates[owner]?.popover = nil }
        composerPopoverOwner = nil
        composerPopoverOutsideSurface.remove()
    }

    /// The Agent Bar's frame: at the tracked head, turned to General Forward and level.
    let hudHead = Entity()
    /// Brings the search field down while the matches above it would leave the top of the view.
    var searchListDrop = SearchListDrop()
    /// Follows the head on its own spring; the off-screen indicators ride on it.
    let indicatorHead = Entity()
    /// The arm list, following the open hand it is beside on a spring.
    let palmPanel = Entity()
    var palmFollower = SpringPoseFollower(stiffness: ImmersiveFollowSpring.palmPanel.defaultStiffness)
    var palmDetector = PalmPanelDetector()
    /// The arm list's own view, scaled down to arm's-length size, where its rows move.
    var palmList = Entity()
    /// Whether the arm list's rows are out, and from which arm.
    let armList = ArmListPresence()
    /// While the rows fly back into the arm, how long until the list is hidden, in seconds.
    var palmHideRemaining: Float?
    /// The turntable root and a container for each chat and browser window on it.
    let windowEntities = TurntableWindowEntities()
    @ObservationIgnored var generalForward = GeneralForward()
    let gapClosers = GapCloserEntities()
    var rowMarkerPress: RowMarkerPress?
    var rowMarkerPinch: SpatialEventCollection.Event.ID?
    #if DEBUG
    var rowMarkerTestTime: TimeInterval?
    #endif
    let crosshair = HeadRayCrosshair()
    var turntableRoot: Entity { windowEntities.root }
    /// Chat and browser windows, by agent ID or browser window key.
    var chatPanelEntities: [String: Entity] { windowEntities.containers }
    /// Windows drawn as coming out of their indicator at the last frame.
    var windowsWithCarryLook: Set<String> = []
    let spotlightContainer = Entity()
    weak var spotlightHandle: ModelEntity?
    var spotlightHandleCollision: CollisionComponent?
    #if DEBUG
    var uiTestScript = UITestLayoutScript()
    var uiTestReport = UITestWindowReport()
    var uiTestArmList = UITestArmList()
    let uiTestControls = UITestControls()
    /// A hand the test carries the Agent Bar with: where it took hold, how far it goes, and how long so far.
    var uiTestBarDrag: (grip: SIMD3<Float>, delta: SIMD3<Float>, elapsed: Float, circle: Bool)?
    #endif
    /// Kept after a window closes, so a chat reopened in the same visit keeps its size.
    var chatPanelStates: [String: ImmersiveChatPanelState] = [:]
    let keyboardBeforeSettings = KeyboardHolder()
    var indicatorEntities: [String: IndicatorEntity] = [:]
    var fisting = FistingGesture()
    /// The hand whose fist held the ring last, and when.
    var lastFist: (side: HandSide, time: TimeInterval)?
    /// The wind the indicators make as the ring forms and lets go.
    var fistingSound = FistingSound()
    /// The rest of the scene fading back, and the white circle round the fist, while it gathers.
    var gatherLook = GatherLook()
    let agentBarVisibility = AgentBarVisibility()
    let gatherRing = GatherRingEntity()
    #if DEBUG
    var uiTestGatherArm = UITestGatherArm()
    #endif
    /// Agent name badges over the windows in view during a gather, by agent ID.
    let gatherBadgeRoot = Entity()
    var gatherBadges: [String: Entity] = [:]
    var gatherBadgeFades = GatherBadgeFades()
    /// Lets each window be dragged from anywhere on it during a gather, by agent ID.
    var gatherGrabSurfaces: [String: GatherGrabSurface] = [:]
    /// How far each window being dragged during a gather has come back from the fade.
    var draggedWindowFades = GatherBadgeFades()
    /// Each badge's drawn size in points, once laid out.
    var gatherBadgeSizes: [String: CGSize] = [:]
    let scalingHeadPreview = WindowScalingHeadPreview()
    var gatherBadgeOffsets = GatherBadgeOffsets()
    #if DEBUG
    var uiTestGather = UITestGather()
    var uiTestClosedPages = UITestClosedPages()
    let uiTestGatherDrag = UITestGatherDrag()
    #endif
    /// Pinches on indicators, telling short from long.
    var pinchHolds: [String: IndicatorPinchHold] = [:]
    /// The latest pinch on each indicator, until it is picked up or let go.
    var pinchLocations: [String: (location: SIMD3<Float>, flagSize: CGSize)] = [:]
    /// Where each pinch on an indicator began in the space, to tell a hand that moves from a still one.
    var pinchStarts: [String: SIMD3<Float>] = [:]
    /// The edge of the Safe Area an indicator on it is dragging, until the pinch opens.
    var safeAreaEdgeDrag: SafeAreaEdgeDrag?
    let safeAreaGuide = SafeAreaGuideEntity()
    /// Indicators kept hidden after their window was carried out of them, `0` hidden to `1` shown.
    var indicatorOpacityOverride: [String: Float] = [:]
    var updateSubscription: EventSubscription?
    var hasArrangedWindows = false
    var activeDrag: ActiveSpatialDrag?
    var gatherWindowPinch: GatherWindowPinch?
    var windowDragMotion: WindowDragMotion?
    /// Saved chat window placements, read when the visit starts and updated as windows settle.
    var chatLayout: [String: ImmersiveChatLayoutStore.Placement] = [:]
    /// Saved browser window placements, by the address each window was opened with.
    var browserLayout: [String: ImmersiveChatLayoutStore.Placement] = [:]
    /// Whether the turntable was turning or swinging a window in front at the last frame.
    var wasTurntableMoving = false

    /// The panels' views hold the workspace's state, which holds this rig: without letting go of
    /// them here, each visit would keep its whole scene alive.
    func tearDown() {
        dismissComposerPopover()
        updateSubscription?.cancel()
        updateSubscription = nil
        for root in [hudHead, indicatorHead, palmPanel, turntableRoot, spotlightContainer, gatherBadgeRoot] {
            for child in Array(root.children) { release(child) }
            root.removeFromParent()
        }
        // Its view holds the workspace, and so this rig, which would keep both alive.
        palmList = Entity()
        windowEntities.removeAll()
        generalForward = GeneralForward()
        gapClosers.clear()
        rowMarkerPress = nil
        rowMarkerPinch = nil
        windowsWithCarryLook = []
        chatPanelStates = [:]
        indicatorEntities = [:]
        fisting.reset()
        lastFist = nil
        fistingSound.reset()
        gatherLook.reset()
        agentBarVisibility.reset()
        spotlightHandle = nil
        spotlightHandleCollision = nil
        gatherBadges = [:]
        gatherBadgeFades.reset()
        gatherGrabSurfaces = [:]
        draggedWindowFades.reset()
        gatherBadgeSizes = [:]
        gatherBadgeOffsets.reset()
        pinchHolds = [:]
        pinchLocations = [:]
        pinchStarts = [:]
        safeAreaEdgeDrag = nil
        indicatorOpacityOverride = [:]
        searchListDrop = SearchListDrop()
        armList.shown = false
        palmHideRemaining = nil
        palmFollower.reset()
        palmDetector.reset()
        activeDrag = nil
        gatherWindowPinch = nil
        windowDragMotion = nil
    }

    /// Takes `entity` out of the scene and lets go of its views. A view's closures can hold its
    /// entity, which would keep both, and any web page the view shows, for good.
    func release(_ entity: Entity) {
        for child in Array(entity.children) { release(child) }
        entity.components.remove(ViewAttachmentComponent.self)
        entity.removeFromParent()
    }
}

/// Official Apple Vision Pro Immersive Space workspace hosting:
/// - A draggable Spotlight HUD that lazily follows the head, staying where dragged relative to it
/// - A 3D turntable of individually placeable chat windows wrapped in animated Metal flame halos
/// - ARKit two-hand fist turntable rotation
/// - An indicator at the edge of view for every chat window outside it
struct ImmersiveWorkspaceView: View {
    let model: VisionAppModel
    let onExitImmersive: () -> Void

    @State private var turntableController = SpatialTurntableController()
    @State private var trackingCoordinator = SpatialTrackingCoordinator()
    @State private var rig = ImmersiveSceneRig()
    /// True while the window bar, corner or search field drag is live; it resets however the drag
    /// ends, including when the system cancels it without `onEnded`.
    @GestureState private var isSpatialDragging = false
    @GestureState private var isRowMarkerPinching = false
    /// From the start of a fist until the indicators it gathers are back at the sides, so the hand
    /// and arm never cover them.
    @State private var hidesHands = false

    private static let chatWindowSize = CGSize(width: 680, height: 760)
    /// A browser window opens at this size.
    private static let browserWindowSize = CGSize(width: 1040, height: 780)
    /// Settings opens at this size.
    private static let settingsWindowSize = CGSize(width: 720, height: 820)
    /// Smallest a chat window can be resized to, still wide enough for the message field.
    private static let minimumChatWindowSize = CGSize(width: 360, height: 420)
    /// The room round a chat window used to decide whether it counts as off-screen.
    private static let chatHaloWidth: CGFloat = 76
    private static let chatCornerRadius: CGFloat = 28
    /// Attachment points in a meter.
    private static let pointsPerMeter: Float = 1360
    /// The HUD's grab handle sits just under its search field.
    private static let spotlightHandleYOffset = -Float(
        ImmersiveSpotlightHUD.fieldHeight / 2 + ImmersiveSpotlightHUD.handleGap / 2
    ) / ImmersiveSpotlightHUD.pointsPerMeter
    /// What a chat window of `size` covers around its center in meters, with its halo and the
    /// window bar under it.
    static func chatPanelExtents(
        for size: CGSize, haloWidth: CGFloat = chatHaloWidth
    ) -> (lower: SIMD2<Float>, upper: SIMD2<Float>) {
        let half = SIMD2(Float(size.width), Float(size.height)) / 2 / pointsPerMeter
        let halo = Float(haloWidth) / pointsPerMeter
        return (SIMD2(-half.x - halo, -half.y - halo - 0.025), SIMD2(half.x + halo, half.y + halo))
    }

    /// The HUD covers its field and exit button.
    private static let spotlightPanelExtents = (
        lower: SIMD2<Float>(
            -Float(ImmersiveSpotlightHUD.width / 2),
            -Float(ImmersiveSpotlightHUD.fieldHeight / 2)
        ) / ImmersiveSpotlightHUD.pointsPerMeter,
        upper: SIMD2<Float>(
            Float(ImmersiveSpotlightHUD.width / 2),
            Float(ImmersiveSpotlightHUD.fieldHeight / 2)
        ) / ImmersiveSpotlightHUD.pointsPerMeter
    )

    var body: some View {
        RealityView { content in
            setupScene(in: content)
        }
        .upperLimbVisibility(hidesHands ? .hidden : .automatic)
        .gesture(spatialDragGesture)
        .simultaneousGesture(rowMarkerGesture)
        .onChange(of: isRowMarkerPinching) { _, pinching in
            if !pinching {
                rig.rowMarkerPinch = nil
                rig.rowMarkerPress = nil
            }
        }
        .simultaneousGesture(
            SpatialTapGesture().targetedToEntity(where: .has(ComposerPopoverOutsideTarget.self)).onEnded { _ in
                rig.dismissComposerPopover()
            }
        )
        .pressedInUITests(as: "Tap outside composer popover") {
            #if DEBUG
            if let owner = rig.composerPopoverOwner, let state = rig.chatPanelStates[owner],
               let panel = rig.chatPanelEntities[owner]?.findEntity(named: "chat-attachment-\(owner)") {
                let frame = state.popoverCardFrame
                let ppm = Self.pointsPerMeter
                let center = panel.convert(position: SIMD3(
                    Float(frame.midX - state.size.width / 2) / ppm,
                    Float(state.size.height / 2 - frame.midY) / ppm, 24 / ppm
                ), to: nil)
                let result = rig.composerPopoverOutsideSurface.testOutsideTap(through: center)
                if result.passed {
                    rig.dismissComposerPopover()
                } else {
                    UITestControls.actions["Outside ray: \(result.diagnostic), frame=\(frame)"] = {}
                }
            }
            #endif
        }
        .pressedInUITests(as: "Close and re-tap first marked gap") {
            if let marker = turntableController.gapClosers().first {
                turntableController.closeGap(marker.pair)
                // The original marker is still drawn until the next frame.
                turntableController.closeGap(marker.pair)
            }
        }
        .pressedInUITests(as: "Begin row marker press") {
            #if DEBUG
            if let marker = rig.gapClosers.visibleID {
                rig.rowMarkerTestTime = 0
                rig.rowMarkerPress = RowMarkerPress(marker: marker, began: rowMarkerTime)
            }
            #endif
        }
        .pressedInUITests(as: "Grow row marker hold") {
            #if DEBUG
            rig.rowMarkerTestTime = (RowMarkerPress.growthDelay + IndicatorPinchHold.holdDuration) / 2
            #endif
        }
        .pressedInUITests(as: "Complete row marker hold") {
            #if DEBUG
            rig.rowMarkerTestTime = IndicatorPinchHold.holdDuration
            #endif
        }
        .pressedInUITests(as: "Release row marker press") {
            #if DEBUG
            releaseRowMarkerPress()
            rig.rowMarkerPress = nil
            rig.rowMarkerTestTime = nil
            #endif
        }
        .onChange(of: isSpatialDragging) { _, dragging in
            if !dragging { finishSpatialDrag(committingSpace: false) }
        }
        .onAppear {
            model.isImmersiveActive = true
            trackingCoordinator.onTwoHandGrab = { event in
                handleTwoHandGrab(event)
            }
            trackingCoordinator.start()
        }
        .onDisappear {
            turntableController.comeToRest()
            saveChatLayout()
            trackingCoordinator.stop()
            rig.scalingHeadPreview.update(angles: nil)
            trackingCoordinator.onTwoHandGrab = nil
            turntableController.windows = []
            turntableController.indicators.reset()
            hidesHands = false
            RoomGrab.shared.letGoOfAll()
            model.playground.releaseRoomHandles()
            model.playground.root.removeFromParent()
            model.windowSharing.leaveSpace()
            rig.tearDown()
        }
        .onChange(of: model.openWindowKeys) { _, newIDs in
            guard rig.hasArrangedWindows else { return }
            turntableController.syncOpenWindows(
                agentIDs: newIDs,
                headTransform: trackingCoordinator.headTransform
            )
            syncChatPanelEntities()
            // A window just opened keeps the place it was given.
            saveChatLayout()
        }
        .onChange(of: model.pendingFocusAgentID) { _, _ in
            consumePendingFocusIfNeeded()
        }
        .onChange(of: model.isSettingsFloating) { _, isOpen in
            if isOpen {
                rig.keyboardBeforeSettings.remember()
            } else if model.isImmersiveActive {
                // Settings also closes as the visit ends, when every field here lets go for good.
                rig.keyboardBeforeSettings.giveBack()
            }
        }
        // A window catching fire whumps from where it is in the room.
        .onChange(of: model.openChatFlameStates) { old, new in
            FlameWhoosh.soundIgnitions(from: old, to: new, windows: rig.chatPanelEntities)
        }
    }

    // MARK: - Scene Assembly

    private func setupScene(in realityContent: RealityViewContent) {
        #if DEBUG
        UITestZoomKeys.indicatorTaps = [:]
        // Turns round the user while a UI test turns the head.
        let content = UITestHeadTurn.Room(content: realityContent)
        #else
        let content = realityContent
        #endif
        content.add(rig.turntableRoot)

        // Hidden until the head is found, so nothing shows at the floor first.
        for (entity, name) in [(rig.hudHead, "hud-head"), (rig.indicatorHead, "indicator-head")] {
            entity.name = name
            entity.isEnabled = false
            content.add(entity)
        }
        rig.indicatorHead.addChild(rig.gatherRing.entity)
        rig.indicatorHead.addChild(rig.safeAreaGuide.entity)
        rig.gatherBadgeRoot.name = "gather-badges"
        content.add(rig.gatherBadgeRoot)

        rig.palmPanel.name = "palm-panel"
        let palmList = rig.palmList
        palmList.name = "palm-list"
        palmList.scale = SIMD3(repeating: PalmPanelDetector.panelScale)
        palmList.components.set(
            ViewAttachmentComponent(
                rootView: ImmersivePalmPanel(
                    model: model,
                    presence: rig.armList,
                    onRecenterAgentBar: recenterAgentBar,
                    onOpenAgent: { agent in
                        handleSpotlightSelect(agent)
                    },
                    // Not the entity itself: its view holds this, and would keep both for good.
                    onItemMotion: { [weak palmList] motion in
                        guard let palmList else { return }
                        ListItemMotionSound.itemMotionStarted(motion.event(list: .armRecents, entity: palmList))
                    }
                )
                .frame(width: ImmersivePalmPanel.flightWidth, height: ImmersivePalmPanel.borderRoom)
            )
        )
        rig.palmPanel.addChild(palmList)
        content.add(rig.palmPanel)
        content.add(model.playground.root)
        content.add(model.windowSharing.spaceRoot)

        // Spotlight HUD riding on the spring-following head (stays at relative dragged offset; ignores turntable rotation).
        rig.spotlightContainer.name = "spotlight-hud-container"

        let spotlightPanel = Entity()
        spotlightPanel.name = "spotlight-hud-panel"
        spotlightPanel.components.set(
            ViewAttachmentComponent(
                rootView: ImmersiveSpotlightHUD(
                    model: model,
                    trackingCoordinator: trackingCoordinator,
                    onOpenAgent: { agent in
                        handleSpotlightSelect(agent)
                    },
                    onExitImmersive: onExitImmersive,
                    onOpenSettings: { [model] in model.openSettings() },
                    onTileRow: { tileRow() },
                    onRotateTurntableStep: { rotateTurntable(by: $0) },
                    onItemMotion: { [weak spotlightPanel] motion in
                        guard let spotlightPanel else { return }
                        ListItemMotionSound.itemMotionStarted(motion.event(list: .immersiveSearch, entity: spotlightPanel))
                    },
                    onListReach: { reach in
                        rig.searchListDrop.listReach = Float(reach) / ImmersiveSpotlightHUD.pointsPerMeter
                    },
                    visibility: rig.agentBarVisibility,
                    onCirclePinch: { hand, grip, ended in
                        // The gesture's space stays fixed while the attachment follows the pinch.
                        func trackedPoint(_ point: Point3D) -> SIMD3<Float> {
                            let local = realityContent.convert(point, from: .immersiveSpace, to: rig.hudHead)
                            let tracked = rig.hudHead.transform.matrix * SIMD4(local, 1)
                            return SIMD3(tracked.x, tracked.y, tracked.z)
                        }
                        return handleAgentBarCirclePinch(hand: trackedPoint(hand), grip: trackedPoint(grip), ended: ended)
                    },
                    onCircleDragCancelled: {
                        if case .spotlightHUD = rig.activeDrag { finishSpatialDrag(committingSpace: false) }
                    }
                )
            )
        )
        rig.spotlightContainer.addChild(spotlightPanel)

        let spotlightHandle = makeGrabHandleEntity(
            name: "spotlight-grab-handle",
            width: 0.1,
            role: .spotlightHUD
        )
        spotlightHandle.position = SIMD3<Float>(0, Self.spotlightHandleYOffset, 0.008)
        rig.spotlightHandle = spotlightHandle
        rig.spotlightHandleCollision = spotlightHandle.components[CollisionComponent.self]
        spotlightHandle.components.remove(CollisionComponent.self)
        dim(spotlightHandle, to: 0)
        rig.spotlightContainer.addChild(spotlightHandle)
        rig.hudHead.addChild(rig.spotlightContainer)

        rig.turntableRoot.addChild(rig.gapClosers.root)
        rig.turntableRoot.addChild(rig.crosshair.root)
        applySceneTransforms()

        rig.chatLayout = ImmersiveChatLayoutStore.load(ImmersiveChatLayoutStore.chatKey)
        rig.browserLayout = ImmersiveChatLayoutStore.load(ImmersiveChatLayoutStore.browserKey)
        turntableController.restoreSpotlightHUDOffset()

        rig.updateSubscription?.cancel()
        rig.updateSubscription = content.subscribe(to: SceneEvents.Update.self) { event in
            handleFrameUpdate(deltaTime: Float(event.deltaTime))
        }
    }

    // MARK: - Frame Update Loop

    private func handleFrameUpdate(deltaTime: Float) {
        #if DEBUG
        if rig.hasArrangedWindows {
            trackingCoordinator.uiTestHeadTurn.step(deltaTime: deltaTime)
            rig.uiTestArmList.step(deltaTime: deltaTime, tracking: trackingCoordinator, on: rig.gatherBadgeRoot)
            rig.uiTestGatherDrag.holdHands(tracking: trackingCoordinator)
            rig.uiTestScript.step(deltaTime: deltaTime, model: model, turntable: turntableController, tracking: trackingCoordinator)
            rig.uiTestReport.step(
                deltaTime: deltaTime, turntable: turntableController, head: trackingCoordinator.headTransform,
                bar: rig.hudHead.isEnabled ? agentBarWorldPosition : nil, barBottom: agentBarFieldBottom,
                indicators: rig.indicatorEntities.mapValues(\.model),
                settings: rig.chatPanelEntities[VisionAppModel.settingsWindowKey], visibleMarker: rig.gapClosers.visibleID,
                scalingHeadPreview: rig.scalingHeadPreview, crosshair: rig.crosshair.testReport,
                generalForward: generalForwardYaw, windowEntities: rig.windowEntities
            ) {
                rig.chatPanelStates[$0]?.size ?? .zero
            }
            if var drag = rig.uiTestBarDrag {
                // The same carry a real hand makes, over several frames.
                let carry: Float = 0.6
                drag.elapsed = min(drag.elapsed + deltaTime, carry)
                let hand = drag.grip + drag.delta * (drag.elapsed / carry)
                let ended = drag.elapsed >= carry
                if drag.circle {
                    _ = handleAgentBarCirclePinch(hand: hand, grip: drag.grip, ended: ended)
                } else {
                    moveAgentBar(hand: hand, grip: drag.grip)
                    if ended { finishSpatialDrag() }
                }
                rig.uiTestBarDrag = ended ? nil : drag
            }
            rig.uiTestControls.step(deltaTime: deltaTime, windows: {
                let head = HeadSpace.leveled(trackingCoordinator.headTransform).inverse
                return rig.chatPanelEntities.mapValues { window in
                    let place = head * window.transformMatrix(relativeTo: nil)
                    return [place.columns.3, place.columns.2].flatMap { [$0.x, $0.y, $0.z] }
                }
            }, tracking: trackingCoordinator, resize: { resizeChatWindow($0.window, to: CGSize(width: $0.width, height: $0.height)) }, place: { placement in
                guard turntableController.window(for: placement.window) != nil else { return false }
                let head = trackingCoordinator.headTransform
                let world = HeadSpace.leveled(head) * SIMD4(placement.x, placement.y, placement.z, 1)
                let local = turntableController.turntableWorldTransform.inverse * world
                turntableController.moveWindow(agentID: placement.window,
                                               toLocalPosition: SIMD3(local.x, local.y, local.z), headTransform: head)
                return true
            }, raiseArm: { side in
                rig.uiTestArmList.holdPalm(side)
            }, dragBar: { delta, circle in
                guard delta.count == 3, rig.uiTestBarDrag == nil, rig.activeDrag == nil,
                      circle ? !rig.agentBarVisibility.isSuppressed : rig.agentBarVisibility.controlsAreInteractive
                else { return false }
                let grip = agentBarWorldPosition
                // The hand takes hold where the bar is drawn, then carries it over the next frames.
                if !circle { moveAgentBar(hand: grip, grip: grip) }
                rig.uiTestBarDrag = (grip, SIMD3(delta[0], delta[1], delta[2]), 0, circle)
                return true
            })
        }
        #endif
        turntableController.setRowLevel(ImmersiveRowSetting.height.value())
        turntableController.rowPull = ImmersiveRowSetting.force.value()
        turntableController.holdTime = ImmersiveRowSetting.hold.value()
        trackingCoordinator.isDraggingIndividualWindow = turntableController.isHoldingWindowByHand || RoomGrab.shared.isHolding
            || model.playground.isHoldingContent
        trackingCoordinator.pollFrame(atTimestamp: CACurrentMediaTime())
        rig.generalForward.requiredDwell = Float(ForwardHysteresisSetting.seconds())
        // While a hand holds the Agent Bar, its direction is Forward; nothing else may move it.
        if case .spotlightHUD = rig.activeDrag {} else {
            rig.generalForward.step(rawYaw: rawTrackedYaw, seconds: deltaTime)
        }

        if !rig.hasArrangedWindows {
            // Wait for the head, so the windows open around where the user is and is looking.
            guard trackingCoordinator.hasHeadPose else { return }
            arrangeWindowsOnEntry()
        }
        followHead(deltaTime: deltaTime)
        updatePalmPanel(deltaTime: deltaTime)
        turntableController.grabSpringStiffness = ImmersiveFollowSpring.turntable.stiffness()
        turntableController.edgeScaling = .current()
        turntableController.depthEnabled = DepthSetting.isEnabled()
        turntableController.depthTargetDistance = DepthSetting.targetCentimeters() / 100
        turntableController.headStabilityZone = Float(HeadStabilitySetting.deadZone.degrees()) * (.pi / 180)
        turntableController.headStabilityRamp = Float(HeadStabilitySetting.smoothRamp.degrees()) * (.pi / 180)
        for window in turntableController.windows {
            if let size = rig.chatPanelStates[window.agentID]?.size {
                turntableController.setSize(size, for: window.agentID)
            }
        }
        turntableController.step(deltaTime: deltaTime, headTransform: trackingCoordinator.headTransform,
                                 isHeadTracked: trackingCoordinator.isHeadTracked)
        updateScalingHeadPreview()
        if turntableController.takeLayoutChange() { saveChatLayout() }
        resizeToHand()
        finishCarries()
        applySceneTransforms(deltaTime: deltaTime)
        updateComposerPopoverOutsideSurface()
        updatePeripheralIndicators(deltaTime: deltaTime)
        updateIndicatorPinches()
        model.windowSharing.step { key in rig.chatPanelEntities[key]?.findEntity(named: "chat-attachment-\(key)") }
        model.playground.step(head: trackingCoordinator.headTransform, sample: sampleSceneSource,
                              windowActivity: model.sceneWindowActivitySnapshot)

        let turntableMoving = turntableController.isTurntableManipulated
        if rig.wasTurntableMoving && !turntableMoving { saveChatLayout() }
        rig.wasTurntableMoving = turntableMoving
    }

    private var rawTrackedYaw: Float? {
        let heading = trackingCoordinator.headTransform.columns.2
        guard trackingCoordinator.isHeadTracked,
              hypot(heading.x, heading.z) > sin(SpatialTurntableController.overheadAngle) else { return nil }
        return atan2(-heading.x, heading.z)
    }

    private var generalForwardYaw: Float? { rig.generalForward.yaw }

    private func recenterAgentBar() {
        guard let yaw = rawTrackedYaw else { return }
        rig.generalForward.reset(to: yaw)
    }

    private func tileRow(windowInRow: String? = nil) {
        turntableController.tileRow(
            headTransform: trackingCoordinator.headTransform, windowInRow: windowInRow, centeringAzimuth: generalForwardYaw
        )
    }

    /// The Agent Bar's frame, in the space the head is tracked in: at the latest tracked head
    /// position, turned to General Forward's displayed yaw and level, so the bar keeps its saved
    /// distance and height on Forward as the user moves, and turns only as Forward does.
    private var agentBarFrame: simd_float4x4 {
        let head = trackingCoordinator.headTransform
        let fallback = atan2(-head.columns.2.x, head.columns.2.z)
        var frame = simd_float4x4(simd_quatf(angle: -(generalForwardYaw ?? fallback), axis: SIMD3(0, 1, 0)))
        frame.columns.3 = head.columns.3
        return frame
    }

    /// Where the bar's field is drawn, in the space the head is tracked in.
    private var agentBarWorldPosition: SIMD3<Float> {
        let point = rig.hudHead.transform.matrix * SIMD4(shownSpotlightHUDOffset, 1)
        return SIMD3(point.x, point.y, point.z)
    }

    #if DEBUG
    /// For UI tests: the middle of the bottom edge of the bar's field as drawn, in the space the head
    /// is tracked in, then its elevation from the head in degrees, from level and then from straight
    /// ahead of the head the flags are drawn on, while the bar is shown.
    private var agentBarFieldBottom: [Float]? {
        guard rig.hudHead.isEnabled else { return nil }
        let half = Float(ImmersiveSpotlightHUD.fieldHeight / 2) / ImmersiveSpotlightHUD.pointsPerMeter
        let local = rig.spotlightContainer.transform.matrix * SIMD4(0, -half, 0, 1)
        let tracked = rig.hudHead.transform.matrix * local
        let seen = rig.indicatorHead.transform.matrix.inverse * tracked
        return [tracked.x, tracked.y, tracked.z, atan2(local.y, hypot(local.x, local.z)) * 180 / .pi,
                HeadSpace.angles(of: SIMD3(seen.x, seen.y, seen.z)).y * 180 / .pi]
    }
    #endif

    private func updateComposerPopoverOutsideSurface() {
        guard let owner = rig.composerPopoverOwner else { return }
        guard let state = rig.chatPanelStates[owner], state.popover != nil,
              let attachment = rig.chatPanelEntities[owner]?.findEntity(named: "chat-attachment-\(owner)") else {
            rig.dismissComposerPopover()
            return
        }
        guard trackingCoordinator.hasHeadPose, !state.popoverCardFrame.isEmpty else { return }
        let eye = SpatialTurntableController.eyePoint(from: trackingCoordinator.headTransform)
        rig.composerPopoverOutsideSurface.place(
            parent: rig.hudHead, panel: attachment, card: state.popoverCardFrame, panelSize: state.size, eye: eye
        )
    }

    private func updateScalingHeadPreview() {
        guard trackingCoordinator.isHeadTracked,
              let settings = turntableController.window(for: VisionAppModel.settingsWindowKey) else {
            rig.scalingHeadPreview.update(angles: nil)
            return
        }
        let head = trackingCoordinator.headTransform
        // The fitted or depth-shifted drawing would move the target as the person looks away.
        let center = turntableController.worldPosition(for: settings.restingWindow)
        let eye = SpatialTurntableController.eyePoint(from: head)
        rig.scalingHeadPreview.update(angles: EdgeScaling.angles(ofWindowAt: center, from: eye, head: head))
    }

    private func sampleSceneSource(_ source: SceneSource) -> Any {
        func vector(_ v: SIMD3<Float>) -> [Float] { [v.x, v.y, v.z] }
        func quaternion(_ q: SIMD4<Float>) -> [Float] { [q.x, q.y, q.z, q.w] }
        func hand(_ sample: HandJointSample?) -> Any {
            guard let sample else { return NSNull() }
            return [
                "anchorRotation": quaternion(sample.anchorRotation),
                "jointsM": [
                    "wrist": vector(sample.wrist), "palmCenter": vector(sample.palmCenter),
                    "indexKnuckle": vector(sample.indexKnuckle), "indexTip": vector(sample.indexTip),
                    "middleKnuckle": vector(sample.middleKnuckle), "middleTip": vector(sample.middleTip),
                    "ringKnuckle": vector(sample.ringKnuckle), "ringTip": vector(sample.ringTip),
                    "littleKnuckle": vector(sample.littleKnuckle), "littleTip": vector(sample.littleTip),
                ],
            ] as [String: Any]
        }
        switch source {
        case .windows:
            return rig.chatPanelEntities.keys.sorted().compactMap { id -> [String: Any]? in
                guard let entity = rig.chatPanelEntities[id], entity.parent != nil,
                      let state = rig.chatPanelStates[id] else { return nil }
                let size = state.appliedCarryOutline ?? state.size
                let scale = entity.scale(relativeTo: nil)
                return [
                    "id": id,
                    "centerM": vector(entity.position(relativeTo: nil)),
                    "rotation": quaternion(entity.orientation(relativeTo: nil).vector),
                    "sizeM": [Float(size.width) * scale.x / Self.pointsPerMeter,
                              Float(size.height) * scale.y / Self.pointsPerMeter],
                ]
            }
        case .rows:
            let order = turntableController.windows.map { window in
                (id: window.agentID, azimuth: SpatialTurntableController.horizontalAzimuth(
                    of: window.localPosition - turntableController.levelMiddle
                ))
            }.sorted { ($0.azimuth, $0.id) < ($1.azimuth, $1.id) }
            return turntableController.rows().map { row in
                [
                    "windowIDs": order.filter { row.agentIDs.contains($0.id) }.map { $0.id },
                    "heightM": row.height + turntableController.turntableOrigin.y,
                ] as [String: Any]
            }
        case .turntable:
            return [
                "originM": vector(rig.turntableRoot.position(relativeTo: nil)),
                "moving": turntableController.isTurntableManipulated,
            ] as [String: Any]
        case .indicators:
            return rig.indicatorEntities.keys.sorted().compactMap { id -> [String: Any]? in
                guard let indicator = rig.indicatorEntities[id], indicator.entity.parent != nil,
                      indicator.model.outline != nil,
                      (indicator.entity.components[OpacityComponent.self]?.opacity ?? 1) > 0 else { return nil }
                return ["windowID": id, "positionM": vector(indicator.entity.position(relativeTo: nil))]
            }
        case .head:
            guard trackingCoordinator.hasHeadPose else { return NSNull() }
            let transform = trackingCoordinator.headTransform
            let position = transform.columns.3
            return [
                "positionM": [position.x, position.y, position.z],
                "rotation": quaternion(simd_quatf(transform).vector),
                "tracked": trackingCoordinator.isHeadTracked,
            ] as [String: Any]
        case .hands:
            let hands = trackingCoordinator.sceneHands
            return [
                "left": hand(hands.left),
                "right": hand(hands.right),
                "twoHandGrabEngaged": trackingCoordinator.isTwoHandFistEngaged,
                "armListHand": rig.palmDetector.shownHand.map { $0.rawValue as Any } ?? NSNull(),
            ]
        }
    }

    private func handleTwoHandGrab(_ event: TwoHandGrabEvent) {
        let head = trackingCoordinator.headTransform
        switch event {
        case .began:
            // A grab already held while the space opens would undo the first layout.
            guard rig.hasArrangedWindows else { return }
            // Let a fist take over before the controller puts down windows still in hand.
            for (agentID, hold) in rig.pinchHolds {
                if case .hand = hold.source { cancelIndicatorPinch(hold, agentID: agentID) }
            }
            turntableController.beginTwoHandGrab(headTransform: head)
        case .changed(let rotation, let separationScale, let lift):
            turntableController.updateTwoHandGrab(
                rotation: rotation,
                separationScale: separationScale,
                lift: lift,
                headTransform: head
            )
        case .ended:
            // The turntable turns on at its spring's speed, which follows the fists' own.
            turntableController.endTwoHandGrab()
        }
    }

    /// Puts the Agent Bar's frame on General Forward at the tracked head, with no lag of its own.
    private func followHead(deltaTime: Float) {
        guard trackingCoordinator.hasHeadPose else { return }
        rig.hudHead.transform = Transform(matrix: agentBarFrame)
        rig.hudHead.isEnabled = true
        rig.indicatorHead.isEnabled = true
        stepSearchListDrop(deltaTime: deltaTime)
        let offset = shownSpotlightHUDOffset
        rig.spotlightContainer.orientation = HeadSpace.levelOrientationFacingHead(
            from: offset, in: rig.hudHead.transform.matrix
        )
    }

    /// Where the search field is drawn: where it was dragged, kept above the bottom of the safe area
    /// in effect as that is in view, even as it changes or the head tilts, or its default spot; or
    /// lower while its matches need it, though they never bring it down past that bottom.
    private var shownSpotlightHUDOffset: SIMD3<Float> {
        let placed = placedSpotlightHUDOffset
        return rig.searchListDrop.place(placed, noLowerThan: SpatialTurntableController.lowestSpotlightHUDElevation(
            at: placed, bottomSafeArea: activeSafeArea.bottom, headUp: safeAreaHeadUp
        ))
    }

    private var placedSpotlightHUDOffset: SIMD3<Float> {
        turntableController.spotlightHUDOffset(bottomSafeArea: activeSafeArea.bottom, headUp: safeAreaHeadUp)
    }

    /// The up of the head the safe area is laid out round, the one the flags ride on, in the Agent
    /// Bar's frame. The bar's frame stays level while that head tilts up and down with the user's, so
    /// the bottom of the safe area goes down in the bar's frame as the user looks down, and up as they
    /// look up.
    private var safeAreaHeadUp: SIMD3<Float> {
        let head = turntableController.indicators.follower.transform ?? HeadSpace.leveled(trackingCoordinator.headTransform)
        let up = agentBarFrame.inverse * head.columns.1
        return SIMD3(up.x, up.y, up.z)
    }

    /// The safe area as set in Settings, or with an edge where the hand has it while one is dragged,
    /// until the pinch opens and it is saved.
    private var activeSafeArea: ViewSafeArea {
        rig.safeAreaEdgeDrag.map { $0.applied(to: ViewSafeArea()) } ?? ViewSafeArea()
    }

    private func stepSearchListDrop(deltaTime: Float) {
        // A hand holding the field puts it where it likes; the field comes down once let go.
        if case .spotlightHUD = rig.activeDrag { return }
        rig.searchListDrop.step(
            from: placedSpotlightHUDOffset,
            headUp: safeAreaHeadUp,
            stiffness: ImmersiveFollowSpring.hud.defaultStiffness,
            deltaTime: deltaTime
        )
    }

    /// Shows the arm list beside a hand held open with its palm toward the face, following the
    /// hand's position and orientation on a spring, and hides it when the palm turns away. Its
    /// rows fly out from the arm as it shows, and back into the arm before it hides.
    private func updatePalmPanel(deltaTime: Float) {
        let head = trackingCoordinator.headTransform
        let headPosition = SIMD3(head.columns.3.x, head.columns.3.y, head.columns.3.z)
        let left = trackingCoordinator.latestLeftHand, right = trackingCoordinator.latestRightHand
        guard trackingCoordinator.hasHeadPose,
              let shown = rig.palmDetector.update(left: left, right: right, headPosition: headPosition) else {
            if rig.armList.shown {
                rig.armList.shown = false
                rig.palmHideRemaining = Float(ImmersivePalmPanel.flightTime)
            }
            guard let remaining = rig.palmHideRemaining else { return }
            let side = rig.armList.side
            if remaining <= deltaTime {
                rig.palmHideRemaining = nil
                // Leave the attachment active. The next show takes its first pose at rest.
                rig.palmFollower.reset()
            } else {
                rig.palmHideRemaining = remaining - deltaTime
                if let hand = side == .left ? left : right,
                   let target = PalmPanelDetector.trackedPanelTransform(beside: hand, side: side) {
                    followPalmPanel(toward: target, deltaTime: deltaTime)
                }
            }
            return
        }
        let target = PalmPanelDetector.panelTransform(beside: shown.hand, side: shown.side, headPosition: headPosition)
        if rig.armList.side != shown.side {
            // A hand change starts beside the new hand. On the same hand the follower keeps its
            // pose through a fly-back, or starts at the target after it has reset.
            rig.palmFollower.snap(to: target)
        }
        followPalmPanel(toward: target, deltaTime: deltaTime)
        rig.palmHideRemaining = nil
        showArmList(beside: shown.side)
    }

    private func followPalmPanel(toward target: simd_float4x4, deltaTime: Float) {
        rig.palmFollower.stiffness = ImmersiveFollowSpring.palmPanel.stiffness()
        rig.palmPanel.transform = Transform(matrix: rig.palmFollower.step(toward: target, deltaTime: deltaTime))
    }

    /// Flies the arm list's rows out from the arm. On another arm than last time, the hidden rows
    /// move to that arm's side first, and fly out from it on the next frame.
    private func showArmList(beside side: HandSide) {
        if rig.armList.side != side {
            rig.armList.shown = false
            rig.armList.side = side
        } else {
            rig.armList.shown = true
        }
    }

    private func rotateTurntable(by deltaYaw: Float) {
        turntableController.applyManualTurntableDelta(
            deltaYaw,
            headTransform: trackingCoordinator.headTransform
        )
    }

    private func arrangeWindowsOnEntry() {
        turntableController.arrangeAroundHead(
            agentIDs: model.openWindowKeysByRecentUse,
            headTransform: trackingCoordinator.headTransform
        )
        // The most recently used chat is already in front.
        model.pendingFocusAgentID = nil
        rig.hasArrangedWindows = true
        syncChatPanelEntities()
        turntableController.restoreOverlaps(ImmersiveChatLayoutStore.loadOverlaps())
        // Windows that had no saved place keep the one they were just given.
        saveChatLayout()
    }

    private func applySceneTransforms(deltaTime: Float = 0) {
        rig.windowEntities.apply(turntableController)
        let marker = turntableController.headDirectedRowMarker(retaining: rig.gapClosers.visibleID)
        let time = rowMarkerTime
        if let action = rig.rowMarkerPress?.advance(at: time, matching: marker?.id) {
            performRowMarkerAction(action, popping: true)
        }
        rig.gapClosers.present(marker, eye: turntableController.headRay.eye,
                               peeks: turntableController.gapMarkerPeeks(),
                               growth: rig.rowMarkerPress?.growth(at: time), deltaTime: deltaTime)
        rig.crosshair.update(enabled: UserDefaults.standard.bool(forKey: HeadRayCrosshair.preference),
                             turntable: turntableController,
                             marker: marker.flatMap { $0.id == rig.gapClosers.visibleID ? $0 : nil })
        let offset = shownSpotlightHUDOffset
        rig.spotlightContainer.position = offset
        rig.spotlightContainer.orientation = HeadSpace.levelOrientationFacingHead(
            from: offset, in: rig.hudHead.transform.matrix
        )

        // How each window looks follows what it is doing: coming out of its indicator, or simply
        // a window.
        for window in turntableController.windows {
            guard let entity = rig.chatPanelEntities[window.agentID] else { continue }
            if let carry = window.activity.carry {
                applyCarryLook(carry, to: entity, agentID: window.agentID)
                rig.windowsWithCarryLook.insert(window.agentID)
            } else if rig.windowsWithCarryLook.remove(window.agentID) != nil {
                rig.chatPanelStates[window.agentID]?.morph = 1
                rig.chatPanelStates[window.agentID]?.appliedCarryOutline = nil
                setChromeOpacity(1, in: entity, agentID: window.agentID)
            }
        }
        rig.windowsWithCarryLook.formIntersection(rig.chatPanelEntities.keys)
        applyWindowOpacity()
    }

    /// A chat window turned and tilted to face the user's head.
    private func chatWindowOrientation(_ window: SpatialChatWindow) -> simd_quatf {
        SpatialTurntableController.orientation(of: window)
    }

    /// Saves the open windows' own places, in the space's coordinates, with their sizes: not where
    /// one is drawn while it peeks, nor where a hand has one it is carrying out of its indicator.
    private func saveChatLayout() {
        guard rig.hasArrangedWindows else { return }
        #if DEBUG
        // The tests that run next start with their windows where they expect them.
        if UITestGatherDrag.isOn, UITestGatherDrag.layoutSuite == nil { return }
        #endif
        rig.browserLayout = rig.browserLayout.filter { !BrowserWindowRequest.isWindowKey($0.key) }
        for open in turntableController.windows {
            let window = turntableController.placementForSaving(open)
            if BrowserWindowRequest.isWindowKey(window.agentID) {
                // A browser window closed a moment ago has nothing to save under.
                guard let request = model.browserRequest(forWindowKey: window.agentID) else { continue }
                let placement = ImmersiveChatLayoutStore.Placement(
                    position: turntableController.worldPosition(for: window),
                    size: rig.chatPanelStates[window.agentID]?.size ?? Self.browserWindowSize
                )
                rig.browserLayout[request.url.absoluteString] = placement
                rig.browserLayout[request.windowKey] = placement
            } else if window.agentID != VisionAppModel.settingsWindowKey {
                // Settings always opens in front, like a new window.
                rig.chatLayout[window.agentID] = ImmersiveChatLayoutStore.Placement(
                    position: turntableController.worldPosition(for: window),
                    size: rig.chatPanelStates[window.agentID]?.size ?? Self.chatWindowSize
                )
            }
        }
        ImmersiveChatLayoutStore.save(rig.chatLayout, as: ImmersiveChatLayoutStore.chatKey)
        ImmersiveChatLayoutStore.save(rig.browserLayout, as: ImmersiveChatLayoutStore.browserKey)
        ImmersiveChatLayoutStore.saveOverlaps(turntableController.savedOverlaps)
    }

    // MARK: - Off-Screen Indicators

    /// Laid out from the spring-following head they ride on, so they swing after the head too.
    private func updatePeripheralIndicators(deltaTime: Float) {
        let leveledHead = HeadSpace.leveled(trackingCoordinator.headTransform)
        let hudHead = rig.hudHead.isEnabled ? rig.hudHead.transform.matrix : agentBarFrame
        let offset = shownSpotlightHUDOffset
        let agentList = SpatialPanel(
            transform: hudHead * Transform(rotation: HeadSpace.levelOrientationFacingHead(from: offset, in: hudHead), translation: offset).matrix,
            lower: Self.spotlightPanelExtents.lower,
            upper: Self.spotlightPanelExtents.upper
        )
        // The bar as the indicators keep clear of it at the edge of view: its field with the matches above
        // it and its grab handle below.
        var agentBar = agentList
        agentBar.lower.y -= Float(ImmersiveSpotlightHUD.handleGap) / ImmersiveSpotlightHUD.pointsPerMeter
        agentBar.upper.y = max(agentBar.upper.y, rig.searchListDrop.listReach)
        var windows: [PeripheralWindowInput] = []
        // What could cover a gathered indicator, where it is drawn.
        var drawn = [CoveringPanel(panel: agentList)]
        let flameReach = CGFloat(UserDefaults.standard.object(forKey: FlameSetting.distance.key) as? Double
            ?? FlameSetting.distance.defaultValue)
        for current in turntableController.windows {
            // A window being carried out of its indicator keeps its indicator where it was until it
            // is placed, so a cancelled carry can shrink straight back into it. Every other window
            // counts where it is drawn.
            let window = current.activity.carry == nil ? turntableController.drawnWindow(current) : current.restingWindow
            let isBrowser = BrowserWindowRequest.isWindowKey(window.agentID)
            let size = rig.chatPanelStates[window.agentID]?.size ?? (isBrowser ? Self.browserWindowSize : Self.chatWindowSize)
            let half = SIMD2(Float(size.width), Float(size.height)) / 2 / Self.pointsPerMeter
            let extents = window.hasSettingsTabs
                ? (lower: -half, upper: half) : Self.chatPanelExtents(for: size)
            let isChat = !isBrowser && !window.hasSettingsTabs
            // Keep the configured band clear even as a flame catches or fades.
            let covering = isChat ? Self.chatPanelExtents(for: size, haloWidth: flameReach) : extents
            func panel(
                at position: SIMD3<Float>, _ rotation: simd_quatf,
                lower: SIMD2<Float>, upper: SIMD2<Float>, scale: Float = 1, front: Float = 0
            ) -> SpatialPanel {
                SpatialPanel(
                    transform: turntableController.turntableWorldTransform * Transform(
                        rotation: rotation, translation: position + rotation.act(SIMD3(0, 0, front * scale))
                    ).matrix,
                    lower: lower * scale,
                    upper: upper * scale
                )
            }
            let tabBounds = window.hasSettingsTabs ? VisionSettingsTabStrip.spatialBounds(windowWidth: size.width) : nil
            let restingOrientation = chatWindowOrientation(window)
            let restingScale = current.activity.carry == nil
                ? turntableController.drawnScale(window.agentID) : turntableController.edgeScale(at: window.localPosition)
            windows.append(PeripheralWindowInput(
                agentID: window.agentID,
                panel: panel(at: window.localPosition, restingOrientation, lower: extents.lower, upper: extents.upper),
                coveringPanel: panel(
                    at: window.localPosition, restingOrientation, lower: covering.lower, upper: covering.upper, scale: restingScale
                ),
                tabStrip: tabBounds.map {
                    panel(at: window.localPosition, restingOrientation, lower: $0.lower, upper: $0.upper,
                          scale: restingScale, front: ChatWindowControlLayout.frontOffset)
                }
            ))
            let drawnWindow = turntableController.drawnWindow(current)
            let drawnOrientation = turntableController.drawnOrientation(current)
            let scale = turntableController.drawnScale(current.agentID)
            let titleTop = Float(size.height) / 2 / Self.pointsPerMeter + ChatWindowControlLayout.titleTop
            drawn.append(CoveringPanel(
                panel: panel(
                    at: drawnWindow.localPosition, drawnOrientation,
                    lower: covering.lower,
                    upper: SIMD2(covering.upper.x, isChat ? max(covering.upper.y, titleTop) : titleTop),
                    scale: scale
                ),
                carriedFrom: current.activity.carry == nil ? nil : current.agentID
            ))
            if let tabBounds {
                drawn.append(CoveringPanel(
                    panel: panel(at: drawnWindow.localPosition, drawnOrientation, lower: tabBounds.lower,
                                 upper: tabBounds.upper, scale: scale, front: ChatWindowControlLayout.frontOffset),
                    carriedFrom: current.activity.carry == nil ? nil : current.agentID
                ))
            }
        }
        // Fisting: one fist pulls the indicators into a ring around it until it opens.
        let fist = rig.fisting.update(
            left: trackingCoordinator.latestLeftHand,
            right: trackingCoordinator.latestRightHand,
            armListHand: rig.palmDetector.shownHand,
            isTurntableGrabbed: trackingCoordinator.isTwoHandFistEngaged,
            isDraggingWindow: turntableController.draggingWindowAgentID != nil || RoomGrab.shared.isHolding
                || model.playground.isHoldingContent,
            keepsRing: turntableController.windows.contains { $0.activity.isMovedByPinch },
            timestamp: CACurrentMediaTime()
        )
        #if DEBUG
        let palm = fist?.hand.palmCenter ?? rig.uiTestGatherArm.palm(deltaTime: deltaTime, on: rig.indicatorHead, isHidden: hidesHands)
        #else
        let palm = fist?.hand.palmCenter
        #endif
        // The flags and tabs as drawn, so the circle round the fist runs beneath them.
        let flags = rig.indicatorEntities.compactMapValues { indicator -> SIMD2<Float>? in
            let size = indicator.model.flagSize
            guard size.width > 0 else { return nil }
            let half = SIMD2(Float(size.width), Float(size.height)) / 2 / Self.pointsPerMeter / PeripheralIndicatorLayout.distance
            return SIMD2(atan(half.x), atan(half.y))
        }
        let safeArea = activeSafeArea
        turntableController.indicators.step(
            deltaTime: deltaTime,
            head: leveledHead,
            stiffness: ImmersiveFollowSpring.indicators.stiffness(),
            safeArea: safeArea,
            appearanceHalfAngles: IndicatorAppearanceAxis.halfAngles(),
            appearanceHead: turntableController.stabilizedHeadTransform,
            windows: windows,
            agentList: agentBar,
            flags: flags,
            fist: palm,
            panels: drawn
        )
        let indicators = turntableController.indicators
        let hidesHands = rig.fisting.isForming || indicators.areGathered
        if self.hidesHands != hidesHands { self.hidesHands = hidesHands }
        let head = indicators.follower.transform ?? leveledHead
        rig.indicatorHead.transform = Transform(matrix: head)
        rig.safeAreaGuide.update(rig.safeAreaEdgeDrag?.edge, of: safeArea)
        // A gather begins when the ring forms and ends when the fist lets it go.
        let now = CACurrentMediaTime()
        if let fist { rig.lastFist = (fist.side, now) }
        rig.gatherLook.step(
            gathering: indicators.isGathering, turntableGrabbed: turntableController.isTurntableGrabbed,
            listShown: rig.armList.shown, listFolding: rig.palmHideRemaining != nil,
            changingOver: rig.fisting.isForming || isOpeningToArmList(at: now), deltaTime: deltaTime
        )
        rig.draggedWindowFades.step(
            shown: Set(turntableController.windows.filter { $0.activity == .dragging }.map(\.agentID)), deltaTime: deltaTime
        )
        applyGatherLook()

        var removed: [String] = []
        let faded = rig.indicatorEntities.keys.filter { indicators.items[$0] == nil }
        for agentID in turntableController.indicatorsToRemove(faded) {
            guard let indicator = rig.indicatorEntities[agentID] else { continue }
            rig.release(indicator.entity)
            rig.indicatorEntities[agentID] = nil
            rig.indicatorOpacityOverride[agentID] = nil
            clearIndicatorPinch(agentID)
            removed.append(agentID)
        }
        turntableController.indicatorsRemoved(removed)
        updateIndicatorOpacityOverrides(targets: Array(indicators.targets.values), deltaTime: deltaTime)
        for (agentID, item) in indicators.items {
            let indicator = rig.indicatorEntities[agentID] ?? makeIndicatorEntity(for: agentID, side: item.side)
            indicator.model.side = item.side
            if let direction = indicators.pointDirection(of: agentID) { indicator.model.point(toward: direction) }
            let position = HeadSpace.point(at: item.drawnAngles, distance: item.distance)
            indicator.entity.position = position
            // Nearer in a fisting ring, and smaller in proportion, so it looks the same size.
            indicator.entity.scale = SIMD3(repeating: item.distance / PeripheralIndicatorLayout.distance)
            indicator.entity.orientation = HeadSpace.levelOrientationFacingHead(from: position, in: head)
            let hidden = rig.indicatorOpacityOverride[agentID] ?? 1
            indicator.entity.components.set(OpacityComponent(opacity: item.opacity * hidden * rig.gatherLook.indicatorOpacity))
        }
        // Once the ring and the indicators are in their places for this frame.
        updateGatherBadges(palm: palm, deltaTime: deltaTime)
        updateGatherGrabSurfaces()
        #if DEBUG
        switch rig.uiTestGatherDrag.pinch(deltaTime: deltaTime, head: head, windows: rig.chatPanelEntities) {
        case .moved(let entity, let role, let start, let current):
            if !GatherGrabSurface.isSurface(entity) { rig.gatherWindowPinch = nil }
            let motion = WindowDragMotion.Sample(position: current, time: CACurrentMediaTime())
            let start = rig.turntableRoot.convert(position: start, from: nil), current = rig.turntableRoot.convert(position: current, from: nil)
            switch role {
            case .chatWindow(let agentID):
                dragChatWindow(agentID: agentID, pinched: entity, from: start, to: current)
                recordWindowDrag(motion, pinched: entity)
            case .chatResize(let agentID, let corner): resizeChatWindow(agentID: agentID, corner: corner, from: start, to: current)
            case .spotlightHUD, .playgroundScene: break
            }
        case .ended(let entity, let start, let current, let tracksMotion):
            releaseSpatialDrag(
                pinched: entity,
                from: rig.turntableRoot.convert(position: start, from: nil),
                to: rig.turntableRoot.convert(position: current, from: nil),
                motion: tracksMotion ? .init(position: current, time: CACurrentMediaTime()) : nil
            )
        case .cancelled: finishSpatialDrag(committingSpace: false)
        case nil: break
        }
        for pinch in rig.uiTestGatherDrag.indicatorPinchEvents(on: rig.indicatorEntities.mapValues { ($0.entity, $0.model) }) {
            handleIndicatorPinch(agentID: pinch.agentID, indicator: pinch.indicator, event: pinch.event)
        }
        rig.uiTestGatherDrag.report(
            deltaTime: deltaTime, head: head, isGathering: rig.gatherLook.isGathering, areHandsHidden: hidesHands, turntable: turntableController,
            windows: rig.chatPanelEntities, indicators: rig.indicatorEntities.mapValues(\.entity),
            safeArea: safeArea, edgeDrag: rig.safeAreaEdgeDrag?.edge, guide: rig.safeAreaGuide,
            barBottom: agentBarFieldBottom
        )
        reportGather(palm: palm, deltaTime: deltaTime)
        rig.uiTestArmList.report(
            deltaTime: deltaTime, windows: Array(rig.chatPanelEntities.values), searchField: rig.hudHead,
            indicators: rig.indicatorEntities.values.map(\.entity), list: rig.palmPanel, attachment: rig.palmList,
            isListShown: rig.armList.shown, fadeRemaining: rig.palmHideRemaining,
            inputOpacity: rig.agentBarVisibility.value, grabBar: rig.spotlightHandle,
            isTurntableGrabbed: turntableController.isTurntableGrabbed,
            isGathering: rig.gatherLook.isGathering, isRingDrawn: rig.gatherRing.entity.isEnabled, badges: rig.gatherBadges.count
        )
        rig.uiTestClosedPages.update(model, drawnTabs: Set(drawnFlags.keys), deltaTime: deltaTime)
        rig.uiTestGatherArm.report(
            deltaTime: deltaTime, head: head, ring: rig.gatherRing.middles(), lineOpacity: rig.gatherRing.lineOpacity,
            flags: rig.indicatorEntities.mapValues { ($0.entity, $0.model) }
        )
        #endif
        // Each indicator in sight sounds from itself as it is pulled to the fist and as it goes back.
        rig.fistingSound.update(
            isGathered: rig.gatherLook.isGathering,
            indicators: indicators.items.compactMap { agentID, item in
                let shown = item.opacity * (rig.indicatorOpacityOverride[agentID] ?? 1)
                return shown > FistingSound.audibleOpacity ? rig.indicatorEntities[agentID]?.entity : nil
            }
        )
    }

    /// Whether the fist that held the ring opened a moment ago with its palm turned to the user, and
    /// so may be about to show the arm list.
    private func isOpeningToArmList(at time: TimeInterval) -> Bool {
        guard let fist = rig.lastFist, time - fist.time <= TimeInterval(GatherLook.handoverTime),
              let hand = fist.side == .left ? trackingCoordinator.latestLeftHand : trackingCoordinator.latestRightHand else { return false }
        let head = trackingCoordinator.headTransform.columns.3
        let angle = PalmPanelDetector.facingAngle(of: hand, side: fist.side, headPosition: SIMD3(head.x, head.y, head.z))
        return angle.map { $0 < .pi / 2 } ?? false
    }

    private func dim(_ entity: Entity, to opacity: Float) {
        if opacity < 1 {
            entity.components.set(OpacityComponent(opacity: opacity))
        } else if entity.components.has(OpacityComponent.self) {
            entity.components.remove(OpacityComponent.self)
        }
    }

    /// Every window's opacity: how far its pop-in has faded it in, dimmed with the scene during a
    /// gather or while the arm list is up, except for a window being carried out of its indicator
    /// or dragged.
    private func applyWindowOpacity() {
        for (key, entity) in rig.chatPanelEntities {
            let scene = turntableController.carriedWindow?.agentID == key
                ? 1 : simd_mix(rig.gatherLook.sceneOpacity, 1, rig.draggedWindowFades.amount(for: key))
            dim(entity, to: turntableController.drawnOpacity(key) * scene)
        }
    }

    /// While a fist gathers the indicators, everything else fades to a quarter: the chat and
    /// browser windows with their titles, bars and flames, and the search field. A window being
    /// carried out of the ring stays as it is, and one being dragged comes back from the fade while
    /// it is. The circle under the indicators is drawn round the fist. All of it fades the same way,
    /// with no circle, while the arm list is up; the list itself never does.
    private func applyGatherLook() {
        let opacity = rig.gatherLook.sceneOpacity
        applyWindowOpacity()
        dim(rig.hudHead, to: opacity)
        let barOpacity = rig.gatherLook.agentBarOpacity
        if rig.agentBarVisibility.value != barOpacity { rig.agentBarVisibility.value = barOpacity }
        rig.agentBarVisibility.updateReveal()
        if let handle = rig.spotlightHandle {
            dim(handle, to: barOpacity * Float(rig.agentBarVisibility.reveal))
            let hasCollider = handle.components.has(CollisionComponent.self)
            if !rig.agentBarVisibility.controlsAreInteractive {
                if hasCollider { handle.components.remove(CollisionComponent.self) }
            } else if !hasCollider, let collision = rig.spotlightHandleCollision {
                handle.components.set(collision)
            }
        }
        if let ring = turntableController.indicators.ring {
            rig.gatherRing.update(ring, amount: rig.gatherLook.amount)
        }
    }

    /// During a gather, an opaque badge with the window's name over each window in view from the
    /// head, facing it and level with the floor, clear of the ring and the indicators on it. Not
    /// over a window being dragged or carried out of the ring.
    private func updateGatherBadges(palm: SIMD3<Float>?, deltaTime: Float) {
        let head = trackingCoordinator.headTransform
        var shown: Set<String> = []
        if rig.gatherLook.isGathering {
            for (key, entity) in rig.chatPanelEntities
            where turntableController.window(for: key)?.activity.isMovedByPinch != true {
                let extents = Self.chatPanelExtents(for: rig.chatPanelStates[key]?.size ?? Self.chatWindowSize)
                let panel = SpatialPanel(
                    transform: entity.transformMatrix(relativeTo: nil), lower: extents.lower, upper: extents.upper
                )
                if GatherBadges.isInView(panel, headTransform: head) { shown.insert(key) }
            }
        }
        rig.gatherBadgeFades.step(shown: shown, deltaTime: deltaTime)

        let headPosition = SIMD3(head.columns.3.x, head.columns.3.y, head.columns.3.z)
        // Where each badge belongs: just in front of its window's center, toward the head.
        var places: [String: GatherBadgeClearance.Badge] = [:]
        for (key, badge) in rig.gatherBadges {
            guard rig.gatherBadgeFades.amount(for: key) > 0, let window = rig.chatPanelEntities[key] else {
                badge.removeFromParent()
                badge.components.remove(ViewAttachmentComponent.self)
                rig.gatherBadges[key] = nil
                rig.gatherBadgeSizes[key] = nil
                rig.gatherBadgeOffsets.remove(key)
                continue
            }
            let center = window.position(relativeTo: nil)
            let position = center + simd_normalize(headPosition - center) * 0.03
            let orientation = HeadSpace.levelOrientationFacingHead(
                from: position - headPosition, in: Transform(translation: headPosition).matrix
            )
            // Not seen until it has been measured and placed, so it never starts in the way.
            guard let size = rig.gatherBadgeSizes[key] else { continue }
            badge.orientation = orientation
            places[key] = GatherBadgeClearance.Badge(
                key: key,
                quad: GatherBadgeClearance.Quad(position: position, orientation: orientation, size: size),
                window: GatherBadgeClearance.Quad(window, size: rig.chatPanelStates[key]?.size ?? Self.chatWindowSize)
            )
        }
        #if DEBUG
        rig.uiTestGather.homes = Dictionary(
            places.map { (model.windowName(forKey: $0), $1.quad) }, uniquingKeysWith: { first, _ in first }
        )
        #endif
        // Out of the way of the ring, the indicators on it and the fist, as the wearer sees them.
        rig.gatherBadgeOffsets.step(
            places.values.filter { shown.contains($0.key) },
            past: GatherBadgeClearance.blockers(
                line: rig.gatherRing.line, flags: Array(drawnFlags.values), palm: palm, from: headPosition
            ),
            from: GatherBadgeClearance.Eyes(head: head),
            stiffness: ImmersiveFollowSpring.indicators.stiffness(),
            deltaTime: deltaTime
        )
        for (key, place) in places {
            guard let badge = rig.gatherBadges[key], let offset = rig.gatherBadgeOffsets[key] else { continue }
            let moved = place.quad.moved(by: offset)
            let nearness = GatherBadgeClearance.nearness(of: moved, inFrontOf: place.window, from: headPosition)
            badge.position = headPosition + (moved.center - headPosition) * nearness
            badge.scale = SIMD3(repeating: nearness)
            badge.components.set(OpacityComponent(opacity: rig.gatherBadgeFades.amount(for: key)))
        }
        for key in shown where rig.gatherBadges[key] == nil {
            let badge = Entity()
            badge.name = "gather-badge-\(key)"
            badge.components.set(ViewAttachmentComponent(
                rootView: GatherBadgeView(model: model, windowKey: key) { [weak rig] in rig?.gatherBadgeSizes[key] = $0 }
            ))
            badge.components.set(OpacityComponent(opacity: 0))
            rig.gatherBadgeRoot.addChild(badge)
            rig.gatherBadges[key] = badge
        }
    }

    /// During a gather, the surface takes both taps and drags on the window.
    private func updateGatherGrabSurfaces() {
        rig.gatherGrabSurfaces = rig.gatherGrabSurfaces.filter { rig.chatPanelEntities[$0.key] != nil }
        for window in turntableController.windows {
            guard let container = rig.chatPanelEntities[window.agentID],
                  let state = rig.chatPanelStates[window.agentID] else { continue }
            let surface = rig.gatherGrabSurfaces[window.agentID]
                ?? GatherGrabSurface(agentID: window.agentID, container: container)
            rig.gatherGrabSurfaces[window.agentID] = surface
            if state.isGathering != rig.gatherLook.isGathering { state.isGathering = rig.gatherLook.isGathering }
            let size = SIMD2(Float(state.size.width), Float(state.size.height)) / Self.pointsPerMeter
            let titleHalfWidth = max(0, size.x / 2 - Float(Self.chatCornerRadius) / Self.pointsPerMeter)
            let titleBottom = size.y / 2 + ChatWindowControlLayout.titleGap
            let titleHeight = Float(ChatWindowControlLayout.titleHeight) / Self.pointsPerMeter
            // Not over a badge until it has been measured and placed, and so can be seen.
            let badge = rig.gatherBadgeOffsets[window.agentID] == nil ? nil : rig.gatherBadges[window.agentID].flatMap { entity in
                rig.gatherBadgeSizes[window.agentID].map {
                    (entity: entity, size: SIMD2(Float($0.width), Float($0.height)) / Self.pointsPerMeter)
                }
            }
            surface.update(
                isGathering: rig.gatherLook.isGathering,
                isDragged: window.activity == .dragging,
                size: size,
                title: (SIMD2(-titleHalfWidth, titleBottom), SIMD2(titleHalfWidth, titleBottom + titleHeight)),
                hasSettingsTabs: window.hasSettingsTabs,
                titleFront: ChatWindowControlLayout.frontOffset,
                badge: badge
            )
        }
        if let pinch = rig.gatherWindowPinch, pinch.phase == .pending,
           !canFocusFromGatherSurface(pinch.entity, agentID: pinch.agentID) {
            rig.gatherWindowPinch?.phase = .invalidated
        }
    }

    /// The flags and tabs in sight, where they are drawn.
    private var drawnFlags: [String: GatherBadgeClearance.Quad] {
        rig.indicatorEntities.compactMapValues { indicator in
            guard let outline = indicator.model.outline,
                  (indicator.entity.components[OpacityComponent.self]?.opacity ?? 1) > 0 else { return nil }
            return GatherBadgeClearance.Quad(indicator.entity, rect: outline)
        }
    }

    #if DEBUG
    /// Tells a UI test how the badges, the ring and the indicators on it are drawn.
    private func reportGather(palm: SIMD3<Float>?, deltaTime: Float) {
        guard rig.gatherLook.isGathering else { return }
        let badges = rig.gatherBadges.compactMap { key, entity -> (panel: UITestGather.Panel, moved: Float)? in
            guard let size = rig.gatherBadgeSizes[key], rig.gatherBadgeFades.amount(for: key) > 0 else { return nil }
            return (
                UITestGather.Panel(name: model.windowName(forKey: key), quad: GatherBadgeClearance.Quad(entity, size: size)),
                simd_length(rig.gatherBadgeOffsets[key] ?? .zero)
            )
        }
        let windows = rig.chatPanelEntities.map { key, entity in
            UITestGather.Panel(name: key, quad: GatherBadgeClearance.Quad(entity, size: rig.chatPanelStates[key]?.size ?? Self.chatWindowSize))
        }
        rig.uiTestGather.report(
            deltaTime: deltaTime, arm: rig.uiTestGatherArm, eyes: GatherBadgeClearance.Eyes(head: trackingCoordinator.headTransform), badges: badges,
            flags: drawnFlags.map { UITestGather.Panel(name: $0, quad: $1) }, line: rig.gatherRing.line, palm: palm,
            windows: windows
        )
    }
    #endif

    private func makeIndicatorEntity(for agentID: String, side: PeripheralEdgeSide) -> IndicatorEntity {
        let indicator = IndicatorEntity(entity: Entity(), model: PeripheralIndicatorModel(side: side))
        indicator.entity.name = "indicator-\(agentID)"
        // Not the entity itself: its view holds this, and would keep both, and a tab's web page, for good.
        let indicatorModel = indicator.model
        let onTap = {
            guard rig.indicatorEntities[agentID]?.model === indicatorModel,
                  turntableController.indicators.targets[agentID] != nil else { return }
            bringForward(agentID)
        }
#if DEBUG
        UITestZoomKeys.indicatorTaps[agentID] = onTap
#endif
        let onPinch = { (event: IndicatorPinchEvent) in
            handleIndicatorPinch(agentID: agentID, indicator: indicatorModel, event: event)
        }
        if let page = model.browserPage(forWindowKey: agentID) {
            indicator.entity.components.set(ViewAttachmentComponent(
                rootView: BrowserTabIndicator(page: page, indicator: indicator.model, onTap: onTap, onPinch: onPinch)
            ))
        } else {
            indicator.entity.components.set(ViewAttachmentComponent(
                rootView: PeripheralIndicatorBubble(
                    model: model, agentID: agentID, indicator: indicator.model, onTap: onTap, onPinch: onPinch
                )
            ))
        }
        rig.indicatorHead.addChild(indicator.entity)
        rig.indicatorEntities[agentID] = indicator
        return indicator
    }

    /// A tap on an indicator swings its window in front and selects it. Its reply stays unread until
    /// the window itself is used.
    private func bringForward(_ agentID: String) {
        if let indicator = rig.indicatorEntities[agentID] { SoundEngine.shared.play(.indicatorBonk, on: indicator.entity) }
        turntableController.focusWindow(
            agentID: agentID, headTransform: trackingCoordinator.headTransform, centeringAzimuth: generalForwardYaw
        )
        model.noteChatUse(agentID)
    }

    // MARK: - Carrying a Window Out of Its Indicator

    /// A short pinch on an indicator swings its window in front; a long one picks the window up.
    private func handleIndicatorPinch(agentID: String, indicator: PeripheralIndicatorModel, event: IndicatorPinchEvent) {
        // An attachment that went away can still send a terminal callback.
        guard rig.indicatorEntities[agentID]?.model === indicator else { return }
        let now = CACurrentMediaTime()
        if case .began(let location, let flagSize) = event.phase {
            var hold = IndicatorPinchHold(id: event.id, since: now, source: event.source)
            guard arbitrateIndicatorPinch(&hold, at: now) else { return }
            if let previous = rig.pinchHolds[agentID] {
                guard previous.id != event.id, hold.phase != .awaitingHand else { return }
                cancelIndicatorPinch(previous, agentID: agentID)
            }
            guard turntableController.carriedWindow == nil,
                  turntableController.indicators.targets[agentID] != nil else { return }
            rig.pinchHolds[agentID] = hold
            rig.pinchLocations[agentID] = (location, flagSize)
            rig.pinchStarts[agentID] = pinchPoint(agentID: agentID, location: location)
            return
        }

        guard var hold = rig.pinchHolds[agentID], hold.id == event.id else { return }
        hold.identifyHand(from: event.source)
        guard event.phase != .cancelled, arbitrateIndicatorPinch(&hold, at: now) else {
            cancelIndicatorPinch(hold, agentID: agentID)
            return
        }
        switch event.phase {
        case .began:
            break
        case .changed(let location, let flagSize):
            rig.pinchLocations[agentID] = (location, flagSize)
            let hand = pinchPoint(agentID: agentID, location: location)
            if let hand { dragSafeAreaEdge(agentID: agentID, hold: &hold, hand: hand, at: now) }
            rig.pinchHolds[agentID] = hold
            if hold.phase == .carrying, let hand {
                turntableController.moveCarry(agentID: agentID, hand: hand)
            }
        case .ended(let location):
            let edgeDrag = rig.safeAreaEdgeDrag
            clearIndicatorPinch(agentID)
            switch hold.release() {
            case .tap:
                if turntableController.indicators.targets[agentID] != nil { bringForward(agentID) }
            case .place:
                turntableController.releaseCarry(agentID: agentID, hand: pinchPoint(agentID: agentID, location: location))
            case .setEdge:
                if let edgeDrag, edgeDrag.agentID == agentID {
                    UserDefaults.standard.set(edgeDrag.degrees, forKey: edgeDrag.edge.defaultsKey)
                }
            default: break
            }
        case .cancelled:
            break
        }
    }

    /// Fists already own their input. An identified hand can still use system pinches when
    /// joint tracking is unavailable, but losing previously tracked joints ends its active pinch.
    private func arbitrateIndicatorPinch(_ hold: inout IndicatorPinchHold, at time: TimeInterval) -> Bool {
        guard case .hand(let side) = hold.source else { return true }
        guard !trackingCoordinator.isTwoHandFistEngaged else { return false }
        let left = trackingCoordinator.latestLeftHand, right = trackingCoordinator.latestRightHand
        if let side {
            let sample = side == .left ? left : right
            guard !rig.fisting.ownsIndicatorInput(on: side, sample: sample) else { return false }
            guard sample != nil || !hold.hasTrackedHand else { return false }
            if sample != nil { hold.hasTrackedHand = true }
            hold.confirmHand(at: time)
        } else if rig.fisting.ownsIndicatorInput(on: .left, sample: left)
                    || rig.fisting.ownsIndicatorInput(on: .right, sample: right) {
            // A free hand does not establish who produced an anonymous event. Only evidence
            // on this event can resume it, even if the fist opens meanwhile.
            guard hold.phase != .carrying, hold.phase != .draggingEdge else { return false }
            hold.awaitHand()
        }
        return true
    }

    private func cancelIndicatorPinch(_ pinch: IndicatorPinchHold, agentID: String) {
        clearIndicatorPinch(agentID)
        var hold = pinch
        if hold.cancel() == .cancel { turntableController.cancelCarry(agentID: agentID) }
    }

    /// Lets go of a pinch on an indicator. An edge it was dragging goes back to where it is saved;
    /// a pinch that opens saves its edge itself.
    private func clearIndicatorPinch(_ agentID: String) {
        rig.pinchHolds[agentID] = nil
        rig.pinchLocations[agentID] = nil
        rig.pinchStarts[agentID] = nil
        if rig.safeAreaEdgeDrag?.agentID == agentID { rig.safeAreaEdgeDrag = nil }
    }

    /// A pinch on an indicator that moves before the window is picked up drags the edge of the Safe
    /// Area the indicator stands on, and then follows the hand along it. Not while the indicators are
    /// gathered round a fist or one is forming, and only one edge at a time.
    private func dragSafeAreaEdge(agentID: String, hold: inout IndicatorPinchHold, hand: SIMD3<Float>, at time: TimeInterval) {
        if hold.phase == .draggingEdge {
            if rig.safeAreaEdgeDrag?.agentID == agentID { rig.safeAreaEdgeDrag?.move(to: hand) }
            return
        }
        let indicators = turntableController.indicators
        guard rig.safeAreaEdgeDrag == nil, !indicators.areGathered, !rig.fisting.isForming,
              let start = rig.pinchStarts[agentID], simd_distance(hand, start) >= GatherGrabSurface.pickUpDistance,
              let target = indicators.targets[agentID], let head = indicators.follower.transform,
              hold.beginEdgeDrag(at: time) else { return }
        let area = ViewSafeArea()
        let edge = PeripheralIndicatorLayout.edge(of: target, safeArea: area)
        var drag = SafeAreaEdgeDrag(agentID: agentID, edge: edge, head: head, hand: start, degrees: edge.angle(in: .standard))
        drag.move(to: hand)
        rig.safeAreaEdgeDrag = drag
    }

    /// Picks up only a live press on an indicator still in the layout. An indicator that is
    /// fading out can still have an attachment, and a carried window keeps its hidden attachment.
    private func updateIndicatorPinches() {
        let now = CACurrentMediaTime()
        for (agentID, var hold) in rig.pinchHolds {
            guard arbitrateIndicatorPinch(&hold, at: now) else {
                cancelIndicatorPinch(hold, agentID: agentID)
                continue
            }
            rig.pinchHolds[agentID] = hold
            guard hold.phase != .carrying else { continue }
            guard turntableController.indicators.targets[agentID] != nil else {
                clearIndicatorPinch(agentID)
                continue
            }
            // A fist gathering the indicators takes them over: the edge goes back.
            if hold.phase == .draggingEdge {
                if turntableController.indicators.areGathered || rig.fisting.isForming {
                    cancelIndicatorPinch(hold, agentID: agentID)
                }
                continue
            }
            if hold.update(at: now) == .carryBegan {
                if beginCarry(agentID: agentID) {
                    rig.pinchHolds[agentID] = hold
                } else {
                    clearIndicatorPinch(agentID)
                }
            }
        }
    }

    /// Where a pinch at `location` on an indicator is in the space, through the indicator's pose
    /// now: right even if the indicator has moved since the pinch began.
    private func pinchPoint(agentID: String, location: SIMD3<Float>) -> SIMD3<Float>? {
        guard let entity = rig.indicatorEntities[agentID]?.entity, entity.parent != nil else { return nil }
        return IndicatorCarryMath.carriedPoint(
            indicatorWorld: entity.transformMatrix(relativeTo: nil),
            indicatorScale: entity.scale(relativeTo: nil).x,
            translation: location
        )
    }

    private func beginCarry(agentID: String) -> Bool {
        guard let indicator = rig.indicatorEntities[agentID]?.entity,
              let state = rig.chatPanelStates[agentID],
              let pinch = rig.pinchLocations[agentID],
              let hand = pinchPoint(agentID: agentID, location: pinch.location) else { return false }
        let center = indicator.position(relativeTo: nil)
        // The indicator's flag measured in the space, so the window starts exactly as large.
        let scale = indicator.scale(relativeTo: nil).x
        let flagSize = CGSize(width: pinch.flagSize.width * CGFloat(scale), height: pinch.flagSize.height * CGFloat(scale))
        guard turntableController.beginCarry(
            agentID: agentID,
            flagSize: flagSize,
            grabOffset: hand - center,
            hand: hand
        ) else { return false }
        state.morphFlagSize = pinch.flagSize
        if let direction = rig.indicatorEntities[agentID]?.model.direction { state.morphDirection = direction }
        state.morph = 0
        rig.indicatorOpacityOverride[agentID] = 0
        model.recordWindowInteraction(for: agentID)
        return true
    }

    /// Follows up on carried windows the layout model has put down or back this frame.
    private func finishCarries() {
        for outcome in turntableController.takeCarryOutcomes() {
            switch outcome {
            case .placed:
                // Placed like any moved window; its indicator stays hidden until it fades from the
                // layout, or fades back in if the window was put down out of view.
                saveChatLayout()
            case .returned(let agentID):
                // Back to exactly the indicator it came out of, and the window back where it was.
                rig.indicatorOpacityOverride[agentID] = nil
            }
        }
    }

    /// Outline and controls of a window coming out of its indicator; the layout model has its
    /// place, size and turn.
    private func applyCarryLook(_ carry: SpatialWindowCarry, to entity: Entity, agentID: String) {
        if let state = rig.chatPanelStates[agentID] {
            state.morph = carry.morph.progress
            // Pinch confirmation can start another carry after presentation. Keep the outline
            // that goes with this pass's applied container scale for the scene sample.
            state.appliedCarryOutline = IndicatorWindowMorph.outlineSize(
                state.morph, flag: state.morphFlagSize, window: state.size
            )
        }
        if let direction = rig.indicatorEntities[agentID]?.model.direction, rig.chatPanelStates[agentID]?.morphDirection != direction {
            rig.chatPanelStates[agentID]?.morphDirection = direction
        }
        setChromeOpacity(IndicatorWindowMorph.chromeOpacity(carry.morph.progress), in: entity, agentID: agentID)
    }

    /// The window's flame, its title and the controls under it.
    private func setChromeOpacity(_ opacity: Float, in entity: Entity, agentID: String) {
        for name in ["chat-flame-", "chat-title-", "chat-tabs-", "chat-grab-handle-", "chat-close-", "chat-reload-", "chat-resize-leading-", "chat-resize-trailing-"] {
            entity.findEntity(named: name + agentID)?.components.set(OpacityComponent(opacity: opacity))
        }
    }

    /// An indicator whose window was carried out of it stays hidden while the window is in view
    /// and its indicator fades from the layout; if the window was put down out of view, the
    /// indicator fades back in at its new place.
    private func updateIndicatorOpacityOverrides(targets: [PeripheralIndicatorTarget], deltaTime: Float) {
        for (agentID, opacity) in rig.indicatorOpacityOverride where turntableController.carriedWindow?.agentID != agentID {
            guard targets.contains(where: { $0.agentID == agentID }) else { continue }
            let shown = min(1, opacity + deltaTime / 0.3)
            rig.indicatorOpacityOverride[agentID] = shown >= 1 ? nil : shown
        }
    }

    // MARK: - Chat Panel Entities

    private func syncChatPanelEntities() {
        rig.windowEntities.sync(with: turntableController.windows) { window in
            makeWindowContainer(for: window)
        }
        applySceneTransforms()
    }

    /// The entity for a window that has just opened, with its panel and controls. A window left
    /// somewhere on an earlier visit goes back there, at its size.
    private func makeWindowContainer(for window: SpatialChatWindow) -> Entity {
        let browser = model.browserRequest(forWindowKey: window.agentID)
        let saved = browser.map(savedPlacement(of:)) ?? rig.chatLayout[window.agentID]
        if let saved, !window.hasCustomPlacement {
            let local = turntableController.turntableWorldTransform.inverse * SIMD4(saved.position, 1)
            turntableController.moveWindow(
                agentID: window.agentID,
                toLocalPosition: SIMD3(local.x, local.y, local.z),
                headTransform: trackingCoordinator.headTransform
            )
        }

        let container = Entity()
        container.name = "chat-panel-\(window.agentID)"
        let isSettings = window.agentID == VisionAppModel.settingsWindowKey
        let defaultSize = isSettings ? Self.settingsWindowSize : browser == nil ? Self.chatWindowSize : Self.browserWindowSize
        let state = rig.chatPanelStates[window.agentID]
            ?? ImmersiveChatPanelState(size: saved?.size ?? defaultSize)
        rig.chatPanelStates[window.agentID] = state
        if let browser {
            addBrowserPanel(to: container, request: browser, state: state)
        } else if isSettings {
            addSettingsPanel(to: container, state: state)
        } else {
            addChatPanel(to: container, agentID: window.agentID, state: state)
        }
        for corner in [ChatResizeCorner.bottomLeading, .bottomTrailing] {
            container.addChild(makeResizeHandleEntity(agentID: window.agentID, corner: corner, state: state))
        }
        layOutChatWindowControls(in: container, agentID: window.agentID, size: state.size)
        return container
    }

    /// A chat window with the standard window controls under it: close at the left of the window
    /// bar, reload at its right, and a resize handle at each bottom corner.
    private func addChatPanel(to container: Entity, agentID: String, state: ImmersiveChatPanelState) {
        // SwiftUI presents no popovers, menus or pickers in an Immersive Space, so the message
        // field's popovers are drawn in the window itself, at the button they belong to.
        let popoverHost = ComposerPopoverHost(
            present: { [weak rig, weak state] content, source in
                guard let rig, let state else { return }
                rig.dismissComposerPopover()
                rig.composerPopoverOwner = agentID
                state.popoverCardFrame = .zero
                state.popover = ImmersiveChatPopover(content: content, source: source)
            },
            dismiss: { [weak rig] in
                if rig?.composerPopoverOwner == agentID { rig?.dismissComposerPopover() }
            }
        )

        let flame = Entity()
        flame.name = "chat-flame-\(agentID)"
        flame.components.set(
            ViewAttachmentComponent(
                rootView: ImmersiveChatFlameAttachment(
                    model: model, agentID: agentID, state: state, cornerRadius: Self.chatCornerRadius
                )
            )
        )
        flame.position.z = -ChatWindowControlLayout.flameBackOffset
        container.addChild(flame)

        let webPages = PanelWebPages()
        let captureProbe = SharedWindowViewProbe()
        let panelAttachment = Entity()
        panelAttachment.name = "chat-attachment-\(agentID)"
        panelAttachment.components.set(PanelWebPagesComponent(pages: webPages))
        panelAttachment.components.set(
            ViewAttachmentComponent(
                rootView: ImmersiveChatPanelAttachment(
                    model: model,
                    agentID: agentID,
                    state: state,
                    popoverHost: popoverHost,
                    cornerRadius: Self.chatCornerRadius,
                    captureProbe: captureProbe
                )
                .environment(\.panelWebPages, webPages)
            )
        )
        container.addChild(panelAttachment)

        container.addAttachment(named: "chat-title-\(agentID)", ImmersiveChatTitleAttachment(
            model: model, agentID: agentID, state: state, inset: Self.chatCornerRadius
        ))

        let grabHandle = makeGrabHandleEntity(
            name: "chat-grab-handle-\(agentID)",
            width: ChatWindowControlLayout.barWidth,
            role: .chatWindow(agentID: agentID)
        )
        container.addChild(grabHandle)

        // Not the whole workspace: the attachment keeps its closures for a while.
        container.addAttachment(named: "chat-close-\(agentID)", ChatWindowControlButton(
            systemImage: "xmark",
            accessibilityLabel: "Close Chat", isClose: true
        ) { [model] in
            model.closeChatWindow(for: agentID)
        })

        container.addAttachment(named: "chat-reload-\(agentID)", ChatWindowControlButton(
            systemImage: "arrow.clockwise",
            accessibilityLabel: "Reload Chat"
        ) { [model, state] in
            model.recordWindowInteraction(for: agentID)
            state.reloadRequests += 1
        })

        container.addChild(makeShareButtonEntity(key: agentID, kind: .chat) {
            ChatAttachmentCapture(probe: captureProbe, chat: { [model] in model.sceneChatBridge(for: agentID) },
                                  draft: { [model] in model.draft(for: agentID) })
        })
    }

    /// Share, above the window's top right corner, while a SharePlay session can take a shared window.
    /// `source` gives the window's pixels once it is shared.
    private func makeShareButtonEntity(
        key: String, kind: SharedWindowKind, source: @escaping @MainActor () -> any SharedWindowCaptureSource
    ) -> Entity {
        let button = Entity()
        button.name = "chat-share-\(key)"
        // Not the whole workspace: the attachment keeps its closures for a while.
        button.components.set(ViewAttachmentComponent(
            rootView: WindowShareButton(sharing: model.windowSharing, key: key) { [model] in
                model.recordWindowInteraction(for: key)
                model.windowSharing.toggle(key, kind: kind, source: source())
            }
        ))
        return button
    }

    /// Settings, with its tabs beside it and a chat window's controls but for reload, which it has no
    /// use for.
    private func addSettingsPanel(to container: Entity, state: ImmersiveChatPanelState) {
        let key = VisionAppModel.settingsWindowKey
        // The sounds a volume slider plays come from here. Not from the container, which holds the
        // view: the two would keep each other for good.
        let soundSource = Entity()
        container.addChild(soundSource)
        container.addAttachment(named: "chat-attachment-\(key)", ImmersiveSettingsPanel(
            model: model, state: state, cornerRadius: Self.chatCornerRadius, scalingHeadPreview: rig.scalingHeadPreview
        ).environment(\.soundPreviewSource, soundSource))
        container.addAttachment(named: "chat-tabs-\(key)", VisionSettingsTabStrip())
        container.addAttachment(named: "chat-title-\(key)", ImmersiveSettingsTitle(
            model: model, state: state, inset: Self.chatCornerRadius
        ))
        container.addChild(makeGrabHandleEntity(
            name: "chat-grab-handle-\(key)", width: ChatWindowControlLayout.barWidth, role: .chatWindow(agentID: key)
        ))
        container.addAttachment(named: "chat-close-\(key)", ChatWindowControlButton(
            systemImage: "xmark", accessibilityLabel: "Close Settings", isClose: true
        ) { [model] in
            model.closeFloatingSettings()
        })
    }

    /// Where this browser window was left, or one opened with the same address, unless another
    /// window with that address is open already, in which case this one opens like a new window.
    private func savedPlacement(of request: BrowserWindowRequest) -> ImmersiveChatLayoutStore.Placement? {
        if let own = rig.browserLayout[request.windowKey] { return own }
        let key = request.url.absoluteString
        let twinIsOpen = model.openBrowsers.contains { other in
            other.id != request.id && other.url.absoluteString == key && rig.chatPanelEntities[other.windowKey] != nil
        }
        return twinIsOpen ? nil : rig.browserLayout[key]
    }

    /// A browser window with the same controls as a chat window: close at the left of the window
    /// bar, reload at its right, a resize handle at each bottom corner, and its title above it.
    /// It has no flame halo, since no agent works in it.
    private func addBrowserPanel(to container: Entity, request: BrowserWindowRequest, state: ImmersiveChatPanelState) {
        let key = request.windowKey
        let page = model.browserPage(for: request)

        let webPages = PanelWebPages()
        let panelAttachment = Entity()
        panelAttachment.name = "chat-attachment-\(key)"
        panelAttachment.components.set(PanelWebPagesComponent(pages: webPages))
        panelAttachment.components.set(
            ViewAttachmentComponent(
                rootView: ImmersiveBrowserPanelAttachment(
                    model: model,
                    windowKey: key,
                    page: page,
                    state: state,
                    cornerRadius: Self.chatCornerRadius
                )
                .environment(\.panelWebPages, webPages)
            )
        )
        container.addChild(panelAttachment)

        container.addAttachment(named: "chat-title-\(key)", ImmersiveBrowserTitleAttachment(
            page: page, state: state, inset: Self.chatCornerRadius
        ))

        container.addChild(makeGrabHandleEntity(
            name: "chat-grab-handle-\(key)",
            width: ChatWindowControlLayout.barWidth,
            role: .chatWindow(agentID: key)
        ))

        container.addAttachment(named: "chat-close-\(key)", ChatWindowControlButton(
            systemImage: "xmark",
            accessibilityLabel: "Close Browser", isClose: true
        ) { [model] in
            model.closeBrowser(key)
        })

        container.addAttachment(named: "chat-reload-\(key)", ChatWindowControlButton(
            systemImage: "arrow.clockwise",
            accessibilityLabel: "Reload Page"
        ) { [model] in
            model.recordWindowInteraction(for: key)
            page.reload()
        })

        container.addChild(makeShareButtonEntity(key: key, kind: .browser) {
            BrowserPageCapture(page: page)
        })
    }

    /// Places the window bar, its buttons and the resize handles around a window of `size`.
    private func layOutChatWindowControls(in container: Entity, agentID: String, size: CGSize) {
        let half = SIMD2(Float(size.width), Float(size.height)) / 2 / Self.pointsPerMeter
        // The bar sits as far below the window as the resize curves sit outside its corners.
        let barY = -half.y - ChatWindowControlLayout.controlGap
        let buttonX = ChatWindowControlLayout.barWidth / 2 + ChatWindowControlLayout.buttonOffset
        let front = ChatWindowControlLayout.frontOffset
        let titleY = half.y + ChatWindowControlLayout.titleGap
            + Float(ChatWindowControlLayout.titleHeight) / 2 / Self.pointsPerMeter
        container.findEntity(named: "chat-title-\(agentID)")?.position = SIMD3(0, titleY, front)
        // The strip's icons stand clear of the window; their names open over it.
        let tabsX = VisionSettingsTabStrip.spatialBounds(windowWidth: size.width).lower.x
            + Float(VisionSettingsTabStrip.openWidth / 2) / Self.pointsPerMeter
        container.findEntity(named: "chat-tabs-\(agentID)")?.position = SIMD3(tabsX, 0, front)
        container.findEntity(named: "chat-grab-handle-\(agentID)")?.position = SIMD3(0, barY, front)
        container.findEntity(named: "chat-close-\(agentID)")?.position = SIMD3(-buttonX, barY, front)
        container.findEntity(named: "chat-reload-\(agentID)")?.position = SIMD3(buttonX, barY, front)
        container.findEntity(named: "chat-share-\(agentID)")?.position = SIMD3(
            half.x + WindowShareButton.cornerGap, half.y + ChatWindowControlLayout.titleGap + WindowShareButton.cornerGap, front
        )

        let cornerRadius = Float(Self.chatCornerRadius) / Self.pointsPerMeter
        for corner in [ChatResizeCorner.bottomLeading, .bottomTrailing] {
            // The handle's arc is drawn around the center of the window's rounded corner.
            container.findEntity(named: Self.resizeHandleName(agentID: agentID, corner: corner))?.position = SIMD3(
                corner.outward * (half.x - cornerRadius),
                -half.y + cornerRadius,
                front
            )
        }
    }

    private static func resizeHandleName(agentID: String, corner: ChatResizeCorner) -> String {
        "chat-resize-\(corner == .bottomLeading ? "leading" : "trailing")-\(agentID)"
    }

    /// The standard flat window bar: a pill with rounded ends that brightens when looked at.
    private func makeGrabHandleEntity(
        name: String,
        width: Float,
        role: SpatialDragTargetComponent.Role
    ) -> ModelEntity {
        TurntableWindowEntities.makeGrabHandle(
            name: name, width: width, height: ChatWindowControlLayout.strokeWidth, role: role
        )
    }

    /// The same entity receives the corner drag and hosts the system's hover renderer.
    private func makeResizeHandleEntity(
        agentID: String, corner: ChatResizeCorner, state: ImmersiveChatPanelState
    ) -> Entity {
        let handle = Entity()
        handle.name = Self.resizeHandleName(agentID: agentID, corner: corner)
        let rects = ChatWindowControlLayout.resizeTargetRects(corner, radius: Self.chatCornerRadius)
        handle.components.set(CollisionComponent(shapes: rects.map { ChatWindowControlLayout.collider($0) }))
        handle.components.set(InputTargetComponent(allowedInputTypes: .all))
        handle.components.set(SpatialDragTargetComponent(role: .chatResize(agentID: agentID, corner: corner)))
        handle.components.set(ViewAttachmentComponent(rootView: ResizeCornerAttachment(
            targetName: handle.name, corner: corner, cornerRadius: Self.chatCornerRadius, hitRects: rects, state: state
        )))
        return handle
    }

    // MARK: - Spatial 3D Drag Gesture

    private var rowMarkerGesture: some Gesture {
        SpatialEventGesture()
            .targetedToEntity(where: .has(GapCloserTarget.self))
            .updating($isRowMarkerPinching) { _, active, _ in active = true }
            .onChanged { value in
                guard let target = value.entity.components[GapCloserTarget.self] else { return }
                for event in value.gestureValue { updateRowMarkerPinch(event, marker: target.marker) }
            }
            .onEnded { value in
                if let target = value.entity.components[GapCloserTarget.self] {
                    for event in value.gestureValue where event.phase != .active {
                        updateRowMarkerPinch(event, marker: target.marker)
                    }
                }
                rig.rowMarkerPinch = nil
                rig.rowMarkerPress = nil
            }
    }

    private var rowMarkerTime: TimeInterval {
        #if DEBUG
        if let time = rig.rowMarkerTestTime { return time }
        #endif
        return CACurrentMediaTime()
    }

    private func updateRowMarkerPinch(_ event: SpatialEventCollection.Event, marker: RowMarkerPress.ID) {
        if event.phase == .active {
            guard rig.rowMarkerPinch == nil, marker == rig.gapClosers.visibleID else { return }
            #if DEBUG
            rig.rowMarkerTestTime = nil
            #endif
            rig.rowMarkerPinch = event.id
            rig.rowMarkerPress = RowMarkerPress(marker: marker, began: rowMarkerTime)
        } else if rig.rowMarkerPinch == event.id {
            if event.phase == .ended { releaseRowMarkerPress() }
            rig.rowMarkerPinch = nil
            rig.rowMarkerPress = nil
        }
    }

    private func releaseRowMarkerPress() {
        if let action = rig.rowMarkerPress?.advance(at: rowMarkerTime, matching: rig.gapClosers.visibleID) {
            performRowMarkerAction(action, popping: true)
            return
        }
        guard let action = rig.rowMarkerPress?.release(at: rowMarkerTime, matching: rig.gapClosers.visibleID) else { return }
        performRowMarkerAction(action)
    }

    private func performRowMarkerAction(_ action: RowMarkerPress.Action, popping: Bool = false) {
        switch action {
        case .close(let pair):
            turntableController.closeGap(pair)
        case .tile(let id):
            guard !turntableController.isTurntableManipulated else { return }
            if popping { rig.gapClosers.popTile(id) }
            tileRow(windowInRow: id.rowWindow)
        }
    }

    private var spatialDragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .targetedToEntity(where: .has(SpatialDragTargetComponent.self))
            .updating($isSpatialDragging) { _, dragging, _ in dragging = true }
            .onChanged { value in
                guard let target = value.entity.components[SpatialDragTargetComponent.self] else {
                    return
                }

                if !GatherGrabSurface.isSurface(value.entity) {
                    rig.gatherWindowPinch = nil
                }
                switch target.role {
                case .chatWindow(let agentID):
                    let motion = dragMotionSample(value)
                    dragChatWindow(
                        agentID: agentID, pinched: value.entity,
                        from: value.convert(value.startLocation3D, from: .local, to: rig.turntableRoot),
                        to: value.convert(value.location3D, from: .local, to: rig.turntableRoot)
                    )
                    recordWindowDrag(motion, pinched: value.entity)
                case .chatResize(let agentID, let corner):
                    resizeChatWindow(
                        agentID: agentID, corner: corner,
                        from: value.convert(value.startLocation3D, from: .local, to: rig.turntableRoot),
                        to: value.convert(value.location3D, from: .local, to: rig.turntableRoot)
                    )
                case .playgroundScene:
                    let room = model.playground.root
                    model.playground.moveRoomHandle(
                        value.entity,
                        from: value.convert(value.startLocation3D, from: .local, to: room),
                        to: value.convert(value.location3D, from: .local, to: room)
                    )
                case .spotlightHUD:
                    handleSpotlightHUDDrag(value: value)
                }
            }
            .onEnded { value in
                releaseSpatialDrag(
                    pinched: value.entity,
                    from: value.convert(value.startLocation3D, from: .local, to: rig.turntableRoot),
                    to: value.convert(value.location3D, from: .local, to: rig.turntableRoot),
                    motion: dragMotionSample(value)
                )
            }
    }

    private func canFocusFromGatherSurface(_ entity: Entity, agentID: String) -> Bool {
        rig.gatherLook.isGathering && entity.isActive
            && rig.gatherGrabSurfaces[agentID]?.owns(entity) == true
            && turntableController.window(for: agentID) != nil
    }

    /// A tap may focus its window. Momentum requires a drag that took it by the bar or gather surface.
    private func releaseSpatialDrag(
        pinched entity: Entity, from firstPoint: SIMD3<Float>, to currentPoint: SIMD3<Float>,
        motion: WindowDragMotion.Sample? = nil
    ) {
        let isSurface = GatherGrabSurface.isSurface(entity)
        let pinch = rig.gatherWindowPinch
        if isSurface, pinch?.entity !== entity { return }
        let release = isSurface && pinch?.phase != .dragged ? nil : motion.flatMap { windowDragRelease(at: $0, pinched: entity) }
        if release != nil { turntableController.moveHand(to: currentPoint) }
        let focused = isSurface && pinch?.phase == .pending
            && simd_distance(firstPoint, currentPoint) < GatherGrabSurface.pickUpDistance
        let agentID = focused ? pinch?.agentID : nil
        let focuses = agentID.map { canFocusFromGatherSurface(entity, agentID: $0) } ?? false
        finishSpatialDrag(release: release)
        if let agentID, focuses { bringForward(agentID) }
    }

    private func dragMotionSample(_ value: EntityTargetValue<DragGesture.Value>) -> WindowDragMotion.Sample {
        WindowDragMotion.Sample(position: value.convert(value.location3D, from: .local, to: .scene),
                                time: value.time.timeIntervalSinceReferenceDate)
    }

    private func recordWindowDrag(_ sample: WindowDragMotion.Sample, pinched entity: Entity) {
        guard rig.windowDragMotion?.entity === entity else { return }
        rig.windowDragMotion?.record(sample)
    }

    private func windowDragRelease(at sample: WindowDragMotion.Sample, pinched entity: Entity) -> SpatialTurntableController.WindowDragRelease? {
        guard rig.windowDragMotion?.entity === entity,
              case .chatWindow(let agentID) = rig.activeDrag,
              turntableController.window(for: agentID)?.activity == .dragging,
              let velocity = rig.windowDragMotion?.release(at: sample) else { return nil }
        return .init(agentID: agentID, velocity: velocity)
    }

    /// Lets go of whatever the drag held, when the hand opens or the system cancels the drag.
    private func finishSpatialDrag(committingSpace: Bool = true, release: SpatialTurntableController.WindowDragRelease? = nil) {
        // Every held window is released, including an earlier drag whose end never came.
        turntableController.endHandMoves(committingSpace: committingSpace, release: release)
        model.playground.releaseRoomHandles()
        switch rig.activeDrag {
        case .chatResize(let agentID):
            rig.chatPanelStates[agentID]?.heldResizeCorner = nil
            saveChatLayout()
        case .chatWindow: saveChatLayout()
        case .spotlightHUD:
            rig.agentBarVisibility.isDragging = false
            turntableController.saveSpotlightHUDOffset()
        case nil: break
        }
        rig.activeDrag = nil
        rig.gatherWindowPinch = nil
        rig.windowDragMotion = nil
        trackingCoordinator.isDraggingIndividualWindow = turntableController.isHoldingWindowByHand
    }

    /// Moves a window with the hand that pinched its bar or, during a gather, the surface in front
    /// of it. The points are in the turntable's space.
    private func dragChatWindow(
        agentID: String, pinched entity: Entity, from firstPoint: SIMD3<Float>, to currentPoint: SIMD3<Float>
    ) {
        let isGatherSurface = GatherGrabSurface.isSurface(entity)
        if isGatherSurface {
            if rig.gatherWindowPinch == nil {
                guard rig.activeDrag == nil, canFocusFromGatherSurface(entity, agentID: agentID) else { return }
                rig.gatherWindowPinch = GatherWindowPinch(entity: entity, agentID: agentID)
            }
            guard let pinch = rig.gatherWindowPinch, pinch.entity === entity, pinch.phase != .invalidated else { return }
            if pinch.phase == .pending {
                guard simd_distance(currentPoint, firstPoint) >= GatherGrabSurface.pickUpDistance else { return }
                rig.gatherWindowPinch?.phase = .dragged
            }
        }
        var isUnderWay = false
        if case .chatWindow(agentID) = rig.activeDrag { isUnderWay = true }
        // Nothing else moves the window while the hand has it. If it was let go meanwhile, the hand takes
        // it again from where it has got to.
        if !isUnderWay || turntableController.window(for: agentID)?.activity != .dragging {
            // On the gather surface, pick up where the hand crossed the threshold.
            let taken = isUnderWay || isGatherSurface ? currentPoint : firstPoint
            // Taken from where it is drawn: a peeking window's drawn place becomes its own (V4).
            guard turntableController.beginDrag(agentID: agentID, at: taken) else { return }
            rig.activeDrag = .chatWindow(agentID: agentID)
            rig.windowDragMotion = WindowDragMotion(entity: entity)
            trackingCoordinator.isDraggingIndividualWindow = true
            model.recordWindowInteraction(for: agentID)
        }
        turntableController.moveHand(to: currentPoint)
        if let held = turntableController.window(for: agentID) {
            rig.windowEntities.apply(held, from: turntableController)
        }
    }

    /// Resizes a window about its center, so the grabbed corner follows the hand and the chat
    /// lays itself out again at the new size. The points are in the turntable's space.
    private func resizeChatWindow(
        agentID: String, corner: ChatResizeCorner, from firstPoint: SIMD3<Float>, to currentPoint: SIMD3<Float>
    ) {
        var isUnderWay = false
        if case .chatResize(agentID) = rig.activeDrag { isUnderWay = true }
        if !isUnderWay || turntableController.window(for: agentID)?.activity != .resizing {
            guard turntableController.beginResize(agentID: agentID, corner: corner, at: isUnderWay ? currentPoint : firstPoint) else { return }
            rig.activeDrag = .chatResize(agentID: agentID)
            rig.chatPanelStates[agentID]?.heldResizeCorner = corner
            rig.windowDragMotion = nil
            trackingCoordinator.isDraggingIndividualWindow = true
            model.recordWindowInteraction(for: agentID)
        }
        turntableController.moveHand(to: currentPoint)
        resizeToHand()
    }

    /// Gives the window a hand resizes the size that has its corner under the hand, also while only
    /// the head moves.
    private func resizeToHand() {
        guard let (agentID, size) = turntableController.sizeInHand else { return }
        resizeChatWindow(agentID, to: size)
    }

    /// Gives a window `size`, or the smallest it can have, with its controls in their places around it.
    @discardableResult
    private func resizeChatWindow(_ agentID: String, to size: CGSize) -> Bool {
        guard let container = rig.chatPanelEntities[agentID], let state = rig.chatPanelStates[agentID] else { return false }
        var minimum = Self.minimumChatWindowSize
        // The strip of tabs stays clear of the handles at the corners, however many tabs there are.
        if agentID == VisionAppModel.settingsWindowKey { minimum.height = max(minimum.height, VisionSettingsTabStrip.height + 88) }
        let resized = CGSize(width: max(minimum.width, size.width), height: max(minimum.height, size.height))
        if state.size != resized {
            state.size = resized
            layOutChatWindowControls(in: container, agentID: agentID, size: resized)
        }
        return true
    }

    /// A circle pinch can open search until it has moved far enough to take the bar.
    private func handleAgentBarCirclePinch(hand: SIMD3<Float>, grip: SIMD3<Float>, ended: Bool) -> Bool {
        if case .spotlightHUD = rig.activeDrag {} else {
            guard simd_distance(hand, grip) >= SearchListDrop.pickUpDistance else { return false }
        }
        moveAgentBar(hand: hand, grip: grip)
        if ended { finishSpatialDrag() }
        return true
    }

    private func handleSpotlightHUDDrag(value: EntityTargetValue<DragGesture.Value>) {
        guard rig.agentBarVisibility.controlsAreInteractive else { return }
        // Measured in the space the head is tracked in, where the bar's frame sits, so the bar stays
        // with the hand however the head or Forward moves during the drag.
        func trackedPoint(_ point: Point3D) -> SIMD3<Float> {
            let local = value.convert(point, from: .local, to: rig.hudHead)
            let tracked = rig.hudHead.transform.matrix * SIMD4(local, 1)
            return SIMD3(tracked.x, tracked.y, tracked.z)
        }
        moveAgentBar(hand: trackedPoint(value.location3D), grip: trackedPoint(value.startLocation3D))
    }

    /// Carries the Agent Bar with a hand now at `hand` that took hold at `grip`, both in the space
    /// the head is tracked in.
    private func moveAgentBar(hand: SIMD3<Float>, grip: SIMD3<Float>) {
        if case .spotlightHUD = rig.activeDrag {} else {
            // Picked up where it is drawn, it moves with the hand from there.
            guard rig.searchListDrop.pickUp(handMoved: simd_distance(hand, grip)) else { return }
            rig.activeDrag = .spotlightHUD(startBar: agentBarWorldPosition, startGesturePoint: hand)
            rig.agentBarVisibility.isDragging = true
        }
        guard case .spotlightHUD(let startBar, let startGesturePoint) = rig.activeDrag else { return }
        let target = startBar + hand - startGesturePoint
        let head = trackingCoordinator.headTransform.columns.3
        let away = target - SIMD3(head.x, head.y, head.z)
        let radius = hypot(away.x, away.z)
        guard radius > 1e-3 else { return }
        // The bar's direction from the head is Forward at once, with a fresh history and no dwell;
        // its distance and height are kept for Forward to carry it round later.
        rig.generalForward.reset(to: atan2(away.x, -away.z))
        turntableController.setSpotlightHUDOffset(
            SIMD3(0, away.y, -radius), bottomSafeArea: activeSafeArea.bottom, headUp: safeAreaHeadUp
        )
        rig.hudHead.transform = Transform(matrix: agentBarFrame)
        applySceneTransforms()
    }

    // MARK: - Spotlight Selection & Pending Focus

    private func handleSpotlightSelect(_ agent: Agent) {
        model.openAgent(agent)
        turntableController.syncOpenWindows(
            agentIDs: model.openWindowKeys,
            headTransform: trackingCoordinator.headTransform
        )
        syncChatPanelEntities()
        turntableController.focusWindow(
            agentID: agent.id,
            headTransform: trackingCoordinator.headTransform
        )
    }

    private func consumePendingFocusIfNeeded() {
        guard rig.hasArrangedWindows, let agentID = model.pendingFocusAgentID else { return }
        turntableController.syncOpenWindows(
            agentIDs: model.openWindowKeys,
            headTransform: trackingCoordinator.headTransform
        )
        syncChatPanelEntities()
        turntableController.focusWindow(
            agentID: agentID,
            headTransform: trackingCoordinator.headTransform
        )
        model.pendingFocusAgentID = nil
    }
}

// MARK: - RealityKit Attachment Views

/// Sizes of the controls under a chat window, in meters.
enum ChatWindowControlLayout {
    static let barWidth: Float = 0.11
    /// The stroke of the window bar and the corner resize curves, and the diameter of the resting
    /// button dots.
    static let strokeWidth: Float = 0.009
    /// From the window's edge to the middle of the bar's stroke and of the resize curves' stroke.
    static let controlGap: Float = 0.012
    /// From the end of the bar to the middle of a button dot.
    static let buttonOffset: Float = 0.022
    /// In front of the window, so the controls are what the eyes and hands reach.
    static let frontOffset: Float = 0.008
    /// The flame burns just behind the window.
    static let flameBackOffset: Float = 0.001
    /// From the window's top edge to the bottom of its floating title.
    static let titleGap: Float = 0.006
    /// The title's two lines, in points.
    static let titleHeight: CGFloat = 120
    /// From the window's top edge to the title's, in meters.
    static let titleTop = titleGap + Float(titleHeight) / 1360

    /// Coordinates in attachment points relative to the center of the control, with y down.
    static let closeTarget = CGRect(x: -38, y: -16, width: 57, height: 60)
    static let barTarget = CGRect(x: -84, y: -15, width: 168, height: 70)
    static let reloadTarget = CGRect(x: -20, y: -20, width: 40, height: 40)
    static let reloadContentEdge: CGFloat = -16

    /// An exterior L and the small cutout at the tip of the rounded window corner. The legs
    /// leave the content rectangle clear. The cutout ends before the rounded window itself.
    static func resizeTargetRects(_ corner: ChatResizeCorner, radius: CGFloat) -> [CGRect] {
        let cutout = radius / 4
        let rects = [
            CGRect(x: radius, y: 0, width: 40, height: radius + 44),
            CGRect(x: 0, y: radius, width: radius, height: 44),
            CGRect(x: radius - cutout, y: radius - cutout, width: cutout, height: cutout),
        ]
        return corner == .bottomTrailing ? rects : rects.map {
            CGRect(x: -$0.maxX, y: $0.minY, width: $0.width, height: $0.height)
        }
    }

    static func collider(_ rect: CGRect) -> ShapeResource {
        let ppm = ImmersiveSpotlightHUD.pointsPerMeter
        return .generateBox(size: SIMD3(Float(rect.width) / ppm, Float(rect.height) / ppm, 0.012))
            .offsetBy(translation: SIMD3(Float(rect.midX) / ppm, -Float(rect.midY) / ppm, 0))
    }
}

/// A chat window's flame, mounted behind its panel.
private struct ImmersiveChatFlameAttachment: View {
    let model: VisionAppModel
    let agentID: String
    let state: ImmersiveChatPanelState
    let cornerRadius: CGFloat

    var body: some View {
        ChatWindowFlame(state: model.flameState(for: agentID), windowSize: state.size, cornerRadius: cornerRadius)
    }
}

/// Chat panel view mounted on each 3D window entity in `turntableRoot`.
private struct ImmersiveChatPanelAttachment: View {
    let model: VisionAppModel
    let agentID: String
    let state: ImmersiveChatPanelState
    let popoverHost: ComposerPopoverHost
    let cornerRadius: CGFloat
    let captureProbe: SharedWindowViewProbe

    var body: some View {
        // Coming out of its indicator, the window grows out of the indicator's flag.
        IndicatorMorphFrame(
            progress: state.morph,
            flagSize: state.morphFlagSize,
            windowSize: state.size,
            direction: state.morphDirection,
            name: model.displayName(for: agentID),
            accent: PeripheralIndicatorBubble.accentColor(for: model.flameState(for: agentID)),
            cornerRadius: cornerRadius,
            isMorphing: state.morph < 1
        ) {
            VisionAgentChatContentView(
                model: model,
                agentID: agentID,
                reloadRequests: state.reloadRequests,
                captureProbe: captureProbe
            )
            .frame(width: state.size.width, height: state.size.height)
            .sharedWindowCaptureProbe(captureProbe)
            .coordinateSpace(.named(ComposerPopoverHost.coordinateSpace))
            .environment(\.composerPopoverHost, popoverHost)
            .glassBackgroundEffect()
            .overlay(alignment: .topLeading) {
                if let popover = state.popover {
                    ImmersiveChatPopoverCard(
                        popover: popover, windowSize: state.size, onDismiss: popoverHost.dismiss,
                        onFrame: { state.popoverCardFrame = $0 }
                    )
                    .id(popover.id)
                    // It stands in front of the surface the window is dragged by.
                    .allowsHitTesting(!state.isGathering)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .simultaneousGesture(
            TapGesture().onEnded {
                model.recordWindowInteraction(for: agentID)
            }
        )
    }
}

/// The window's title, floating just above it with nothing behind it. It is inset from each side
/// by the window's corner radius, so it lines up with where the window's straight top edge starts.
private struct ImmersiveChatTitleAttachment: View {
    let model: VisionAppModel
    let agentID: String
    let state: ImmersiveChatPanelState
    let inset: CGFloat

    var body: some View {
        HStack(alignment: .bottom, spacing: 12) {
            ChatWindowTitle(model: model, agentID: agentID)
            Spacer(minLength: 0)
            ChatUsagePie(model: model, agentID: agentID)
        }
        .frame(
            width: max(0, state.size.width - 2 * inset),
            height: ChatWindowControlLayout.titleHeight,
            alignment: .bottomLeading
        )
    }
}

/// A browser window's page, mounted on its 3D window entity in `turntableRoot`.
private struct ImmersiveBrowserPanelAttachment: View {
    let model: VisionAppModel
    let windowKey: String
    let page: BrowserPage
    let state: ImmersiveChatPanelState
    let cornerRadius: CGFloat

    var body: some View {
        // Coming out of its indicator, the window grows out of the indicator's tab.
        IndicatorMorphFrame(
            progress: state.morph,
            flagSize: state.morphFlagSize,
            windowSize: state.size,
            isMorphing: state.morph < 1,
            outline: { scale in
                BrowserTabShape(
                    direction: state.morphDirection, progress: CGFloat(state.morph), scale: scale, cornerRadius: cornerRadius
                )
            },
            look: { shape, scale in
                BrowserTabBackground(page: page, shape: shape)
                BrowserTabLabel(page: page, scale: scale)
            }
        ) {
            BrowserPanelView(page: page)
                .frame(width: state.size.width, height: state.size.height)
                .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
                .glassBackgroundEffect(in: .rect(cornerRadius: cornerRadius, style: .continuous))
        }
        .simultaneousGesture(
            TapGesture().onEnded {
                model.recordWindowInteraction(for: windowKey)
            }
        )
    }
}

/// A browser window's title, floating above it like a chat window's.
private struct ImmersiveBrowserTitleAttachment: View {
    let page: BrowserPage
    let state: ImmersiveChatPanelState
    let inset: CGFloat

    var body: some View {
        BrowserWindowTitle(page: page)
            .frame(
                width: max(0, state.size.width - 2 * inset),
                height: ChatWindowControlLayout.titleHeight,
                alignment: .bottomLeading
            )
    }
}

/// Settings, mounted on its 3D window entity in `turntableRoot`: the same Settings as outside.
private struct ImmersiveSettingsPanel: View {
    let model: VisionAppModel
    let state: ImmersiveChatPanelState
    let cornerRadius: CGFloat
    let scalingHeadPreview: WindowScalingHeadPreview

    var body: some View {
        IndicatorMorphFrame(
            progress: state.morph,
            flagSize: state.morphFlagSize,
            windowSize: state.size,
            direction: state.morphDirection,
            name: model.displayName(for: VisionAppModel.settingsWindowKey),
            accent: PeripheralIndicatorBubble.accentColor(for: .none),
            cornerRadius: cornerRadius,
            isMorphing: state.morph < 1
        ) {
            SettingsView(store: model.store, showing: Binding(
                get: { model.isSettingsFloating },
                set: { if !$0 { model.closeFloatingSettings() } }
            ), windowDrawsTabs: true, scalingHeadPreview: scalingHeadPreview)
            .frame(width: state.size.width, height: state.size.height)
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
            .glassBackgroundEffect(in: .rect(cornerRadius: cornerRadius, style: .continuous))
        }
    }
}

/// The title floating above Settings, like a chat window's.
private struct ImmersiveSettingsTitle: View {
    let model: VisionAppModel
    let state: ImmersiveChatPanelState
    let inset: CGFloat

    var body: some View {
        Text(model.displayName(for: VisionAppModel.settingsWindowKey))
            .font(ChatWindowTitle.nameFont)
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.45), radius: 3)
            .frame(
                width: max(0, state.size.width - 2 * inset),
                height: ChatWindowControlLayout.titleHeight,
                alignment: .bottomLeading
            )
    }
}

/// A popover drawn in front of the chat window, above the button it belongs to, as a presented
/// popover would be. Looking and tapping anywhere else in the window closes it.
private struct ImmersiveChatPopoverCard: View {
    let popover: ImmersiveChatPopover
    let windowSize: CGSize
    let onDismiss: () -> Void
    let onFrame: (CGRect) -> Void

    @State private var cardSize: CGSize = .zero
    private static let margin: CGFloat = 12
    private static let arrowGap: CGFloat = 10

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(.rect)
                .onTapGesture(perform: onDismiss)
            popover.content
                .environment(\.composerPopoverRoom, CGSize(
                    width: windowSize.width - 2 * Self.margin,
                    height: max(0, popover.source.minY - Self.arrowGap - Self.margin)
                ))
                .fixedSize()
                .glassBackgroundEffect(in: .rect(cornerRadius: 24, style: .continuous))
                .onGeometryChange(for: CGSize.self) { $0.size } action: { cardSize = $0 }
                .offset(x: cardOrigin.x, y: cardOrigin.y)
                .offset(z: 24)
                .opacity(cardSize == .zero ? 0 : 1)
        }
        .frame(width: windowSize.width, height: windowSize.height)
        .onChange(of: CGRect(origin: cardOrigin, size: cardSize), initial: true) { _, frame in
            onFrame(frame)
        }
        .pressedInUITests(as: "Dismiss presented composer popover", onDismiss)
    }

    /// Above the button and centered on it where the window has room, inside the window.
    private var cardOrigin: CGPoint {
        let x = min(max(Self.margin, popover.source.midX - cardSize.width / 2),
                    windowSize.width - cardSize.width - Self.margin)
        let y = max(Self.margin, popover.source.minY - Self.arrowGap - cardSize.height)
        return CGPoint(x: x, y: y)
    }
}

/// A shared set of attachment-local hit rectangles, centered on the renderer's origin.
private enum WindowControlHitShape: Shape {
    case rectangles([CGRect])
    case reload

    func path(in rect: CGRect) -> Path {
        switch self {
        case .rectangles(let areas):
            return Path { path in
                for area in areas {
                    path.addRect(area.offsetBy(dx: rect.midX, dy: rect.midY))
                }
            }
        case .reload:
            return Circle().path(in: rect).intersection(Path(CGRect(
                x: rect.minX, y: rect.midY + ChatWindowControlLayout.reloadContentEdge,
                width: rect.width, height: rect.height
            )))
        }
    }
}

private struct ResizeCornerAttachment: View {
    let targetName: String
    let corner: ChatResizeCorner
    let cornerRadius: CGFloat
    let hitRects: [CGRect]
    let state: ImmersiveChatPanelState
    #if DEBUG
    @State private var testPhase: HoverEffectPhaseOverride?
    #endif

    var body: some View {
        let held = state.heldResizeCorner == corner
        #if DEBUG
        let phase = held ? .active : testPhase
        #else
        let phase: HoverEffectPhaseOverride? = held ? .active : nil
        #endif
        let diameter = 2 * hitRects.reduce(CGFloat.zero) { extent, rect in
            max(extent, abs(rect.minX), abs(rect.maxX), rect.maxY)
        }
        let ppm = CGFloat(ImmersiveSpotlightHUD.pointsPerMeter)
        let radius = cornerRadius + CGFloat(ChatWindowControlLayout.controlGap) * ppm
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let start = Angle.degrees(corner == .bottomTrailing ? 0 : 90)
            let arc = Path { path in
                path.addArc(center: center, radius: radius, startAngle: start,
                            endAngle: start + .degrees(90), clockwise: false)
            }
            context.stroke(arc, with: .color(.white),
                           style: StrokeStyle(lineWidth: CGFloat(ChatWindowControlLayout.strokeWidth) * ppm, lineCap: .round))
        }
        .frame(width: diameter, height: diameter)
        .contentShape(.hoverEffect, WindowControlHitShape.rectangles(hitRects))
        .hoverEffect(
            ContentHoverEffect.hoverEffect { effect, active, _ in
                effect.animation(.easeInOut(duration: 0.2)) { $0.opacity(active ? 1 : 0) }
            }
            .hoverEffectPhaseOverride(phase)
        )
        .accessibilityHidden(true)
        #if DEBUG
        .pressedInUITests(as: "Reveal \(targetName)") { testPhase = .active }
        .pressedInUITests(as: "Hide \(targetName)") { testPhase = .inactive }
        #endif
    }
}

/// A button beside a window's bar, like the standard window close button: a small white dot the
/// width of the bar's stroke that grows and shows its symbol while it is looked at.
private struct ChatWindowControlButton: View {
    /// The resting dot, in points.
    static let dotDiameter = CGFloat(ChatWindowControlLayout.strokeWidth * ImmersiveSpotlightHUD.pointsPerMeter)
    /// The dot while it is looked at.
    static let hoverDiameter: CGFloat = 28
    let systemImage: String
    let accessibilityLabel: String
    var isClose = false
    let action: () -> Void

    private var target: CGRect {
        isClose ? ChatWindowControlLayout.closeTarget : ChatWindowControlLayout.reloadTarget
    }

    private var hitShape: WindowControlHitShape {
        isClose ? .rectangles([target]) : .reload
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(.white)
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.black.opacity(0.8))
                    .hoverEffect { effect, isActive, _ in
                        effect.opacity(isActive ? 1 : 0)
                    }
            }
            .frame(width: Self.hoverDiameter, height: Self.hoverDiameter)
            .hoverEffect { effect, isActive, _ in
                effect
                    .animation(.easeOut(duration: 0.15)) {
                        $0.scaleEffect(isActive ? 1 : Self.dotDiameter / Self.hoverDiameter)
                    }
            }
            .frame(width: 2 * max(abs(target.minX), target.maxX),
                   height: 2 * max(abs(target.minY), target.maxY))
            .contentShape(hitShape)
            .contentShape(.hoverEffect, hitShape)
            .hoverEffectGroup()
        }
        // A style of its own, so the system's button highlight is not drawn around the whole
        // target; the dot's own effects show the gaze.
        .buttonStyle(DotButtonStyle())
        .accessibilityLabel(accessibilityLabel)
        .pressedInUITests(as: accessibilityLabel, action)
    }

    private struct DotButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
        }
    }
}

private extension Entity {
    func addAttachment(named name: String, _ view: some View) {
        let entity = Entity()
        entity.name = name
        entity.components.set(ViewAttachmentComponent(rootView: view))
        addChild(entity)
    }
}
