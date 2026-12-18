import SwiftUI

@main
struct TightbeamTunerVisionApp: App {
    @State private var model = VisionAppModel()
    @State private var immersionStyle: ImmersionStyle = .mixed
    @AppStorage("appearance") private var appearance = "system"

    var body: some Scene {
        WindowGroup(id: VisionWindowID.spotlight) {
            VisionSpotlightSceneView(model: model)
                .tint(Color(.accent))
                .preferredColorScheme(preferredScheme)
        }
        .defaultSize(width: 460, height: 640)
        .defaultLaunchBehavior(.presented)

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
        .commands { ChatZoomCommands() }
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

        // Each typed address opens its own window in the Shared Space. In the Immersive Space the
        // same page is a panel among the chat windows instead.
        WindowGroup(id: VisionWindowID.browser, for: BrowserWindowRequest.self) { $request in
            if let request {
                VisionBrowserSceneView(model: model, request: request)
                    .id(request.id)
                    .preferredColorScheme(preferredScheme)
            }
        }
        .defaultSize(width: 1040, height: 780)
        // A browser window never comes back on its own at launch: Tuner opens on the agent list,
        // not on a page left open last time with no way back to the list.
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        // Beside the agent list rather than over it, so another address can be typed.
        .defaultWindowPlacement { _, context in
            guard let spotlight = context.windows.first(where: { $0.id == VisionWindowID.spotlight }) else {
                return WindowPlacement()
            }
            return WindowPlacement(.trailing(spotlight))
        }

        ImmersiveSpace(id: VisionWindowID.immersive) {
            VisionImmersiveSceneView(model: model)
                .tint(Color(.accent))
                .preferredColorScheme(preferredScheme)
        }
        // Mixed, so the space opens in the plain room with every panel visible all around. A
        // progressive space would cut panels off at the edge of its portal. Coexisting lets the
        // Digital Crown raise the system Environment as the background.
        .immersionStyle(selection: $immersionStyle, in: .mixed)
        .immersiveEnvironmentBehavior(.coexist)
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
        .closesDuringImmersive(model) { dismissWindow(id: VisionWindowID.spotlight) }
    }

