import QuartzCore
import RealityKit
import SwiftUI
import simd

/// Identifies which draggable spatial target a RealityKit grab handle controls.
private struct SpatialDragTargetComponent: Component {
    enum Role: Equatable, Sendable {
        case chatWindow(agentID: String)
        case spotlightHUD
    }

    let role: Role
}

/// Active drag baseline captured at the start of a 3D drag gesture.
private enum ActiveSpatialDrag {
    case chatWindow(agentID: String, startLocalPosition: SIMD3<Float>, startGesturePoint: SIMD3<Float>)
    case spotlightHUD(startOffset: SIMD3<Float>, startGesturePoint: SIMD3<Float>)
}

/// One off-screen indicator and the entity that carries it.
@MainActor
private struct IndicatorEntity {
    let entity: Entity
    let model: PeripheralIndicatorModel
}

/// Mutable RealityKit scene graph holder kept in `@State` across SwiftUI view updates.
@MainActor
private final class ImmersiveSceneRig {
    /// Follows the head lazily; the agent finder and the indicators ride on it.
    let lazyHead = Entity()
    var headFollower = LazyHeadFollower()
    let turntableRoot = Entity()
    let spotlightContainer = Entity()
    var chatPanelEntities: [String: Entity] = [:]
    var indicatorEntities: [String: IndicatorEntity] = [:]
    var indicatorAnimator = PeripheralIndicatorAnimator()
    var indicatorTargets: [String: PeripheralIndicatorTarget] = [:]
    var updateSubscription: EventSubscription?
    var hasArrangedWindows = false
    var activeDrag: ActiveSpatialDrag?

    /// The panels' views hold the workspace's state, which holds this rig: without letting go of
    /// them here, each visit would keep its whole scene alive.
    func tearDown() {
        updateSubscription?.cancel()
        updateSubscription = nil
        for root in [lazyHead, turntableRoot, spotlightContainer] {
            for child in Array(root.children) { release(child) }
            root.removeFromParent()
        }
        chatPanelEntities = [:]
        indicatorEntities = [:]
        indicatorTargets = [:]
        indicatorAnimator = PeripheralIndicatorAnimator()
        headFollower.reset()
        activeDrag = nil
    }

