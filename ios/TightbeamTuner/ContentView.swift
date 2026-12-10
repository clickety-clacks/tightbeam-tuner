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
}

/// Reports the docked keyboard's overlap with the sidebar, in sidebar coordinates.
private struct SidebarKeyboardOcclusionReader: UIViewRepresentable {
    let onChange: (CGFloat) -> Void

    fileprivate func makeUIView(context: Context) -> KeyboardOcclusionProbeView {
        let view = KeyboardOcclusionProbeView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onChange = onChange
        return view
    }

    fileprivate func updateUIView(_ view: KeyboardOcclusionProbeView, context: Context) {
        view.onChange = onChange
        view.updateOcclusion()
    }

    fileprivate final class KeyboardOcclusionProbeView: UIView {
        var onChange: ((CGFloat) -> Void)?
        private var keyboardScreenFrame: CGRect?
        private var observers: [NSObjectProtocol] = []
        private var lastOverlap: CGFloat = -1

        override func didMoveToWindow() {
            super.didMoveToWindow()
            removeKeyboardObservers()
            keyboardScreenFrame = nil
            guard window != nil else {
                publish(0)
                return
            }

            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification,
                                  object: nil, queue: .main) { [weak self] notification in
                    let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                    Task { @MainActor [weak self] in
                        self?.keyboardFrameDidChange(frame)
                    }
                },
                center.addObserver(forName: UIResponder.keyboardWillHideNotification,
                                  object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.keyboardFrameDidChange(nil)
                    }
                },
            ]
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            updateOcclusion()
        }

        deinit {
            removeKeyboardObservers()
        }

        func updateOcclusion() {
            guard let window, let keyboardScreenFrame else {
                publish(0)
                return
            }

            let keyboardFrame = window.convert(keyboardScreenFrame, from: window.screen.coordinateSpace)
            let sidebarFrame = convert(bounds, to: window)
            let intersection = sidebarFrame.intersection(keyboardFrame)
            let keyboardIsDocked = keyboardFrame.maxY >= window.bounds.maxY - 1
            let keyboardCoversSidebarWidth = !intersection.isNull
                && intersection.width >= sidebarFrame.width - 1
            guard keyboardIsDocked, keyboardCoversSidebarWidth else {
                publish(0)
                return
            }

            publish(min(sidebarFrame.height, max(0, sidebarFrame.maxY - keyboardFrame.minY)))
        }

        private func keyboardFrameDidChange(_ frame: CGRect?) {
            keyboardScreenFrame = frame
            updateOcclusion()
        }

        private func publish(_ overlap: CGFloat) {
            guard abs(overlap - lastOverlap) > 0.5 else { return }
            lastOverlap = overlap
            onChange?(overlap)
        }

        private func removeKeyboardObservers() {
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers.removeAll()
        }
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
                    composerInset: bridge.hostComposerActive ? composerHeight : 0)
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
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardShown = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardShown = false
            }
    }
}

private struct AgentNode: Identifiable {
    let agent: Agent
    let children: [AgentNode]
    let contextOnly: Bool

    var id: String { agent.id }
}

struct AgentListFilter {
    let words: [String]
    let archetypes: Set<String>

    var isActive: Bool { !words.isEmpty || !archetypes.isEmpty }

    func matches(_ agent: Agent) -> Bool {
        (archetypes.isEmpty || archetypes.contains(agent.archetype ?? ""))
            && words.allSatisfy { agent.name.localizedCaseInsensitiveContains($0) }
    }
}

struct AgentSectionCounts {
    let replied: Int
    let recent: Int
    let agents: Int

    init(replied: [Agent], recent: [Agent], agents: [Agent], filter: AgentListFilter) {
        self.replied = replied.filter { filter.matches($0) }.count
        self.recent = recent.filter { filter.matches($0) }.count
        self.agents = agents.filter { filter.matches($0) }.count
    }
}

/// The logo of the company that makes an agent's current harness, scaled with the text beside it.
struct HarnessMakerLogo: View {
    let maker: Agent.HarnessMaker
    @ScaledMetric private var size: CGFloat

    init(maker: Agent.HarnessMaker, size: CGFloat, relativeTo textStyle: Font.TextStyle) {
        self.maker = maker
        _size = ScaledMetric(wrappedValue: size, relativeTo: textStyle)
    }

