import SwiftUI

@main
struct TightbeamTunerVisionApp: App {
    @State private var model: VisionAppModel
    @State private var immersionStyle: ImmersionStyle = .mixed
    @AppStorage("appearance") private var appearance = "system"
    #if DEBUG
    @State private var testAgentBarVisibility = AgentBarVisibility()
    #endif

    init() {
        KeyboardHolder.letGoInEndingScenes()
        let model = VisionAppModel()
        _model = State(initialValue: model)
        model.sharePlay.startListening()
        model.windowSharing.follow(model.sharePlay)
    }

    var body: some Scene {
        // Outside the Immersive Space, one standard window like the iPad app's.
        WindowGroup(id: VisionWindowID.main) {
            mainWindow
                .tint(Color(.accent))
                .preferredColorScheme(preferredScheme)
        }
        .defaultSize(width: 1280, height: 860)
        .commands {
            SettingsCommands(model: model)
            ZoomCommands(model: model)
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

    @ViewBuilder
    private var mainWindow: some View {
        #if DEBUG
        // Immersive attachments are outside XCTest's hit-testing surface. Host the same HUD
        // in a standard window for a physical simulator tap and keyboard input.
        if ProcessInfo.processInfo.environment["TUNER_UITEST_AGENT_BAR_WINDOW"] != nil {
            ImmersiveSpotlightHUD(
                model: model, trackingCoordinator: SpatialTrackingCoordinator(),
                onOpenAgent: model.openAgent,
                onExitImmersive: {}, onOpenSettings: {}, onTileRow: {}, onRotateTurntableStep: { _ in },
                visibility: testAgentBarVisibility,
                onCirclePinch: { _, _, _ in false }, onCircleDragCancelled: {}
            )
            .task(id: testAgentBarVisibility.showsControls) {
                // The window fixture has no RealityKit scene frame to advance the shared reveal.
                while testAgentBarVisibility.updateReveal() {
                    try? await Task.sleep(for: .milliseconds(16))
                    if Task.isCancelled { return }
                }
            }
        } else {
            VisionMainSceneView(model: model)
        }
        #else
        VisionMainSceneView(model: model)
        #endif
    }

    private var preferredScheme: ColorScheme? {
        switch appearance {
        case "dark": .dark
        case "light": .light
        default: nil
        }
    }
}

/// The one window, and the way into the Immersive Space, which closes it while it is open.
private struct VisionMainSceneView: View {
    let model: VisionAppModel
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.scenePhase) private var scenePhase

    /// The system brought this window back during a visit, which closes it again. It shows nothing
    /// meanwhile: a web page is in one place at a time, and would leave its panel in the space for good.
    @State private var cameBackDuringVisit: Bool

    init(model: VisionAppModel) {
        self.model = model
        _cameBackDuringVisit = State(initialValue: model.isWindowClosedForImmersive)
    }

    var body: some View {
        ZStack {
            if cameBackDuringVisit, model.isWindowClosedForImmersive {
                Color.clear
            } else {
                VisionMainWindow(model: model, onEnterImmersive: { enterImmersive() }, onSheetClosed: windowAppeared)
            }
        }
        .onOpenURL { url in
            if model.openNativeURL(url) {
                model.startIfNeeded()
                enterImmersive()
            }
        }
        .onChange(of: model.store.linkedAgent?.id, initial: true) { model.openLinkedAgentIfReady() }
        // A SharePlay session joined, maybe before this window was there: its spatial Personas are
        // in the Immersive Space. Taken once, so a window that comes back later does not go in again.
        .onChange(of: model.sharePlay.wantsImmersive, initial: true) {
            if model.sharePlay.takeImmersiveRequest(), !UIApplication.shared.isImmersiveSpaceOpen { enterImmersive() }
        }
        .closesDuringImmersive(model) { dismissWindow(id: VisionWindowID.main) }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { windowAppeared() }
        }
        #if DEBUG
        // UI tests cannot reach the close button, which the system draws outside the window, and
        // `dismissWindow` leaves an app's only window open.
        .overlay(alignment: .bottomTrailing) {
            if ProcessInfo.processInfo.environment["TUNER_UITEST_CLOSE_BUTTON"] != nil {
                Button("Close Window") {
                    for scene in UIApplication.shared.connectedScenes where scene is UIWindowScene {
                        UIApplication.shared.requestSceneSessionDestruction(scene.session, options: nil)
                    }
                }
                .padding(60)
            }
        }
        #endif
    }

