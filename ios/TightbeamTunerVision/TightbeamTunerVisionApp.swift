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
                VisionAgentChatContentView(model: model, agentID: agentID)
                    .id(agentID)
                    .tint(Color(.accent))
                    .preferredColorScheme(preferredScheme)
                    .onAppear {
                        model.markSharedWindowOpened(agentID)
                    }
                    .onDisappear {
                        model.markSharedWindowClosed(agentID)
                    }
            } else {
                ContentUnavailableView("Choose an agent", systemImage: "bubble.left.and.bubble.right")
                    .foregroundStyle(Color.nordicSecondaryText)
            }
        }
        .defaultSize(width: 780, height: 820)

        ImmersiveSpace(id: VisionWindowID.immersive) {
            // SPATIAL_WORKSPACE_HOOK
            VisionImmersivePlaceholderView(model: model)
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
    }

    @MainActor
    private func toggleImmersive() async {
        if model.isImmersiveActive {
            model.beginExitingImmersive()
            for id in model.openChatIDs {
                openWindow(id: VisionWindowID.chat, value: id)
            }
            await dismissImmersiveSpace()
            model.finishExitingImmersive()
        } else {
            model.beginEnteringImmersive()
            let result = await openImmersiveSpace(id: VisionWindowID.immersive)
            switch result {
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

private struct VisionImmersivePlaceholderView: View {
    let model: VisionAppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace

    var body: some View {
        VStack(spacing: 16) {
            Text("Immersive Space Active")
                .font(TunerTypography.sectionTitle)
            Button("Exit Immersive") {
                Task { await exitImmersive() }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(24)
        .onDisappear {
            guard model.isImmersiveActive else { return }
            model.beginExitingImmersive()
            openWindow(id: VisionWindowID.spotlight)
            for id in model.openChatIDs {
                openWindow(id: VisionWindowID.chat, value: id)
            }
            model.finishExitingImmersive()
        }
    }

    @MainActor
    private func exitImmersive() async {
        model.beginExitingImmersive()
        openWindow(id: VisionWindowID.spotlight)
        for id in model.openChatIDs {
            openWindow(id: VisionWindowID.chat, value: id)
        }
        await dismissImmersiveSpace()
        model.finishExitingImmersive()
    }
}