    var body: some View {
        Image(maker.logo)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityLabel(maker.name)
    }
}

/// An agent's name with its harness maker's logo, archetype, model and effort as a caption below.
private struct AgentRowLabel: View {
    let agent: Agent
    var contextOnly = false
    var symbol: String?
    var waitingForReply = false

    var body: some View {
        let text = VStack(alignment: .leading, spacing: 1) {
            Text(agent.name)
                .foregroundStyle(contextOnly ? Color.nordicSecondaryText : Color.nordicText)
            if agent.rowDescription != nil || agent.harnessMaker != nil {
                HStack(spacing: 4) {
                    if let maker = agent.harnessMaker {
                        HarnessMakerLogo(maker: maker, size: 11, relativeTo: .caption)
                    }
                    if let rowDescription = agent.rowDescription {
                        Text(rowDescription)
                    }
                }
                .font(TunerTypography.caption)
                .foregroundStyle(Color.nordicSecondaryText)
            }
        }
        if waitingForReply {
            Label { text } icon: {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 16, height: 16)
                    .accessibilityLabel("Waiting for reply")
            }
        } else if let symbol {
            Label { text } icon: { Image(systemName: symbol) }
        } else {
            text
        }
    }
}

private struct AgentBranch: View {
    let node: AgentNode
    let filtering: Bool
    let selectedID: String?
    let waitingSessionKeys: Set<String>
    @Binding var collapsed: Set<String>

    private var rowBackground: Color {
        selectedID == node.id ? Color.nordicSelection : Color.nordicSurface
    }

    var body: some View {
        if node.children.isEmpty {
            NavigationLink(value: node.id) {
                AgentRowLabel(agent: node.agent, contextOnly: node.contextOnly,
                              waitingForReply: waitingSessionKeys.contains(node.id))
            }
            .listRowBackground(rowBackground)
        } else {
            DisclosureGroup(isExpanded: Binding(
                get: { filtering || !collapsed.contains(node.id) },
                set: { if $0 { collapsed.remove(node.id) } else { collapsed.insert(node.id) } }
            )) {
                ForEach(node.children) { child in
                    AgentBranch(node: child, filtering: filtering, selectedID: selectedID,
                                waitingSessionKeys: waitingSessionKeys,
                                collapsed: $collapsed)
                }
            } label: {
                NavigationLink(value: node.id) {
                    AgentRowLabel(agent: node.agent, contextOnly: node.contextOnly,
                                  waitingForReply: waitingSessionKeys.contains(node.id))
                }
            }
            .listRowBackground(rowBackground)
        }
    }
}

private struct AgentSectionHeader: View {
    let title: LocalizedStringKey
    let count: Int

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
            Text(count, format: .number)
                .font(TunerTypography.caption)
                .monospacedDigit()
                .foregroundStyle(Color.nordicInfoCount)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.nordicSelection, in: Capsule())
        }
        .font(TunerTypography.caption)
        .foregroundStyle(Color.nordicSecondaryText)
    }
}

private struct AgentSidebar: View {
    @Bindable var store: TunerStore
    let repliedFeed: RepliedFeed
    let openRepliedAgent: (String) -> Void
    @Binding var query: String
    @Binding var selectedArchetypes: Set<String>
    let isRegularWidthIPad: Bool
    @State private var collapsed: Set<String> = []
    @State private var showingRosterError = false
    @State private var keyboardBottomOverlap: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("maxRecents") private var maxRecents = 10
    @AppStorage("repliedSectionExpanded") private var repliedSectionExpanded = true
    @AppStorage("recentSectionExpanded") private var recentSectionExpanded = true
    @AppStorage("agentsSectionExpanded") private var agentsSectionExpanded = true

