import SwiftUI
import UIKit

struct ContentView: View {
    @State private var store = TunerStore()
    @State private var repliedFeed = RepliedFeed()
    @State private var showingSettings = false
    @State private var reloadToken = 0
    @State private var whatsNew: [ReleaseNote] = []
    @State private var preferredCompactColumn: NavigationSplitViewColumn = .sidebar
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    /// Retains the in-process sidebar position across background layout changes.
    @State private var visibilityBeforeInactive: NavigationSplitViewVisibility?
    @State private var sidebarQuery = ""
    @State private var selectedArchetypes: Set<String> = []
    /// In portrait on a wide screen the agent list floats over the chat instead of beside it.
    @State private var portrait = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("appearance") private var appearance = "system"
    /// Native composer drafts per agent. Kept in app defaults, not scene storage, so a draft
    /// survives a force-quit or iOS ending Tuner in the background. Send state is not kept.
    @AppStorage("composerDrafts") private var draftsData = Data()
    /// Photos in each agent's draft. Saved to disk like the text draft, so they survive Tuner ending.
    @State private var attachmentDrafts: [String: [ChatHostBridge.Attachment]] = [:]
    @State private var draftPastes: [String: ComposerPasteState] = [:]
    private let photoDrafts = PhotoDraftStore()
    /// Files shared to Tuner from another app while no chat is open; staged in the next chat chosen.
    @State private var sharedFiles: [ChatHostBridge.Attachment] = []
    @State private var sharedFileUnreadable = false

