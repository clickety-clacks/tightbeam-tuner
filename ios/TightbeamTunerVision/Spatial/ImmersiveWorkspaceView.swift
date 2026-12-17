import CoreGraphics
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

/// Mutable RealityKit scene graph holder kept in `@State` across SwiftUI view updates.
@MainActor
private final class ImmersiveSceneRig {
    let headAnchor = AnchorEntity(.head)
    let turntableRoot = Entity()
    let spotlightContainer = Entity()
    let peripheralHUDEntity = Entity()
    var skyDomeEntity: ModelEntity?
    var chatPanelEntities: [String: Entity] = [:]
    var updateSubscription: EventSubscription?
    var hasCenteredOrigin = false
    var activeDrag: ActiveSpatialDrag?
}

/// Official Apple Vision Pro Immersive Space workspace hosting:
/// - A calm Nordic twilight sky dome that smoothly emerges with the Digital Crown (`.progressive`)
/// - A head-anchored draggable Spotlight HUD that stays where dragged as the user looks around
/// - A 3D turntable of individually placeable chat windows wrapped in animated Metal flame halos
/// - ARKit two-hand fist turntable rotation and continuous head-tracked peripheral off-screen HUD
struct ImmersiveWorkspaceView: View {
    let model: VisionAppModel
    let onExitImmersive: () -> Void

    @State private var turntableController = SpatialTurntableController()
    @State private var trackingCoordinator = SpatialTrackingCoordinator()
    @State private var peripheralHUDState = PeripheralHUDState()
    @State private var rig = ImmersiveSceneRig()

