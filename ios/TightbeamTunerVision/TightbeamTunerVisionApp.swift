import SwiftUI

@main
struct TightbeamTunerVisionApp: App {
    @State private var model = VisionAppModel()
    @State private var immersionStyle: ImmersionStyle = .progressive
    @AppStorage("appearance") private var appearance = "system"

    var body: some Scene {
        WindowGroup(id: VisionWindowID.spotlight) {
            VisionSpotlightSceneView(model: model)
                .tint(Color(.accent))
                .preferredColorScheme(preferredScheme)
        }
        .defaultSize(width: 460, height: 640)

        WindowGroup(id: VisionWindowID.chat, for: String.self) { $agentID in
            if let agentID {
                VisionChatSceneView(model: model, agentID: agentID)
                    .id(agentID)
                    .tint(Color(.accent))
                    .preferredColorScheme(preferredScheme)
            } else {
                ContentUnavailableView("Choose an agent", systemImage: "bubble.left.and.bubble.right")
                    .foregroundStyle(Color.nordicSecondaryText)
            }
        }
        .defaultSize(width: 780, height: 820)
        // Beside the Spotlight window, so its Replies stay in view while a chat is open.
        .defaultWindowPlacement { _, context in
            guard let spotlight = context.windows.first(where: { $0.id == VisionWindowID.spotlight }) else {
                return WindowPlacement()
            }
            switch context.windows.count(where: { $0.id == VisionWindowID.chat }) {
            case 0: return WindowPlacement(.trailing(spotlight))
            case 1: return WindowPlacement(.leading(spotlight))
            default: return WindowPlacement()
            }
        }

        ImmersiveSpace(id: VisionWindowID.immersive) {
            VisionImmersiveSceneView(model: model)
                .tint(Color(.accent))
                .preferredColorScheme(preferredScheme)
        }
        .immersionStyle(selection: $immersionStyle, in: .progressive)
    }

    private var preferredScheme: ColorScheme? {
        switch appearance {
        case "dark": .dark
        case "light": .light
        default: nil
        }
    }
}

private struct VisionSpotlightSceneView: View {
    let model: VisionAppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace

    var body: some View {
        SpotlightAgentView(
            model: model,
            isImmersive: model.isImmersiveActive,
            onOpenAgent: { agent in
                model.openAgent(agent)
                if !model.isImmersiveActive {
                    openWindow(id: VisionWindowID.chat, value: agent.id)
                }
            },
            onToggleImmersive: {
                Task { await toggleImmersive() }
            }
        )
        .onAppear { openNextRestoredChat(of: model, with: openWindow) }
    }

    @MainActor
    private func toggleImmersive() async {
        if model.isImmersiveActive {
            model.beginExitingImmersive()
            restoreSharedWindows(of: model, reopenSpotlight: false, with: openWindow)
            await dismissImmersiveSpace()
            model.finishExitingImmersive()
        } else {
            model.beginEnteringImmersive()
            switch await openImmersiveSpace(id: VisionWindowID.immersive) {
            case .opened:
                model.finishEnteringImmersive()
                for id in model.openChatIDs {
                    dismissWindow(id: VisionWindowID.chat, value: id)
                }
                dismissWindow(id: VisionWindowID.spotlight)
            case .error, .userCancelled:
                model.cancelEnteringImmersive()
            @unknown default:
                model.cancelEnteringImmersive()
            }
        }
    }
}

/// One agent's chat window in the Shared Space.
private struct VisionChatSceneView: View {
    let model: VisionAppModel
    let agentID: String
    /// Closing a window moves its scene to the background, and the view can disappear much later,
    /// after the same chat was reopened. Each window reports its own close once.
    @State private var isOpen = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VisionAgentChatContentView(model: model, agentID: agentID)
            // The system can restore a chat window at launch without the Spotlight window.
            .task { model.startIfNeeded() }
            .onAppear {
                markOpened()
                openNextRestoredChat(of: model, with: openWindow)
            }
            .onDisappear { markClosed() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { markClosed() } else { markOpened() }
            }
    }

    private func markOpened() {
        guard !isOpen else { return }
        isOpen = true
        model.markSharedWindowOpened(agentID)
    }

    private func markClosed() {
        guard isOpen else { return }
        isOpen = false
        model.markSharedWindowClosed(agentID)
    }
}

/// The Immersive Space, and the return to Shared Space windows when it ends.
private struct VisionImmersiveSceneView: View {
    let model: VisionAppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace

    var body: some View {
        // SPATIAL_WORKSPACE_HOOK
        VisionImmersivePlaceholderView(onExitImmersive: { Task { await exitImmersive() } })
            .onDisappear {
                // The system can end the space without the Exit button.
                guard restoreSharedWindows(of: model, reopenSpotlight: true, with: openWindow) else { return }
                model.finishExitingImmersive()
            }
    }

    @MainActor
    private func exitImmersive() async {
        model.beginExitingImmersive()
        restoreSharedWindows(of: model, reopenSpotlight: true, with: openWindow)
        await dismissImmersiveSpace()
        model.finishExitingImmersive()
    }
}

private struct VisionImmersivePlaceholderView: View {
    let onExitImmersive: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text("Immersive Space Active")
                .font(TunerTypography.sectionTitle)
            Button("Exit Immersive", action: onExitImmersive)
                .buttonStyle(.borderedProminent)
        }
        .padding(24)
        .glassBackgroundEffect()
        // An Immersive Space starts at the person's feet; bring this up to eye level and forward.
        .offset(y: -1800)
        .offset(z: -1500)
    }
}

/// Reopens the windows that entering the Immersive Space dismissed, starting with Spotlight.
/// Returns false if they are already back.
@MainActor @discardableResult
private func restoreSharedWindows(of model: VisionAppModel, reopenSpotlight: Bool, with openWindow: OpenWindowAction) -> Bool {
    guard model.takeSharedWindowRestore() else { return false }
    if reopenSpotlight {
        openWindow(id: VisionWindowID.spotlight)
    } else {
        openNextRestoredChat(of: model, with: openWindow)
    }
    return true
}

@MainActor
private func openNextRestoredChat(of model: VisionAppModel, with openWindow: OpenWindowAction) {
    if let id = model.takeNextChatToRestore() { openWindow(id: VisionWindowID.chat, value: id) }
}