    private var splitViewColumnVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { columnVisibility },
            set: { visibility in
                if scenePhase != .active && visibilityBeforeInactive == nil {
                    visibilityBeforeInactive = columnVisibility
#if DEBUG
                    print("NAVIGATION_STATE_SNAPSHOT source=visibility-binding phase=\(scenePhase) visibility=\(columnVisibility)")
#endif
                }
                columnVisibility = visibility
            }
        )
    }

    private func draftBinding(for agentID: String) -> Binding<String> {
        Binding(
            get: { (try? JSONDecoder().decode([String: String].self, from: draftsData))?[agentID] ?? "" },
            set: { value in
                var drafts = (try? JSONDecoder().decode([String: String].self, from: draftsData)) ?? [:]
                drafts[agentID] = value.isEmpty ? nil : value
                draftsData = (try? JSONEncoder().encode(drafts)) ?? Data()
            }
        )
    }

    private func attachmentsBinding(for agentID: String) -> Binding<[ChatHostBridge.Attachment]> {
        Binding(
            get: { attachmentDrafts[agentID] ?? photoDrafts.load(agentID) },
            set: {
                attachmentDrafts[agentID] = $0
                photoDrafts.save($0, for: agentID)
            }
        )
    }

    private func pasteBinding(for agentID: String) -> Binding<ComposerPasteState> {
        Binding(
            get: { draftPastes[agentID] ?? ComposerPasteState() },
            set: { draftPastes[agentID] = $0.isEmpty ? nil : $0 }
        )
    }

    /// In compact width the sidebar replaces the detail chat. In regular width the selected
    /// detail stays on screen under a floating sidebar.
    private var shownChatSessionKey: String? {
        let selectedSessionKey = store.selectedAgent.flatMap { agent in
            store.connection.chatURL(for: agent) == nil ? nil : agent.id
        }
        return RepliedShownChat(
            selectedSessionKey: selectedSessionKey,
            compactWidth: horizontalSizeClass == .compact,
            compactDetailSelected: preferredCompactColumn == .detail,
            sceneIsActive: scenePhase == .active
        ).sessionKeyOnScreen
    }

    private var repliedSnapshotRecentSessionKeys: [String] {
        var keys = store.recentAgents.map(\.id)
        if let selectedID = store.selectedID, !keys.contains(selectedID) {
            keys.insert(selectedID, at: 0)
        }
        return Array(keys.prefix(RepliedSnapshotSelection.maximumRecentSessions))
    }

    /// Another app shared a file to Tuner. Its own bytes join the open chat's message field, to be
    /// sent with Send like a file picked in the + menu.
    private func receiveSharedFile(_ url: URL) {
        Task { @MainActor in
            let attachment = await ComposerPasteItem.file(at: url, maxBytes: nil)
            SharedFileInbox.discardCopy(url)
            guard let attachment else {
                sharedFileUnreadable = true
                return
            }
            sharedFiles.append(attachment)
            stageSharedFiles()
        }
    }

    /// Shared files join only a chat that is on screen. While the agent list replaces the chat in
    /// compact width, they wait for the next chat opened, even if it is the one selected before.
    private func stageSharedFiles() {
        guard !sharedFiles.isEmpty, let agent = store.selectedAgent,
              store.connection.chatURL(for: agent) != nil,
              horizontalSizeClass != .compact || preferredCompactColumn == .detail else { return }
        let files = sharedFiles
        sharedFiles = []
        attachmentsBinding(for: agent.id).wrappedValue += files
        if horizontalSizeClass == .regular && portrait { columnVisibility = .detailOnly }
    }

    private func openRepliedAgent(_ id: String) {
        let selectionChanged = store.selectedID != id
        if selectionChanged {
            // Commit the split-view selection before clearing the row. The selection change
            // handler below records the recent visit and local read position.
            store.selectedID = id
        }
        preferredCompactColumn = .detail
        // A floating agent list closes once an agent is chosen, like a popover.
        if horizontalSizeClass == .regular && portrait { columnVisibility = .detailOnly }
        if !selectionChanged {
            // The selected chat can be hidden behind the compact list. Make it visible before
            // clearing a Replied row whose selection value is already current.
            repliedFeed.markOpened(id)
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: splitViewColumnVisibility, preferredCompactColumn: $preferredCompactColumn) {
            AgentSidebar(store: store, repliedFeed: repliedFeed, openRepliedAgent: openRepliedAgent,
                         query: $sidebarQuery, selectedArchetypes: $selectedArchetypes,
                         isRegularWidthIPad: UIDevice.current.userInterfaceIdiom == .pad
                            && horizontalSizeClass == .regular)
                .navigationTitle("Agents")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Settings", systemImage: "gearshape") { showingSettings = true }
                    }
                }
        } detail: {
            Group {
                if let agent = store.selectedAgent, let url = store.connection.chatURL(for: agent) {
                    AgentChatView(url: url, reloadToken: reloadToken, agent: agent, draft: draftBinding(for: agent.id),
                                  attachments: attachmentsBinding(for: agent.id),
                                  pasteState: pasteBinding(for: agent.id),
                                  repliedFeed: repliedFeed,
                                  isCompact: horizontalSizeClass == .compact)
                        .id(agent.id)
                        .toolbarBackground(.hidden, for: .navigationBar)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Reload Chat", systemImage: "arrow.clockwise") { reloadToken += 1 }
                            }
                        }
                } else {
                    ContentUnavailableView("Choose an agent", systemImage: "bubble.left.and.bubble.right")
                        .foregroundStyle(Color.nordicSecondaryText)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if store.selectedAgent.flatMap({ store.connection.chatURL(for: $0) }) != nil {
                    // Fills the side safe areas beside the page, so they match the conversation.
                    Color.chatBackground.ignoresSafeArea()
                } else {
                    TunerCanvasBackground()
                }
            }
        }
        .font(TunerTypography.body)
        .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
        .sheet(isPresented: $showingSettings) {
            SettingsView(store: store, showing: $showingSettings)
                .interactiveDismissDisabled(!store.connection.isComplete)
        }
        .sheet(isPresented: Binding(get: { !whatsNew.isEmpty }, set: { if !$0 { whatsNew = [] } })) {
            WhatsNewView(notes: whatsNew)
        }
        .onOpenURL { url in
            if TunerLink.isNative(url) {
                if let key = TunerLink.agentSession(in: url) {
                    store.pendingAgentLink = key
                    openLinkedAgentIfReady()
                }
            } else {
                receiveSharedFile(url)
            }
        }
        .onChange(of: store.linkedAgent?.id, initial: true) { openLinkedAgentIfReady() }
        // A cold launch from a share can arrive before the agent list has loaded the open chat.
        .onChange(of: store.selectedAgent?.id) { stageSharedFiles() }
        // Opening a chat in compact width, including the one already selected.
        .onChange(of: preferredCompactColumn) { stageSharedFiles() }
        .alert("Couldn't add the shared file", isPresented: $sharedFileUnreadable) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Tuner couldn't read that file. Nothing was added to the message.")
        }
        .task {
            // A first install goes to setup instead of release notes.
            whatsNew = ReleaseNotes.takeUnseen(firstInstall: !store.connection.isComplete)
            if store.connection.isComplete { await store.refresh() }
            else { showingSettings = true }
        }
        .task(id: store.connection) {
            guard store.connection.isComplete else { return }
            await repliedFeed.run(
                connection: store.connection,
                sessionKeys: { store.agents.map(\.id) },
                recentSessionKeys: { repliedSnapshotRecentSessionKeys },
                onRosterEvent: { frame in store.applyRosterEvent(frame) },
                onReconnect: { await store.refresh() }
            )
        }
        .onChange(of: shownChatSessionKey, initial: true) { _, key in
            repliedFeed.updateShownSessionKey(key)
        }
        .onChange(of: store.selectedID) { _, value in
            if let value, let agent = store.agents.first(where: { $0.id == value }) {
                store.select(agent)
                repliedFeed.markOpened(value)
                preferredCompactColumn = .detail
                // A floating agent list closes once an agent is chosen, like a popover.
                if horizontalSizeClass == .regular && portrait { columnVisibility = .detailOnly }
            }
        }
        .onChange(of: columnVisibility) { previousVisibility, visibility in
            if scenePhase != .active && visibilityBeforeInactive == nil {
                visibilityBeforeInactive = previousVisibility
#if DEBUG
                print("NAVIGATION_STATE_SNAPSHOT source=visibility-binding phase=\(scenePhase) visibility=\(previousVisibility)")
#endif
            }
#if DEBUG
            print("NAVIGATION_VISIBILITY phase=\(scenePhase) visibility=\(visibility) portrait=\(portrait) sizeClass=\(String(describing: horizontalSizeClass))")
#endif
            // Opening the agent list puts the keyboard away, so the list is not half covered.
            if visibility != .detailOnly {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        }
        .onChange(of: scenePhase) { oldPhase, newPhase in
#if DEBUG
            print("NAVIGATION_SCENE old=\(oldPhase) new=\(newPhase) visibility=\(columnVisibility) portrait=\(portrait) sizeClass=\(String(describing: horizontalSizeClass))")
#endif
            if oldPhase != .active && newPhase == .active {
                Task { await store.refresh() }
            }
            if oldPhase == .active && newPhase != .active {
                // Coalesce live roster changes into one snapshot when leaving the foreground.
                store.persistRosterSnapshotIfAvailable()
                if visibilityBeforeInactive == nil {
                    visibilityBeforeInactive = columnVisibility
                }
#if DEBUG
                if let visibilityBeforeInactive {
                    print("NAVIGATION_STATE_SNAPSHOT source=scene-phase phase=\(newPhase) visibility=\(visibilityBeforeInactive)")
                }
#endif
            } else if oldPhase != .active && newPhase == .active,
                      let preservedVisibility = visibilityBeforeInactive {
                let currentVisibility = columnVisibility
                let didRestore = currentVisibility != preservedVisibility
                visibilityBeforeInactive = nil
                if didRestore {
                    columnVisibility = preservedVisibility
                }
#if DEBUG
                print("NAVIGATION_STATE_RESTORE saved=\(preservedVisibility) current=\(currentVisibility) applied=\(didRestore)")
#endif
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.height > $0.size.width } action: { isPortrait in
            portrait = isPortrait
            let wouldShowSidebar = !isPortrait && columnVisibility == .detailOnly
#if DEBUG
            let geometryDecision = scenePhase == .active
                ? (wouldShowSidebar ? "show-sidebar" : "keep-visibility")
                : (wouldShowSidebar ? "guarded-inactive" : "keep-visibility-inactive")
            print("NAVIGATION_GEOMETRY phase=\(scenePhase) portrait=\(isPortrait) visibility=\(columnVisibility) sizeClass=\(String(describing: horizontalSizeClass)) decision=\(geometryDecision)")
#endif
            // Side by side again in landscape: bring the list back if it was closed in portrait.
            if scenePhase == .active && wouldShowSidebar { columnVisibility = .automatic }
        }
    }

    private func openLinkedAgentIfReady() {
        if let agent = store.takeLinkedAgent() { openRepliedAgent(agent.id) }
    }
}

