import SwiftUI

/// Tuner outside the Immersive Space: one window like the iPad app, with the agent list on the left
/// and the chosen chat on the right. A web address typed in the list's field opens its page on the
/// right instead, and the open pages have a section of their own in the list. The Immersive button takes what is on the right into the Immersive Space.
struct VisionMainWindow: View {
    @Bindable var model: VisionAppModel
    let onEnterImmersive: () -> Void
    /// Settings or What's New, which can open over the window at launch, has been closed.
    let onSheetClosed: () -> Void

    @State private var sidebarQuery = ""
    @State private var selectedArchetypes: Set<String> = []
    @State private var reloadRequests = 0
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationSplitView {
            AgentSidebar(
                store: model.store,
                repliedFeed: model.repliedFeed,
                openRepliedAgent: { model.chooseChat($0) },
                query: $sidebarQuery,
                selectedArchetypes: $selectedArchetypes,
                isRegularWidthIPad: false,
                address: SidebarAddress(url: BrowserAddress.url(from:), pages: pastPages, open: openAddress),
                openPages: model.listedPages.map {
                    SidebarOpenPage(id: $0.request.windowKey, title: $0.title ?? BrowserSite.name(of: $0.url) ?? $0.url.absoluteString,
                                    url: $0.url, icon: $0.icon.flatMap(UIImage.init(data:)))
                },
                closePage: model.closeWindowPage,
                selection: Binding(get: { model.shownPage?.windowKey ?? model.store.selectedID }, set: choose)
            )
            .onSubmit(of: .search) {
                if let url = BrowserAddress.url(from: sidebarQuery) {
                    openAddress(url)
                } else if let top = model.searchAgents(matching: sidebarQuery).first {
                    sidebarQuery = ""
                    model.chooseChat(top.id)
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
                if model.sharePlay.canOffer {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("SharePlay", systemImage: "shareplay") { model.sharePlay.activate() }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { model.openSettings() }
                }
            }
        } detail: {
            detail
        }
        .font(TunerTypography.body)
        .sheet(isPresented: $model.showingSettings, onDismiss: onSheetClosed) {
            SettingsView(store: model.store, showing: $model.showingSettings)
                .interactiveDismissDisabled(!model.store.connection.isComplete)
        }
        .sheet(isPresented: Binding(get: { !model.whatsNew.isEmpty }, set: { if !$0 { model.whatsNew = [] } }), onDismiss: onSheetClosed) {
            WhatsNewView(notes: model.whatsNew)
        }
        .task { model.startIfNeeded() }
        .onChange(of: model.store.connection) { old, new in model.connectionChanged(from: old, to: new) }
        .onChange(of: model.shownChatID(windowInFront: scenePhase == .active), initial: true) { _, key in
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
            BrowserWindowView(page: model.browserPage(for: request)) { model.closeWindowPage(request.windowKey) }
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
                        if model.planUsageRemaining(for: agent.id) != nil {
                            ToolbarItem(placement: .topBarTrailing) {
                                ChatUsagePie(model: model, agentID: agent.id)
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

    /// A row chosen in the list: an agent's chat or an open page.
    private func choose(_ id: String?) {
        if let page = model.windowPages.first(where: { $0.windowKey == id }) {
            model.showPage(page)
        } else {
            model.chooseChat(id)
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
