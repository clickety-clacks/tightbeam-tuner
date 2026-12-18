import SwiftUI

/// Tuner outside the Immersive Space: one window like the iPad app, with the agent list on the left
/// and the chosen chat on the right. A web address typed in the list's field opens its page on the
/// right instead. The Immersive button takes what is on the right into the Immersive Space.
struct VisionMainWindow: View {
    @Bindable var model: VisionAppModel
    let onEnterImmersive: () -> Void
    /// What's New, shown after an update, has been closed.
    let onNotesClosed: () -> Void

    @State private var sidebarQuery = ""
    @State private var selectedArchetypes: Set<String> = []
    @State private var reloadRequests = 0
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationSplitView {
            AgentSidebar(
                store: model.store,
                repliedFeed: model.repliedFeed,
                openRepliedAgent: openAgent,
                query: $sidebarQuery,
                selectedArchetypes: $selectedArchetypes,
                isRegularWidthIPad: false,
                address: SidebarAddress(url: BrowserAddress.url(from:), pages: pastPages, open: openAddress)
            )
            .onSubmit(of: .search) {
                if let url = BrowserAddress.url(from: sidebarQuery) {
                    openAddress(url)
                } else if let top = model.searchAgents(matching: sidebarQuery).first {
                    sidebarQuery = ""
                    openAgent(top.id)
                } else if let page = pastPages(sidebarQuery).first {
                    openAddress(page.url)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button(action: onEnterImmersive) {
                    Label("Immersive", systemImage: "visionpro")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.chatAccent)
                .disabled(model.isOpeningImmersive)
                .padding(16)
            }
            .navigationTitle("Agents")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { model.showingSettings = true }
                }
            }
        } detail: {
            detail
        }
        .font(TunerTypography.body)
        .sheet(isPresented: $model.showingSettings) {
            SettingsView(store: model.store, showing: $model.showingSettings)
                .interactiveDismissDisabled(!model.store.connection.isComplete)
        }
        .sheet(isPresented: Binding(get: { !model.whatsNew.isEmpty }, set: { if !$0 { model.whatsNew = [] } }), onDismiss: onNotesClosed) {
            WhatsNewView(notes: model.whatsNew)
        }
        .task { model.startIfNeeded() }
        .onChange(of: model.store.connection) { old, new in model.connectionChanged(from: old, to: new) }
        .onChange(of: model.store.selectedID) { _, value in
            // Opening an agent in the Immersive Space chooses it too, which is not for this window.
            guard !model.isWindowClosedForImmersive, let value, let agent = model.store.agents.first(where: { $0.id == value }) else { return }
            model.showSelectedChat()
            model.store.select(agent)
            model.repliedFeed.markOpened(value)
        }
        .onChange(of: shownChatSessionKey, initial: true) { _, key in
            model.repliedFeed.updateShownSessionKey(key)
        }
        .onChange(of: scenePhase) { oldPhase, newPhase in
            if oldPhase != .active && newPhase == .active {
                Task { await model.store.refresh() }
            } else if oldPhase == .active && newPhase != .active {
                model.store.persistRosterSnapshotIfAvailable()
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let request = model.shownPage {
            BrowserWindowView(page: model.browserPage(for: request))
                .id(request.id)
        } else if let agent = model.store.selectedAgent, model.chatURL(for: agent.id) != nil {
            NavigationStack {
                VisionAgentChatContentView(model: model, agentID: agent.id, reloadRequests: reloadRequests)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Reload Chat", systemImage: "arrow.clockwise") {
                                model.recordWindowInteraction(for: agent.id)
                                reloadRequests += 1
                            }
                        }
                    }
            }
            .id(agent.id)
        } else {
            ContentUnavailableView("Choose an agent", systemImage: "bubble.left.and.bubble.right")
                .foregroundStyle(Color.nordicSecondaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The chat on the right while the window is in front, as on iPad: its replies are read as they
    /// arrive instead of being listed in Replies. None while the window is closed for Immersive, even
    /// if the system takes a moment to close it.
    private var shownChatSessionKey: String? {
        guard scenePhase == .active, !model.isWindowClosedForImmersive, model.shownPage == nil, let agent = model.store.selectedAgent,
              model.chatURL(for: agent.id) != nil else { return nil }
        return agent.id
    }

    /// Choosing an agent whose chat is already chosen, from Replies or with Return, still shows it
    /// and reads it.
    private func openAgent(_ id: String) {
        if model.store.selectedID == id {
            model.showSelectedChat()
            model.repliedFeed.markOpened(id)
        } else {
            model.store.selectedID = id
        }
    }

    /// Past pages whose title or address matches what is typed, the latest first.
    private func pastPages(_ query: String) -> [SidebarAddress.Page] {
        model.browserHistory.matching(query).map {
            SidebarAddress.Page(title: $0.title ?? $0.url.host() ?? $0.url.absoluteString, url: $0.url)
        }
    }

    private func openAddress(_ url: URL) {
        sidebarQuery = ""
        model.openBrowser(url)
    }
}