    private func release(_ entity: Entity) {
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

    private static let chatWindowSize = CGSize(width: 680, height: 760)
    private static let chatHaloWidth: CGFloat = 76
    private static let chatHandleYOffset: Float = -0.345
    /// The HUD's grab handle sits just under its search field.
    private static let spotlightHandleYOffset = -Float(
        ImmersiveSpotlightHUD.fieldHeight / 2 + ImmersiveSpotlightHUD.handleGap / 2
    ) / ImmersiveSpotlightHUD.pointsPerMeter
    private static let indicatorDistance: Float = 1.0
    /// What each panel covers around its center in meters, with its halo and grab handle.
    private static let chatPanelExtents = (lower: SIMD2<Float>(-0.31, -0.36), upper: SIMD2<Float>(0.31, 0.34))
    /// The HUD covers its field and the list under it.
    private static let spotlightPanelExtents = (
        lower: SIMD2<Float>(
            -Float(ImmersiveSpotlightHUD.width / 2),
            -Float(ImmersiveSpotlightHUD.fieldHeight / 2 + ImmersiveSpotlightHUD.listHeight)
        ) / ImmersiveSpotlightHUD.pointsPerMeter,
        upper: SIMD2<Float>(
            Float(ImmersiveSpotlightHUD.width / 2),
            Float(ImmersiveSpotlightHUD.fieldHeight / 2)
        ) / ImmersiveSpotlightHUD.pointsPerMeter
    )

    var body: some View {
        RealityView { content in
            setupScene(in: content)
        } update: { _ in
            syncChatPanelEntities()
            applySceneTransforms()
        }
        .gesture(spatialDragGesture)
        .onAppear {
            model.isImmersiveActive = true
            trackingCoordinator.onTwoHandGrab = { event in
                handleTwoHandGrab(event)
            }
            trackingCoordinator.start()
        }
        .onDisappear {
            trackingCoordinator.stop()
            trackingCoordinator.onTwoHandGrab = nil
            turntableController.windows = []
            rig.tearDown()
            model.isImmersiveActive = false
        }
        .onChange(of: model.openChatIDs) { _, newIDs in
            guard rig.hasArrangedWindows else { return }
            turntableController.syncOpenWindows(
                agentIDs: newIDs,
                headTransform: trackingCoordinator.headTransform
            )
            syncChatPanelEntities()
        }
        .onChange(of: model.pendingFocusAgentID) { _, _ in
            consumePendingFocusIfNeeded()
        }
    }

    // MARK: - Scene Assembly

    private func setupScene(in content: RealityViewContent) {
        rig.turntableRoot.name = "turntable-root"
        content.add(rig.turntableRoot)

        rig.lazyHead.name = "lazy-head"
        // Hidden until the head is found, so nothing shows at the floor first.
        rig.lazyHead.isEnabled = false
        content.add(rig.lazyHead)

        // Spotlight HUD riding on the lazy head (stays at relative dragged offset; ignores turntable rotation).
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
                    onRotateTurntableStep: { rotateTurntable(by: $0) }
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
        rig.spotlightContainer.addChild(spotlightHandle)
        rig.lazyHead.addChild(rig.spotlightContainer)

        applySceneTransforms()

        rig.updateSubscription?.cancel()
        rig.updateSubscription = content.subscribe(to: SceneEvents.Update.self) { event in
            handleFrameUpdate(deltaTime: Float(event.deltaTime))
        }
    }

    // MARK: - Frame Update Loop

    private func handleFrameUpdate(deltaTime: Float) {
        trackingCoordinator.isDraggingIndividualWindow = (turntableController.draggingWindowAgentID != nil)
        trackingCoordinator.pollFrame(atTimestamp: CACurrentMediaTime())

        if !rig.hasArrangedWindows {
            // Wait for the head, so the windows open around where the user is and is looking.
            guard trackingCoordinator.hasHeadPose else { return }
            arrangeWindowsOnEntry()
        }
        followHead(deltaTime: deltaTime)
        turntableController.step(deltaTime: deltaTime)
        applySceneTransforms()
        updatePeripheralIndicators(deltaTime: deltaTime)
    }

    private func handleTwoHandGrab(_ event: TwoHandGrabEvent) {
        let head = trackingCoordinator.headTransform
        switch event {
        case .began:
            // A grab already held while the space opens would undo the first layout.
            guard rig.hasArrangedWindows else { return }
            turntableController.beginTwoHandGrab(headTransform: head)
        case .changed(let rotation, let separationScale):
            turntableController.updateTwoHandGrab(
                rotation: rotation,
                separationScale: separationScale,
                headTransform: head
            )
        case .ended(let releaseAngularVelocity):
            turntableController.endTwoHandGrab(releaseAngularVelocity: releaseAngularVelocity)
        }
    }

    /// Eases the lazy head toward the tracked head.
    private func followHead(deltaTime: Float) {
        guard trackingCoordinator.hasHeadPose else { return }
        let transform = rig.headFollower.step(toward: trackingCoordinator.headTransform, deltaTime: deltaTime)
        rig.lazyHead.transform = Transform(matrix: transform)
        rig.lazyHead.isEnabled = true
    }

    /// Where the HUD and indicators are placed from: the lazy head once it has started.
    private var lazyHeadTransform: simd_float4x4 {
        rig.headFollower.transform ?? trackingCoordinator.headTransform
    }

    private func rotateTurntable(by deltaYaw: Float) {
        turntableController.applyManualTurntableDelta(
            deltaYaw,
            headTransform: trackingCoordinator.headTransform
        )
    }

    private func arrangeWindowsOnEntry() {
        turntableController.arrangeAroundHead(
            agentIDs: model.openChatIDsByRecentUse,
            headTransform: trackingCoordinator.headTransform
        )
        // The most recently used chat is already in front.
        model.pendingFocusAgentID = nil
        rig.hasArrangedWindows = true
        syncChatPanelEntities()
    }

    private func applySceneTransforms() {
        rig.turntableRoot.position = turntableController.turntableOrigin
        rig.turntableRoot.orientation = simd_quatf(
            angle: turntableController.turntableYaw,
            axis: SIMD3<Float>(0, 1, 0)
        )
        let offset = turntableController.spotlightHUDOffset
        rig.spotlightContainer.position = offset
        rig.spotlightContainer.orientation = Self.orientationFacingHead(from: offset)

        for window in turntableController.windows {
            guard let entity = rig.chatPanelEntities[window.agentID] else { continue }
            entity.position = window.localPosition
            entity.orientation = simd_quatf(angle: window.localYaw, axis: SIMD3<Float>(0, 1, 0))
        }
    }

    /// Turns a panel at a head-space position so its front faces the head.
    private static func orientationFacingHead(from position: SIMD3<Float>) -> simd_quatf {
        let angles = HeadSpace.angles(of: position)
        return simd_quatf(angle: -angles.x, axis: SIMD3(0, 1, 0))
            * simd_quatf(angle: angles.y, axis: SIMD3(1, 0, 0))
    }

    // MARK: - Off-Screen Indicators

    /// Laid out from the lazy head they ride on, so they follow the head the same way the HUD does.
    private func updatePeripheralIndicators(deltaTime: Float) {
        let head = lazyHeadTransform
        let offset = turntableController.spotlightHUDOffset
        let agentList = SpatialPanel(
            transform: head * Transform(rotation: Self.orientationFacingHead(from: offset), translation: offset).matrix,
            lower: Self.spotlightPanelExtents.lower,
            upper: Self.spotlightPanelExtents.upper
        )
        let windows = turntableController.windows.map { window in
            PeripheralWindowInput(
                agentID: window.agentID,
                panel: SpatialPanel(
                    transform: turntableController.turntableWorldTransform * Transform(
                        rotation: simd_quatf(angle: window.localYaw, axis: SIMD3(0, 1, 0)),
                        translation: window.localPosition
                    ).matrix,
                    lower: Self.chatPanelExtents.lower,
                    upper: Self.chatPanelExtents.upper
                )
            )
        }
        let targets = PeripheralIndicatorLayout.layout(
            windows: windows,
            agentList: agentList,
            headTransform: head,
            previous: rig.indicatorTargets
        )
        rig.indicatorTargets = Dictionary(uniqueKeysWithValues: targets.map { ($0.agentID, $0) })
        rig.indicatorAnimator.step(toward: targets, deltaTime: deltaTime)

        for (agentID, indicator) in rig.indicatorEntities where rig.indicatorAnimator.items[agentID] == nil {
            indicator.entity.removeFromParent()
            rig.indicatorEntities[agentID] = nil
        }
        for (agentID, item) in rig.indicatorAnimator.items {
            let indicator = rig.indicatorEntities[agentID] ?? makeIndicatorEntity(for: agentID, side: item.side)
            if indicator.model.side != item.side { indicator.model.side = item.side }
            let position = HeadSpace.point(at: item.drawnAngles, distance: Self.indicatorDistance)
            indicator.entity.position = position
            indicator.entity.orientation = Self.orientationFacingHead(from: position)
            indicator.entity.components.set(OpacityComponent(opacity: item.opacity))
        }
    }

    private func makeIndicatorEntity(for agentID: String, side: PeripheralEdgeSide) -> IndicatorEntity {
        let indicator = IndicatorEntity(entity: Entity(), model: PeripheralIndicatorModel(side: side))
        indicator.entity.name = "indicator-\(agentID)"
        indicator.entity.components.set(
            ViewAttachmentComponent(
                rootView: PeripheralIndicatorBubble(
                    model: model,
                    agentID: agentID,
                    indicator: indicator.model,
                    onTap: {
                        turntableController.focusWindow(
                            agentID: agentID,
                            headTransform: trackingCoordinator.headTransform
                        )
                    }
                )
            )
        )
        rig.lazyHead.addChild(indicator.entity)
        rig.indicatorEntities[agentID] = indicator
        return indicator
    }

    // MARK: - Chat Panel Entities

    private func syncChatPanelEntities() {
        let activeIDs = Set(turntableController.windows.map(\.agentID))

        for (agentID, entity) in rig.chatPanelEntities where !activeIDs.contains(agentID) {
            entity.removeFromParent()
            rig.chatPanelEntities.removeValue(forKey: agentID)
        }

        for window in turntableController.windows {
            if let existing = rig.chatPanelEntities[window.agentID] {
                existing.position = window.localPosition
                existing.orientation = simd_quatf(angle: window.localYaw, axis: SIMD3<Float>(0, 1, 0))
                continue
            }

            let container = Entity()
            container.name = "chat-panel-\(window.agentID)"
            container.position = window.localPosition
            container.orientation = simd_quatf(angle: window.localYaw, axis: SIMD3<Float>(0, 1, 0))

            let panelAttachment = Entity()
            panelAttachment.name = "chat-attachment-\(window.agentID)"
            panelAttachment.components.set(
                ViewAttachmentComponent(
                    rootView: ImmersiveChatPanelAttachment(
                        model: model,
                        agentID: window.agentID,
                        panelSize: Self.chatWindowSize,
                        haloWidth: Self.chatHaloWidth,
                        // Not the whole workspace: the chat page keeps its closures for a while.
                        onClose: { [model, agentID = window.agentID] in
                            model.closeChatWindow(for: agentID)
                        }
                    )
                )
            )
            container.addChild(panelAttachment)

            let grabHandle = makeGrabHandleEntity(
                name: "chat-grab-handle-\(window.agentID)",
                width: 0.24,
                role: .chatWindow(agentID: window.agentID)
            )
            grabHandle.position = SIMD3<Float>(0, Self.chatHandleYOffset, 0.008)
            container.addChild(grabHandle)

            rig.turntableRoot.addChild(container)
            rig.chatPanelEntities[window.agentID] = container
        }
    }

    private func makeGrabHandleEntity(
        name: String,
        width: Float,
        role: SpatialDragTargetComponent.Role
    ) -> ModelEntity {
        let height: Float = 0.016
        let depth: Float = 0.014
        let mesh = MeshResource.generateBox(
            size: SIMD3<Float>(width, height, depth),
            cornerRadius: height * 0.5
        )
        var material = SimpleMaterial()
        material.color = .init(tint: .init(white: 0.92, alpha: 0.72))
        material.roughness = .float(0.35)
        material.metallic = .float(0.1)

        let handle = ModelEntity(mesh: mesh, materials: [material])
        handle.name = name
        // Generous hit-target box for effortless gaze-and-pinch grabbing.
        handle.components.set(
            CollisionComponent(
                shapes: [.generateBox(size: SIMD3<Float>(width + 0.04, 0.055, 0.045))]
            )
        )
        handle.components.set(InputTargetComponent(allowedInputTypes: .all))
        handle.components.set(HoverEffectComponent())
        handle.components.set(SpatialDragTargetComponent(role: role))
        return handle
    }

    // MARK: - Spatial 3D Drag Gesture

    private var spatialDragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .targetedToAnyEntity()
            .onChanged { value in
                guard let target = value.entity.components[SpatialDragTargetComponent.self] else {
                    return
                }

                switch target.role {
                case .chatWindow(let agentID):
                    handleChatWindowDrag(agentID: agentID, value: value)
                case .spotlightHUD:
                    handleSpotlightHUDDrag(value: value)
                }
            }
            .onEnded { _ in
                rig.activeDrag = nil
                turntableController.draggingWindowAgentID = nil
                trackingCoordinator.isDraggingIndividualWindow = false
            }
    }