    private static let chatWindowSize = CGSize(width: 680, height: 760)
    private static let chatHaloWidth: CGFloat = 38
    private static let chatHandleYOffset: Float = -0.34
    private static let spotlightHandleYOffset: Float = -0.23
    private static let peripheralHUDZOffset: Float = -0.95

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
            trackingCoordinator.onTurntableYawDelta = { deltaYaw in
                turntableController.isTurntableGrabbed = trackingCoordinator.isTwoHandFistEngaged
                turntableController.applyManualTurntableDelta(deltaYaw)
            }
            trackingCoordinator.start()
            turntableController.syncOpenWindows(
                agentIDs: model.openChatIDs,
                headTransform: trackingCoordinator.headTransform
            )
            syncChatPanelEntities()
            consumePendingFocusIfNeeded()
        }
        .onDisappear {
            rig.updateSubscription?.cancel()
            rig.updateSubscription = nil
            trackingCoordinator.stop()
            model.isImmersiveActive = false
        }
        .onChange(of: model.openChatIDs) { _, newIDs in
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
        if let skyDome = NordicTwilightSkyDome.makeEntity() {
            rig.skyDomeEntity = skyDome
            content.add(skyDome)
        }

        rig.turntableRoot.name = "turntable-root"
        content.add(rig.turntableRoot)

        rig.headAnchor.name = "head-anchor"
        content.add(rig.headAnchor)

        // Head-anchored Spotlight HUD (stays at relative dragged offset; ignores turntable rotation).
        rig.spotlightContainer.name = "spotlight-hud-container"
        rig.spotlightContainer.position = turntableController.spotlightHUDOffset

        let spotlightPanel = Entity()
        spotlightPanel.name = "spotlight-hud-panel"
        spotlightPanel.components.set(
            ViewAttachmentComponent(
                rootView: ImmersiveSpotlightHUDPanel(
                    model: model,
                    trackingCoordinator: trackingCoordinator,
                    onOpenAgent: { agent in
                        handleSpotlightSelect(agent)
                    },
                    onExitImmersive: onExitImmersive,
                    onRotateTurntableStep: { delta in
                        turntableController.applyManualTurntableDelta(delta)
                    }
                )
            )
        )
        rig.spotlightContainer.addChild(spotlightPanel)

        let spotlightHandle = makeGrabHandleEntity(
            name: "spotlight-grab-handle",
            width: 0.16,
            role: .spotlightHUD
        )
        spotlightHandle.position = SIMD3<Float>(0, Self.spotlightHandleYOffset, 0.008)
        rig.spotlightContainer.addChild(spotlightHandle)
        rig.headAnchor.addChild(rig.spotlightContainer)

        // Head-anchored peripheral off-screen indicators HUD.
        rig.peripheralHUDEntity.name = "peripheral-indicators-hud"
        rig.peripheralHUDEntity.position = SIMD3<Float>(0, 0, Self.peripheralHUDZOffset)
        rig.peripheralHUDEntity.components.set(
            ViewAttachmentComponent(
                rootView: PeripheralHUDContainerView(
                    hudState: peripheralHUDState,
                    trackingCoordinator: trackingCoordinator,
                    onSelectAgent: { agentID in
                        turntableController.focusWindow(
                            agentID: agentID,
                            headTransform: trackingCoordinator.headTransform
                        )
                    }
                )
            )
        )
        rig.headAnchor.addChild(rig.peripheralHUDEntity)

        turntableController.syncOpenWindows(
            agentIDs: model.openChatIDs,
            headTransform: trackingCoordinator.headTransform
        )
        syncChatPanelEntities()
        applySceneTransforms()

        rig.updateSubscription?.cancel()
        rig.updateSubscription = content.subscribe(to: SceneEvents.Update.self) { event in
            handleFrameUpdate(deltaTime: Float(event.deltaTime))
        }
    }

    // MARK: - Frame Update Loop

    private func handleFrameUpdate(deltaTime: Float) {
        let fallbackHead = rig.headAnchor.transformMatrix(relativeTo: nil)
        let validFallback: simd_float4x4? = fallbackHead.columns.3.w != 0 ? fallbackHead : nil

        trackingCoordinator.isDraggingIndividualWindow = (turntableController.draggingWindowAgentID != nil)
        trackingCoordinator.pollFrame(
            atTimestamp: CACurrentMediaTime(),
            fallbackHeadTransform: validFallback
        )
        turntableController.isTurntableGrabbed = trackingCoordinator.isTwoHandFistEngaged

        if !rig.hasCenteredOrigin {
            let headPos = trackingCoordinator.headTransform.columns.3
            if abs(headPos.x) > 0.001 || abs(headPos.y) > 0.001 || abs(headPos.z) > 0.001 {
                turntableController.recenterOrigin(toHeadTransform: trackingCoordinator.headTransform)
                rig.hasCenteredOrigin = true
            }
        }

        turntableController.step(deltaTime: deltaTime)
        applySceneTransforms()
        updatePeripheralIndicators()
    }

    private func applySceneTransforms() {
        rig.turntableRoot.position = turntableController.turntableOrigin
        rig.turntableRoot.orientation = simd_quatf(
            angle: turntableController.turntableYaw,
            axis: SIMD3<Float>(0, 1, 0)
        )
        rig.spotlightContainer.position = turntableController.spotlightHUDOffset

        for window in turntableController.windows {
            guard let entity = rig.chatPanelEntities[window.agentID] else { continue }
            entity.position = window.localPosition
            entity.orientation = simd_quatf(angle: window.localYaw, axis: SIMD3<Float>(0, 1, 0))
        }
    }

    private func updatePeripheralIndicators() {
        let nextItems = PeripheralIndicatorLayout.layout(
            controller: turntableController,
            headTransform: trackingCoordinator.headTransform,
            displayNameForAgent: { agentID in
                model.agent(for: agentID)?.name ?? agentID
            },
            flameStateForAgent: { agentID in
                model.flameState(for: agentID)
            }
        )
        if peripheralHUDState.items != nextItems {
            peripheralHUDState.items = nextItems
        }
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
                        onClose: {
                            model.closeChatWindow(for: window.agentID)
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
            turntableController.moveWindow(agentID: agentID, toLocalPosition: startPos + delta)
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
            turntableController.moveWindow(agentID: agentID, toLocalPosition: window.localPosition + delta)
            applySceneTransforms()
        }
    }

    private func handleSpotlightHUDDrag(value: EntityTargetValue<DragGesture.Value>) {
        let currentPoint = value.convert(value.location3D, from: .local, to: rig.headAnchor)

        switch rig.activeDrag {
        case .spotlightHUD(let startOffset, let startGesturePoint):
            let delta = currentPoint - startGesturePoint
            turntableController.setSpotlightHUDOffset(startOffset + delta)
            rig.spotlightContainer.position = turntableController.spotlightHUDOffset

        default:
            let startOffset = turntableController.spotlightHUDOffset
            let startGesturePoint = value.convert(
                value.startLocation3D,
                from: .local,
                to: rig.headAnchor
            )
            rig.activeDrag = .spotlightHUD(
                startOffset: startOffset,
                startGesturePoint: startGesturePoint
            )
            let delta = currentPoint - startGesturePoint
            turntableController.setSpotlightHUDOffset(startOffset + delta)
            rig.spotlightContainer.position = turntableController.spotlightHUDOffset
        }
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
        guard let agentID = model.pendingFocusAgentID else { return }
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

/// Head-anchored Spotlight HUD view with unobtrusive simulator-only turntable controls when ARKit
/// hand tracking is unavailable.
private struct ImmersiveSpotlightHUDPanel: View {
    let model: VisionAppModel
    let trackingCoordinator: SpatialTrackingCoordinator
    let onOpenAgent: (Agent) -> Void
    let onExitImmersive: () -> Void
    let onRotateTurntableStep: (Float) -> Void

    private static let simulatorStepRadians: Float = 30.0 * .pi / 180.0

    var body: some View {
        VStack(spacing: 10) {
            SpotlightAgentView(
                model: model,
                isImmersive: true,
                onOpenAgent: onOpenAgent,
                onToggleImmersive: onExitImmersive
            )
            .frame(width: 420, height: 500)
            .glassBackgroundEffect()

            if !trackingCoordinator.isHandTrackingSupported {
                HStack(spacing: 12) {
                    Button {
                        onRotateTurntableStep(-Self.simulatorStepRadians)
                    } label: {
                        Label("Rotate Left", systemImage: "rotate.left")
                            .labelStyle(.iconOnly)
                            .frame(width: 34, height: 28)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Rotate workspace left")

                    Text("Turntable")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    Button {
                        onRotateTurntableStep(Self.simulatorStepRadians)
                    } label: {
                        Label("Rotate Right", systemImage: "rotate.right")
                            .labelStyle(.iconOnly)
                            .frame(width: 34, height: 28)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Rotate workspace right")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .glassBackgroundEffect()
            }
        }
    }
}

/// Head-anchored container hosting `PeripheralIndicatorsHUD` and a subtle feedback pill when the
/// two-hand fist turntable grab is actively engaged.
private struct PeripheralHUDContainerView: View {
    let hudState: PeripheralHUDState
    let trackingCoordinator: SpatialTrackingCoordinator
    let onSelectAgent: (String) -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            PeripheralIndicatorsHUD(
                state: hudState,
                onSelectAgent: onSelectAgent
            )

            if trackingCoordinator.isTwoHandFistEngaged {
                Label("Rotating Workspace", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 16)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: 1120, height: 680)
        .background(Color.clear)
    }
}

// MARK: - Procedural Nordic Twilight Sky Dome

/// Generates an inverted spherical sky dome with a calm, procedural Nordic twilight gradient
/// that stays invisible in full passthrough and emerges smoothly as `.progressive` immersion rises.
private enum NordicTwilightSkyDome {
    @MainActor
    static func makeEntity() -> ModelEntity? {
        guard let image = makeEquirectangularTwilightImage(width: 512, height: 256) else {
            return nil
        }
        guard let texture = try? TextureResource(
            image: image,
            withName: "NordicTwilightSkyDome",
            options: .init(semantic: .color)
        ) else {
            return nil
        }

        var material = UnlitMaterial()
        material.color = .init(tint: .white, texture: .init(texture))

        let sphere = MeshResource.generateSphere(radius: 14.0)
        let dome = ModelEntity(mesh: sphere, materials: [material])
        dome.name = "nordic-twilight-sky-dome"
        // Invert X scale so sphere faces inward around the user.
        dome.scale = SIMD3<Float>(-1, 1, 1)
        return dome
    }

    private static func makeEquirectangularTwilightImage(width: Int, height: Int) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        // Calm dark Nordic twilight palette matching the app's dark warm stone aesthetic.
        let colors: [CGColor] = [
            CGColor(srgbRed: 0.043, green: 0.055, blue: 0.086, alpha: 1.0), // Deep Nordic zenith
            CGColor(srgbRed: 0.075, green: 0.102, blue: 0.153, alpha: 1.0), // Quiet twilight indigo
            CGColor(srgbRed: 0.118, green: 0.129, blue: 0.165, alpha: 1.0), // Soft dusk blue-slate
            CGColor(srgbRed: 0.145, green: 0.125, blue: 0.110, alpha: 1.0), // Warm stone horizon
            CGColor(srgbRed: 0.094, green: 0.082, blue: 0.075, alpha: 1.0), // Nordic dark stone
            CGColor(srgbRed: 0.055, green: 0.047, blue: 0.043, alpha: 1.0)  // Quiet deep nadir
        ]
        let locations: [CGFloat] = [0.0, 0.28, 0.46, 0.54, 0.72, 1.0]

        guard let gradient = CGGradient(
            colorsSpace: colorSpace,
            colors: colors as CFArray,
            locations: locations
        ) else {
            return nil
        }

        // CGContext origin is bottom-left; draw top-to-bottom so zenith sits at the upper pole.
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: CGFloat(height)),
            end: CGPoint(x: 0, y: 0),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )

        // Subtle deterministic pinprick stars in the upper twilight hemisphere.
        var rng: UInt64 = 0x5EED_CAFE_1234_9876
        for _ in 0..<110 {
            rng = rng &* 6_364_136_223_846_793_005 &+ 1
            let x = CGFloat(rng % UInt64(width))
            rng = rng &* 6_364_136_223_846_793_005 &+ 1
            let skyBand = UInt64(max(1, Int(Double(height) * 0.44)))
            let y = CGFloat(height) - CGFloat(rng % skyBand) - 2
            rng = rng &* 6_364_136_223_846_793_005 &+ 1
            let alpha = 0.08 + Double(rng % 26) / 100.0
            let radius: CGFloat = (rng % 5 == 0) ? 1.15 : 0.75

            ctx.setFillColor(CGColor(srgbRed: 0.94, green: 0.93, blue: 0.98, alpha: alpha))
            ctx.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
        }

        return ctx.makeImage()
    }
}