    private var words: [String] {
        query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private var listFilter: AgentListFilter {
        AgentListFilter(words: words, archetypes: selectedArchetypes)
    }

    private var keyboardClearance: CGFloat {
        guard isRegularWidthIPad, !dynamicTypeSize.isAccessibilitySize, listFilter.isActive else { return 0 }
        return keyboardBottomOverlap
    }

    private var archetypes: [String] {
        Array(Set(store.agents.compactMap(\.archetype))).sorted()
    }

    private var mainSectionAgents: [Agent] {
        repliedFeed.state.agentsInMainSection(from: store.agents)
    }

    private var waitingSessionKeys: Set<String> {
        Set(store.agents.compactMap { agent in
            repliedFeed.state.isWaitingForReply(agent.id) ? agent.id : nil
        })
    }

    private var visibleRoots: [AgentNode] {
        let agents = mainSectionAgents
        let ids = Set(agents.map(\.id))
        let filter = listFilter
        let filtering = filter.isActive
        var children: [String: [Agent]] = [:]
        var roots: [Agent] = []
        for agent in agents {
            if let parent = agent.parent, parent != agent.id, ids.contains(parent) {
                children[parent, default: []].append(agent)
            } else {
                roots.append(agent)
            }
        }
        let ordered: (Agent, Agent) -> Bool = {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        roots.sort(by: ordered)
        for key in Array(children.keys) { children[key]?.sort(by: ordered) }

        var visited: Set<String> = []
        func project(_ agent: Agent) -> AgentNode? {
            guard visited.insert(agent.id).inserted else { return nil }
            let descendants = (children[agent.id] ?? []).compactMap(project)
            let ownMatch = filter.matches(agent)
            guard !filtering || ownMatch || !descendants.isEmpty else { return nil }
            return AgentNode(agent: agent, children: descendants,
                             contextOnly: filtering && !ownMatch)
        }
        return roots.compactMap(project)
    }

    var body: some View {
        List(selection: $store.selectedID) {
            let filter = listFilter
            let replied = repliedFeed.state.agents(from: store.agents)
            let recents = repliedFeed.state.visibleRecentAgents(from: store.recentAgents, limit: maxRecents)
            let matchingReplied = replied.filter { filter.matches($0) }
            let matchingRecents = recents.filter { filter.matches($0) }
            let counts = AgentSectionCounts(replied: replied, recent: recents,
                                            agents: mainSectionAgents, filter: filter)
            if !replied.isEmpty {
                Section(isExpanded: $repliedSectionExpanded) {
                    ForEach(matchingReplied) { agent in
                        let waitingForReply = repliedFeed.state.rowIndicator(for: agent.id) == .waiting
                        NavigationLink(value: agent.id) {
                            AgentRowLabel(agent: agent,
                                          symbol: waitingForReply ? nil : "arrowshape.turn.up.left",
                                          waitingForReply: waitingForReply)
                        }
                        .simultaneousGesture(TapGesture().onEnded { openRepliedAgent(agent.id) })
                        .listRowBackground(store.selectedID == agent.id
                            ? Color.nordicSelection : Color.nordicSurface)
                    }
                } header: {
                    AgentSectionHeader(title: "Replies", count: counts.replied)
                }
            }
            if !recents.isEmpty {
                Section(isExpanded: $recentSectionExpanded) {
                    ForEach(matchingRecents) { agent in
                        NavigationLink(value: agent.id) {
                            let waitingForReply = repliedFeed.state.isWaitingForReply(agent.id)
                            AgentRowLabel(agent: agent, symbol: waitingForReply ? nil : "clock",
                                          waitingForReply: waitingForReply)
                        }
                        .listRowBackground(store.selectedID == agent.id
                            ? Color.nordicSelection : Color.nordicSurface)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                store.removeRecent(agent.id)
                            } label: {
                                Image(systemName: "xmark")
                            }
                            .accessibilityLabel("Remove from Recent")
                            .tint(Color.nordicDanger)
                        }
                    }
                } header: {
                    AgentSectionHeader(title: "Recent", count: counts.recent)
                }
            }
            Section(isExpanded: $agentsSectionExpanded) {
                ForEach(visibleRoots) { node in
                    AgentBranch(node: node, filtering: !words.isEmpty || !selectedArchetypes.isEmpty,
                                selectedID: store.selectedID, waitingSessionKeys: waitingSessionKeys,
                                collapsed: $collapsed)
                }
            } header: {
                AgentSectionHeader(title: "Agents", count: counts.agents)
            }
        }
        .nordicListStyle()
        .sheet(isPresented: $showingRosterError) {
            if let error = store.error {
                NavigationStack {
                    ScrollView {
                        Text(error)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                    .navigationTitle("Could not load agents")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showingRosterError = false }
                        }
                        ToolbarItem(placement: .primaryAction) {
                            Button("Copy") { UIPasteboard.general.string = error }
                        }
                    }
                }
            }
        }
        .onChange(of: store.error) { _, error in
            if error == nil { showingRosterError = false }
        }
        .background {
            GeometryReader { geometry in
                SidebarKeyboardOcclusionReader { keyboardBottomOverlap = $0 }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .accessibilityHidden(true)
            }
        }
        // Let filtered rows scroll above a docked iPad keyboard. Compact devices keep their
        // existing spacing, and oversized accessibility rows keep their existing behavior.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if keyboardClearance > 0 {
                Color.clear
                    .frame(height: keyboardClearance)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        .refreshable {
            // End the system refresh indicator while the heading shows fetch progress.
            _ = Task { await store.refresh() }
        }
        .searchable(text: $query, placement: .sidebar, prompt: "Filter agents")
        // Keep the archetype menu in the toolbar while searching.
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        .toolbar {
            if store.isLoading {
                ToolbarItem(placement: .topBarTrailing) {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Loading agents")
                }
            } else if store.error != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingRosterError = true
                    } label: {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(Color.nordicCaution)
                    }
                    .accessibilityLabel("Show agent list error")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Filter archetypes", systemImage: "line.3.horizontal.decrease.circle") {
                    ForEach(archetypes, id: \.self) { archetype in
                        Toggle(archetype, isOn: Binding(
                            get: { selectedArchetypes.contains(archetype) },
                            set: { selected in
                                if selected { selectedArchetypes.insert(archetype) }
                                else { selectedArchetypes.remove(archetype) }
                            }
                        ))
                    }
                }
            }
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