    private func handleChatWindowDrag(
        agentID: String,
        value: EntityTargetValue<DragGesture.Value>
    ) {
        let currentPoint = value.convert(value.location3D, from: .local, to: rig.turntableRoot)

        switch rig.activeDrag {
        case .chatWindow(let activeID, let startPos, let startGesturePoint) where activeID == agentID:
            let delta = currentPoint - startGesturePoint
            turntableController.moveWindow(agentID: agentID, toLocalPosition: startPos + delta, headTransform: trackingCoordinator.headTransform)
            applySceneTransforms()

        default:
            guard let window = turntableController.window(for: agentID) else { return }
            let startGesturePoint = value.convert(
                value.startLocation3D,
                from: .local,
                to: rig.turntableRoot
            )
            rig.activeDrag = .chatWindow(
                agentID: agentID,
                startLocalPosition: window.localPosition,
                startGesturePoint: startGesturePoint
            )
            turntableController.draggingWindowAgentID = agentID
            trackingCoordinator.isDraggingIndividualWindow = true
            model.recordWindowInteraction(for: agentID)

            let delta = currentPoint - startGesturePoint
            turntableController.moveWindow(agentID: agentID, toLocalPosition: window.localPosition + delta, headTransform: trackingCoordinator.headTransform)
            applySceneTransforms()
        }
    }