/// One agent's chat. Chat's own composer serves until Chat reports the seam ready,
/// then Tuner's native composer floats over the bottom of the conversation.
///
/// Layout is left to SwiftUI's safe areas. The page fills the detail column from top to bottom,
/// under the floating toolbar and the composer, and WebKit passes the safe area to Chat as
/// `env(safe-area-inset-*)`. The composer sits in the bottom safe area with `safeAreaInset`,
/// and its height joins the page's bottom inset: the newest message and Latest messages stay
/// above the glass while older messages scroll beneath it. SwiftUI keeps the page and composer
/// above the keyboard. Side safe areas stay clear so messages are not hidden under side bars.
private struct AgentChatView: View {
    /// Space between the composer and the top of the keyboard.
    static let keyboardGap: CGFloat = 10

    let url: URL
    let reloadToken: Int
    let agent: Agent?
    @Binding var draft: String
    @Binding var attachments: [ChatHostBridge.Attachment]
    @Binding var pasteState: ComposerPasteState
    let repliedFeed: RepliedFeed
    let isCompact: Bool
    @State private var bridge: ChatHostBridge
    @State private var keyboardShown = false
    @State private var composerHeight: CGFloat = 0

    init(
        url: URL,
        reloadToken: Int,
        agent: Agent?,
        draft: Binding<String>,
        attachments: Binding<[ChatHostBridge.Attachment]>,
        pasteState: Binding<ComposerPasteState>,
        repliedFeed: RepliedFeed,
        isCompact: Bool
    ) {
        self.url = url
        self.reloadToken = reloadToken
        self.agent = agent
        _draft = draft
        _attachments = attachments
        _pasteState = pasteState
        self.repliedFeed = repliedFeed
        self.isCompact = isCompact
        _bridge = State(initialValue: ChatHostBridge(
            chatURL: url,
            outgoingObserver: { outgoing in
                repliedFeed.observePromptStatus(outgoing.status, sessionKey: outgoing.sessionKey,
                                                correlationID: outgoing.correlationId)
            }
        ))
    }