/// Photos in each agent's draft, kept in Application Support so they survive Tuner ending as the
/// text draft does. One folder per agent holds a manifest and one file per photo.
/// Send state is not kept: after a relaunch, sending the restored draft is a new message with a new
/// correlation, as it is for a restored text draft.
final class PhotoDraftStore {
    private struct Entry: Codable {
        let id: UUID
        let filename: String
        let mimeType: String
    }

    private let root: URL
    private var loaded: [String: [ChatHostBridge.Attachment]] = [:]

    init(root: URL = URL.applicationSupportDirectory.appending(path: "ComposerPhotoDrafts", directoryHint: .isDirectory)) {
        self.root = root
    }

    private func folder(for agentID: String) -> URL {
        root.appending(path: Data(agentID.utf8).map { String(format: "%02x", $0) }.joined(), directoryHint: .isDirectory)
    }

    func load(_ agentID: String) -> [ChatHostBridge.Attachment] {
        if let cached = loaded[agentID] { return cached }
        let folder = folder(for: agentID)
        let entries = (try? Data(contentsOf: folder.appending(path: "manifest.json")))
            .flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        let attachments = entries.compactMap { entry in
            (try? Data(contentsOf: folder.appending(path: entry.id.uuidString))).map {
                ChatHostBridge.Attachment(id: entry.id, filename: entry.filename, mimeType: entry.mimeType, data: $0)
            }
        }
        loaded[agentID] = attachments
        return attachments
    }

    func save(_ attachments: [ChatHostBridge.Attachment], for agentID: String) {
        loaded[agentID] = attachments
        let folder = folder(for: agentID)
        let manager = FileManager.default
        guard !attachments.isEmpty else {
            try? manager.removeItem(at: folder)
            return
        }
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            for attachment in attachments {
                let file = folder.appending(path: attachment.id.uuidString)
                if !manager.fileExists(atPath: file.path(percentEncoded: false)) {
                    try attachment.data.write(to: file, options: .atomic)
                }
            }
            let manifest = attachments.map { Entry(id: $0.id, filename: $0.filename, mimeType: $0.mimeType) }
            try JSONEncoder().encode(manifest).write(to: folder.appending(path: "manifest.json"), options: .atomic)
            let kept = Set(attachments.map(\.id.uuidString) + ["manifest.json"])
            for name in (try? manager.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? [] where !kept.contains(name) {
                try? manager.removeItem(at: folder.appending(path: name))
            }
        } catch {
            // The photos stay in the draft for this run; only their survival across a relaunch is lost.
        }
    }
}