    private func handleSpotlightHUDDrag(value: EntityTargetValue<DragGesture.Value>) {
        // Measured in the lazy head's space, where the offset applies. If the head moves during the
        // drag, the HUD stays with the hand.
        func headPoint(_ point: Point3D) -> SIMD3<Float> {
            value.convert(point, from: .local, to: rig.lazyHead)
        }
        if case .spotlightHUD = rig.activeDrag {} else {
            rig.activeDrag = .spotlightHUD(
                startOffset: turntableController.spotlightHUDOffset,
                startGesturePoint: headPoint(value.startLocation3D)
            )
        }
        guard case .spotlightHUD(let startOffset, let startGesturePoint) = rig.activeDrag else { return }
        turntableController.setSpotlightHUDOffset(
            startOffset + headPoint(value.location3D) - startGesturePoint
        )
        applySceneTransforms()
    }

    // MARK: - Spotlight Selection & Pending Focus

    private func handleSpotlightSelect(_ agent: Agent) {
        model.openAgent(agent)
        turntableController.syncOpenWindows(
            agentIDs: model.openChatIDs,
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
            agentIDs: model.openChatIDs,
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

/// Chat panel view mounted on each 3D window entity in `turntableRoot`.
private struct ImmersiveChatPanelAttachment: View {
    let model: VisionAppModel
    let agentID: String
    let panelSize: CGSize
    let haloWidth: CGFloat
    let onClose: () -> Void

    var body: some View {
        FlameHaloFrameView(
            state: model.flameState(for: agentID),
            cornerRadius: 28,
            haloWidth: haloWidth
        ) {
            VisionAgentChatContentView(
                model: model,
                agentID: agentID,
                onClose: onClose
            )
            .frame(width: panelSize.width, height: panelSize.height)
            .glassBackgroundEffect()
        }
        .simultaneousGesture(
            TapGesture().onEnded {
                model.recordWindowInteraction(for: agentID)
            }
        )
    }
}