    var body: some View {
        ChatWebView(url: url, reloadToken: reloadToken, bridge: bridge,
                    composerInset: bridge.hostComposerActive && !bridge.workItemViewerOpen ? composerHeight : 0)
            .ignoresSafeArea(.container, edges: .vertical)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if bridge.hostComposerActive {
                    NativeChatComposer(
                        draft: $draft,
                        attachments: $attachments,
                        pasteState: $pasteState,
                        bridge: bridge,
                        agent: agent,
                        glassHeight: isCompact ? NativeChatComposer.compactSearchHeight : nil
                    ) { _ in }
                    .padding(.bottom, keyboardShown ? Self.keyboardGap : 0)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
                    // Keep the draft and focus handling mounted while the viewer owns the chat area.
                    .frame(height: bridge.workItemViewerOpen ? 0 : nil)
                    .clipped()
                    .opacity(bridge.workItemViewerOpen ? 0 : 1)
                    .allowsHitTesting(!bridge.workItemViewerOpen)
                    .accessibilityHidden(bridge.workItemViewerOpen)
                }
            }
            .toolbarVisibility(bridge.workItemViewerOpen ? .hidden : .automatic, for: .navigationBar)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardShown = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardShown = false
            }
    }
}

#if DEBUG
/// A capture-only host for the content-free WI721 page. This bypasses the normal store,
/// roster refresh, release-note, and Replies tasks, and exists only in Debug builds.
struct WI721CaptureFixtureView: View {
    private let configuration: WI721CaptureFixtureConfiguration
    @State private var selectedSessionKey: String? = WI721CaptureFixtureConfiguration.sessionKey
    @State private var preferredCompactColumn: NavigationSplitViewColumn = .detail
    @State private var draft = ""
    @State private var pasteState = ComposerPasteState()
    @State private var attachments: [ChatHostBridge.Attachment] = []
    @State private var filterQuery = ""
    @State private var repliedFeed: RepliedFeed
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    init(arguments: [String]) {
        configuration = WI721CaptureFixtureConfiguration(arguments: arguments)
        let defaultsSuite = "wi721.capture.fixture"
        guard let isolatedDefaults = UserDefaults(suiteName: defaultsSuite) else {
            preconditionFailure("Unable to create isolated WI721 fixture defaults")
        }
        isolatedDefaults.removePersistentDomain(forName: defaultsSuite)
        _repliedFeed = State(initialValue: RepliedFeed(defaults: isolatedDefaults))
    }