    private func windowAppeared() {
        // First, so release notes to show are known.
        model.startIfNeeded()
        // After the Digital Crown ends a visit, the system can open this window before the space's
        // view is told that it has gone. This window is then the way back, with no second one.
        if model.isWindowClosedForImmersive, !UIApplication.shared.isImmersiveSpaceOpen {
            _ = model.takeWindowReturn(from: model.immersiveVisit)
        }
        if model.windowAppeared() { enterImmersive(resuming: true) }
    }

    private func enterImmersive(resuming: Bool = false) {
        guard let visit = model.prepareToEnterImmersive(resuming: resuming) else { return }
        KeyboardHolder.letGo(reason: .enterImmersive)
        Task {
            var opened = false
            if case .opened = await openImmersiveSpace(id: VisionWindowID.immersive) { opened = true }
            if model.didEnterImmersive(visit: visit, opened: opened) {
                dismissWindow(id: VisionWindowID.main)
            }
        }
    }
}

private extension View {
    func closesDuringImmersive(_ model: VisionAppModel, close: @escaping () -> Void) -> some View {
        modifier(ClosesDuringImmersive(model: model, close: close))
    }
}

/// Closes this window if it appears or comes to the front during a visit to the Immersive Space.
/// The window outside closes as the space opens, but when it goes while the space is still coming
/// up, the system can bring it back. It then takes the keyboard: fields in the space keep their
/// focus, but typing no longer reaches them.
private struct ClosesDuringImmersive: ViewModifier {
    let model: VisionAppModel
    let close: () -> Void
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onAppear(perform: closeIfVisiting)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { closeIfVisiting() }
            }
    }

    private func closeIfVisiting() {
        if model.isWindowClosedForImmersive, UIApplication.shared.isImmersiveSpaceOpen { close() }
    }
}

private extension UIApplication {
    var isImmersiveSpaceOpen: Bool {
        connectedScenes.contains { $0.session.role == .immersiveSpaceApplication }
    }
}

/// Command-comma opens Settings, in the window and in the Immersive Space.
private struct SettingsCommands: Commands {
    let model: VisionAppModel

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { model.openSettings() }
                .keyboardShortcut(",", modifiers: .command)
        }
    }
}

/// Command-plus, Command-minus and Command-0 zoom as they zoom a page in Safari, in the window and
/// in the Immersive Space: the selected web page alone, or else every chat page at once. They work
/// whichever field has focus, also one in a web page.
private struct ZoomCommands: Commands {
    let model: VisionAppModel

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Button("Zoom In") { model.changeZoom(.zoomIn) }
                .keyboardShortcut("+", modifiers: .command)
            Button("Zoom Out") { model.changeZoom(.zoomOut) }
                .keyboardShortcut("-", modifiers: .command)
            Button("Actual Size") { model.changeZoom(.actualSize) }
                .keyboardShortcut("0", modifiers: .command)
        }
    }
}

/// The Immersive Space, and the return to the window when it ends.
private struct VisionImmersiveSceneView: View {
    let model: VisionAppModel
    /// The visit this view belongs to.
    @State private var visit = 0
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace

    var body: some View {
        ImmersiveWorkspaceView(model: model, onExitImmersive: { Task { await exitImmersive() } })
            .onAppear {
                visit = model.immersiveVisit
                model.playground.setActive(true)
            }
            .onOpenURL { model.openNativeURL($0) }
            .onChange(of: model.store.linkedAgent?.id, initial: true) { model.openLinkedAgentIfReady() }
            .onDisappear {
                model.playground.setActive(false)
                returnToWindow()
            }
            // Settings can be open here too, where the window outside is not there to see it change.
            .onChange(of: model.store.connection) { old, new in model.connectionChanged(from: old, to: new) }
            // A session joined while the space is open is already where it wants to be.
            .onChange(of: model.sharePlay.wantsImmersive, initial: true) { _ = model.sharePlay.takeImmersiveRequest() }
    }

    @MainActor
    private func exitImmersive() async {
        returnToWindow()
        await dismissImmersiveSpace()
    }

    /// The system can also end the space without the Exit button.
    private func returnToWindow() {
        guard model.takeWindowReturn(from: visit) else { return }
        // Before the window opens: after that is too late for the next visit's fields.
        KeyboardHolder.letGo(reason: .leaveImmersive)
        openWindow(id: VisionWindowID.main)
    }
}