    @MainActor
    private func toggleImmersive() async {
        if model.isImmersiveActive {
            let visit = model.immersiveVisit
            model.beginExitingImmersive()
            restoreSharedWindows(of: model, reopenSpotlight: false, with: openWindow)
            await dismissImmersiveSpace()
            model.finishExitingImmersive(visit)
        } else {
            model.beginEnteringImmersive()
            switch await openImmersiveSpace(id: VisionWindowID.immersive) {
            case .opened:
                model.finishEnteringImmersive()
                for id in model.openChatIDs {
                    dismissWindow(id: VisionWindowID.chat, value: id)
                }
                for request in model.openBrowsers {
                    dismissWindow(id: VisionWindowID.browser, value: request)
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

private extension View {
    /// Closes this window if it appears during a visit to the Immersive Space. The windows outside
    /// close as the space opens, but when one goes while the space is still coming up, the system
    /// can bring it back. It then takes the keyboard: fields in the space keep their focus, but
    /// typing no longer reaches them.
    func closesDuringImmersive(_ model: VisionAppModel, close: @escaping () -> Void) -> some View {
        onAppear { if model.isImmersiveActive { close() } }
    }
}

/// Command-plus, Command-minus and Command-0 zoom every chat page at once, Shared Space and
/// Immersive alike, as they zoom a page in Safari. They work whichever window or field has focus.
private struct ChatZoomCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Button("Zoom In") { ChatWebView.Coordinator.changePageZoom(.zoomIn) }
                .keyboardShortcut("+", modifiers: .command)
            Button("Zoom Out") { ChatWebView.Coordinator.changePageZoom(.zoomOut) }
                .keyboardShortcut("-", modifiers: .command)
            Button("Actual Size") { ChatWebView.Coordinator.changePageZoom(.actualSize) }
                .keyboardShortcut("0", modifiers: .command)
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
    @State private var reloadRequests = 0
    @State private var windowWidth: CGFloat = 780
    /// The corner radius visionOS draws a window with.
    private static let windowCornerRadius: CGFloat = 46
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        VisionAgentChatContentView(model: model, agentID: agentID, reloadRequests: reloadRequests)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
            // The title floats above the window on its own, with the window's own buttons.
            .ornament(attachmentAnchor: .scene(.top), contentAlignment: .bottom) {
                HStack(alignment: .center, spacing: 12) {
                    ChatWindowTitle(model: model, agentID: agentID)
                    Spacer(minLength: 8)
                    Button(action: showAgents) {
                        Image(systemName: "magnifyingglass")
                    }
                    .buttonBorderShape(.circle)
                    .accessibilityLabel("Show Agents")
                    Button {
                        model.recordWindowInteraction(for: agentID)
                        reloadRequests += 1
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonBorderShape(.circle)
                    .accessibilityLabel("Reload Chat")
                }
                // Inset by the window's corner radius, so the title starts where the window's
                // straight top edge does.
                .padding(.horizontal, Self.windowCornerRadius)
                .padding(.bottom, 12)
                .frame(width: windowWidth)
            }
            // The system can restore a chat window at launch without the Spotlight window.
            .task { model.startIfNeeded() }
            .onAppear {
                markOpened()
                openNextRestoredChat(of: model, with: openWindow)
            }
            .closesDuringImmersive(model) { dismissWindow(id: VisionWindowID.chat, value: agentID) }
            .onDisappear { markClosed() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { markClosed() } else { markOpened() }
            }
    }

    /// Brings the agent list in front, replacing any list already open so there is only one.
    private func showAgents() {
        dismissWindow(id: VisionWindowID.spotlight)
        openWindow(id: VisionWindowID.spotlight)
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

/// One browser window in the Shared Space.
struct VisionBrowserSceneView: View {
    let model: VisionAppModel
    let request: BrowserWindowRequest
    /// As for chat windows, each window reports its own close once.
    @State private var isOpen = false
    /// The page this window shows, for as long as the window lives. Going to the background
    /// counts as closing, which drops the page from the model; coming back hands it this one.
    @State private var page: BrowserPage?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        BrowserWindowView(page: shownPage, onShowAgents: showAgents)
            .onAppear(perform: markOpened)
            .closesDuringImmersive(model) { dismissWindow(id: VisionWindowID.browser, value: request) }
            .onDisappear(perform: markClosed)
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { markClosed() } else { markOpened() }
            }
    }

    private var shownPage: BrowserPage {
        page ?? model.browserPage(for: request)
    }

    /// Brings the agent list in front, replacing any list already open so there is only one.
    private func showAgents() {
        dismissWindow(id: VisionWindowID.spotlight)
        openWindow(id: VisionWindowID.spotlight)
    }

    private func markOpened() {
        guard !isOpen else { return }
        isOpen = true
        let shown = shownPage
        page = shown
        model.markSharedBrowserOpened(request, showing: shown)
    }

    private func markClosed() {
        guard isOpen else { return }
        isOpen = false
        model.markSharedBrowserClosed(request)
    }
}

/// The Immersive Space, and the return to Shared Space windows when it ends.
private struct VisionImmersiveSceneView: View {
    let model: VisionAppModel
    /// The visit this view belongs to.
    @State private var visit = 0
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace

    var body: some View {
        ImmersiveWorkspaceView(model: model, onExitImmersive: { Task { await exitImmersive() } })
            .onAppear { visit = model.immersiveVisit }
            .onDisappear {
                // This can arrive after the next visit has begun, which then owns the windows.
                guard visit == model.immersiveVisit else { return }
                // The system can end the space without the Exit button.
                restoreSharedWindows(of: model, reopenSpotlight: true, with: openWindow)
                model.finishExitingImmersive(visit)
            }
    }

    @MainActor
    private func exitImmersive() async {
        model.beginExitingImmersive()
        restoreSharedWindows(of: model, reopenSpotlight: true, with: openWindow)
        await dismissImmersiveSpace()
        model.finishExitingImmersive(visit)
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
    for request in model.openBrowsers {
        openWindow(id: VisionWindowID.browser, value: request)
    }
    return true
}

@MainActor
private func openNextRestoredChat(of model: VisionAppModel, with openWindow: OpenWindowAction) {
    if let id = model.takeNextChatToRestore() { openWindow(id: VisionWindowID.chat, value: id) }
}