    var body: some View {
        Group {
            if let failureMessage = configuration.failureMessage {
                ContentUnavailableView(
                    "WI721 capture fixture unavailable",
                    systemImage: "network.slash",
                    description: Text(failureMessage)
                )
            } else {
                NavigationSplitView(preferredCompactColumn: $preferredCompactColumn) {
                    List(selection: $selectedSessionKey) {
                        Text("WI721 Fixture Agent")
                            .tag(WI721CaptureFixtureConfiguration.sessionKey)
                    }
                    .navigationTitle("Agents")
                    .searchable(text: $filterQuery, placement: .sidebar, prompt: "Filter agents")
                } detail: {
                    if selectedSessionKey == WI721CaptureFixtureConfiguration.sessionKey,
                       let chatURL = configuration.chatURL {
                        AgentChatView(
                            url: chatURL,
                            reloadToken: 0,
                            agent: nil,
                            draft: $draft,
                            attachments: $attachments,
                            pasteState: $pasteState,
                            repliedFeed: repliedFeed,
                            isCompact: horizontalSizeClass == .compact
                        )
                        .id(WI721CaptureFixtureConfiguration.sessionKey)
                        .toolbarBackground(.hidden, for: .navigationBar)
                        .navigationTitle("WI721 Fixture Agent")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.chatBackground)
                    } else {
                        ContentUnavailableView("Select the WI721 fixture agent", systemImage: "person.crop.circle")
                    }
                }
            }
        }
        .preferredColorScheme(configuration.colorScheme)
    }
}

/// Debug-only launch configuration. The only accepted origin is an HTTPS loopback origin,
/// so this route cannot point at a production Chat service.
struct WI721CaptureFixtureConfiguration {
    static let launchArgument = "--wi721-chat-fixture"
    static let sessionKey = "agent:test"
    private static let originPrefix = "--wi721-chat-origin="
    private static let themePrefix = "--wi721-theme="

    let chatURL: URL?
    let colorScheme: ColorScheme?
    let failureMessage: String?

    init(arguments: [String]) {
        guard arguments.contains(Self.launchArgument),
              let originArgument = arguments.first(where: { $0.hasPrefix(Self.originPrefix) }) else {
            chatURL = nil
            colorScheme = nil
            failureMessage = "Pass the fixture flag, an HTTPS loopback origin, and a light or dark theme."
            return
        }

        let originValue = String(originArgument.dropFirst(Self.originPrefix.count))
        guard let origin = Connection().origin(originValue),
              let host = origin.host?.lowercased(),
              ["localhost", "127.0.0.1", "::1"].contains(host),
              var components = URLComponents(url: origin, resolvingAgainstBaseURL: false) else {
            chatURL = nil
            colorScheme = nil
            failureMessage = "Use an HTTPS origin on localhost or a loopback IP address."
            return
        }

        guard let themeArgument = arguments.first(where: { $0.hasPrefix(Self.themePrefix) }) else {
            chatURL = nil
            colorScheme = nil
            failureMessage = "Pass --wi721-theme=light or --wi721-theme=dark."
            return
        }

        let themeValue = String(themeArgument.dropFirst(Self.themePrefix.count))
        let requestedColorScheme: ColorScheme
        switch themeValue {
        case "light": requestedColorScheme = .light
        case "dark": requestedColorScheme = .dark
        default:
            chatURL = nil
            colorScheme = nil
            failureMessage = "The fixture theme must be light or dark."
            return
        }

        components.path = "/"
        components.queryItems = [URLQueryItem(name: "session", value: Self.sessionKey)]
        chatURL = components.url
        colorScheme = requestedColorScheme
        failureMessage = chatURL == nil ? "The fixture origin could not be formed." : nil
    }
}
#endif

/// Files another app shares to Tuner arrive as copies in the app's Inbox folder. Once read into the
/// draft, the copy is no longer needed.
enum SharedFileInbox {
    static func discardCopy(_ url: URL) {
        guard url.isFileURL else { return }
        let inbox = URL.documentsDirectory.appending(path: "Inbox").resolvingSymlinksInPath().path + "/"
        guard url.resolvingSymlinksInPath().path.hasPrefix(inbox) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
