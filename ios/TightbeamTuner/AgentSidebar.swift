import SwiftUI
import UIKit

/// Web pages the Vision Pro list offers while its filter field is typed in: `url` reads a typed
/// address, `pages` finds past pages matching the text, and `open` shows a page.
struct SidebarAddress {
    struct Page: Identifiable {
        let title: String
        let url: URL

        var id: URL { url }
    }

    let url: (String) -> URL?
    let pages: (String) -> [Page]
    let open: (URL) -> Void
}

/// A web page open in the Vision Pro window, as a row in its list.
struct SidebarOpenPage: Identifiable {
    let id: String
    let title: String
    let url: URL
    let icon: UIImage?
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

/// An agent's name with its harness maker's logo, archetype, model and effort as a caption below.
private struct AgentRowLabel: View {
    let agent: Agent
    var contextOnly = false
    var symbol: String?
    var waitingForReply = false
    var decisionPill: DecisionPill?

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
        if let decisionPill {
            Label { text } icon: { DecisionPillDot(pill: decisionPill) }
        } else if waitingForReply {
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

    private var agentLink: some View {
        NavigationLink(value: node.id) {
            AgentRowLabel(agent: node.agent, contextOnly: node.contextOnly,
                          waitingForReply: waitingSessionKeys.contains(node.id))
        }
    }

    var body: some View {
        if node.children.isEmpty {
            agentLink.listRowBackground(rowBackground)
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
                agentLink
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

/// The agent list: Replies, Recent and every agent, with the filter field and archetype menu.
/// The iPhone and iPad app shows it beside or over the chat; the Vision Pro window shows it beside
/// the chat, and offers web pages too: a typed address first, and past pages after the agents.
struct AgentSidebar: View {
    @Bindable var store: TunerStore
    let repliedFeed: RepliedFeed
    let openRepliedAgent: (String) -> Void
    @Binding var query: String
    @Binding var selectedArchetypes: Set<String>
    let isRegularWidthIPad: Bool
    /// Vision Pro only: the web pages offered as the filter field is typed in.
    let address: SidebarAddress?
    /// Vision Pro only: the web pages open in the window, and what closes one, by its ID.
    let openPages: [SidebarOpenPage]
    let closePage: (String) -> Void
    /// Vision Pro only: takes the chosen agent or open page in place of the store.
    let selection: Binding<String?>?
    @State private var collapsed: Set<String> = []
    @State private var showingRosterError = false
    @State private var keyboardBottomOverlap: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("maxRecents") private var maxRecents = 10
    @AppStorage("repliedSectionExpanded") private var repliedSectionExpanded = true
    @AppStorage("recentSectionExpanded") private var recentSectionExpanded = true
    @AppStorage("pagesSectionExpanded") private var pagesSectionExpanded = true
    @AppStorage("agentsSectionExpanded") private var agentsSectionExpanded = true

    init(store: TunerStore, repliedFeed: RepliedFeed, openRepliedAgent: @escaping (String) -> Void,
         query: Binding<String>, selectedArchetypes: Binding<Set<String>>, isRegularWidthIPad: Bool,
         address: SidebarAddress? = nil, openPages: [SidebarOpenPage] = [],
         closePage: @escaping (String) -> Void = { _ in }, selection: Binding<String?>? = nil) {
        self.store = store
        self.repliedFeed = repliedFeed
        self.openRepliedAgent = openRepliedAgent
        _query = query
        _selectedArchetypes = selectedArchetypes
        self.isRegularWidthIPad = isRegularWidthIPad
        self.address = address
        self.openPages = openPages
        self.closePage = closePage
        self.selection = selection
    }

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

    private var rosterErrorTitle: LocalizedStringKey {
        store.error == ChatServerError.tooOld.localizedDescription ? "Chat needs updating" : "Could not load agents"
    }

    var body: some View {
        List(selection: selection ?? $store.selectedID) {
#if os(visionOS)
            // The toolbar has no room for it on visionOS, and would hide it in a menu.
            if store.error != nil {
                Button { showingRosterError = true } label: {
                    Label(rosterErrorTitle, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Color.nordicCaution)
                }
                .listRowBackground(Color.nordicSurface)
            }
#endif
            if let address, let url = address.url(query) {
                webSection("Web address") {
                    webRow("Open in Browser", url: url, systemImage: "safari") { address.open(url) }
                        .accessibilityIdentifier("OpenAddress")
                }
            }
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
                                          waitingForReply: waitingForReply,
                                          decisionPill: repliedFeed.state.decisionPill(for: agent.id))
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
#if os(visionOS)
            if !openPages.isEmpty {
                let matchingPages = openPages.filter { page in
                    words.allSatisfy { "\(page.title) \(page.url.absoluteString)".localizedCaseInsensitiveContains($0) }
                }
                Section(isExpanded: $pagesSectionExpanded) {
                    ForEach(matchingPages) { page in
                        NavigationLink(value: page.id) {
                            Label {
                                Text(page.title)
                                    .foregroundStyle(Color.nordicText)
                                    .lineLimit(1)
                            } icon: {
                                BrowserSiteIcon(icon: page.icon, siteName: BrowserSite.name(of: page.url) ?? page.title, size: 24)
                            }
                        }
                        .accessibilityIdentifier("OpenPage")
                        .listRowBackground(selection?.wrappedValue == page.id
                            ? Color.nordicSelection : Color.nordicSurface)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                closePage(page.id)
                            } label: {
                                Image(systemName: "xmark")
                            }
                            .accessibilityLabel("Close Page")
                            .tint(Color.nordicDanger)
                        }
                    }
                } header: {
                    AgentSectionHeader(title: "Web Pages", count: matchingPages.count)
                }
            }
#endif
            Section(isExpanded: $agentsSectionExpanded) {
                ForEach(visibleRoots) { node in
                    AgentBranch(node: node, filtering: filter.isActive,
                                selectedID: store.selectedID, waitingSessionKeys: waitingSessionKeys,
                                collapsed: $collapsed)
                }
            } header: {
                AgentSectionHeader(title: "Agents", count: counts.agents)
            }
            if let address {
                let typed = address.url(query)
                let pages = address.pages(query).filter { $0.url != typed }
                if !pages.isEmpty {
                    webSection("Web") {
                        ForEach(pages) { page in
                            webRow(page.title, url: page.url, systemImage: "clock") { address.open(page.url) }
                                .accessibilityIdentifier("HistorySuggestion")
                        }
                    }
                }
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
                    .navigationTitle(rosterErrorTitle)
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
#if os(iOS)
        // Behind the list and its clearance together. Were it behind the list alone, the clearance
        // would take it off the keyboard, so there would be none, so it would be on it again, and
        // Tuner would stop there, laying out the list for ever.
        .background {
            GeometryReader { geometry in
                SidebarKeyboardOcclusionReader { keyboardBottomOverlap = $0 }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .accessibilityHidden(true)
            }
        }
#endif
        .refreshable {
            // End the system refresh indicator while the heading shows fetch progress.
            _ = Task { await store.refresh() }
        }
#if os(visionOS)
        // The sidebar placement shows no field on visionOS. Here the field also takes web addresses.
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Search agents or URL")
        // A web address is typed as it is.
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
#else
        .searchable(text: $query, placement: .sidebar, prompt: "Filter agents")
#endif
        // Keep the archetype menu in the toolbar while searching.
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        .toolbar {
            if store.isLoading {
                ToolbarItem(placement: .topBarTrailing) {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Loading agents")
                }
            }
#if !os(visionOS)
            if !store.isLoading, store.error != nil {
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
#endif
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

    private func webSection(_ title: LocalizedStringKey, @ViewBuilder rows: () -> some View) -> some View {
        Section {
            rows()
        } header: {
            Text(title)
                .font(TunerTypography.caption)
                .foregroundStyle(Color.nordicSecondaryText)
        }
    }

    private func webRow(_ title: String, url: URL, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .foregroundStyle(Color.nordicText)
                    Text(url.absoluteString)
                        .font(TunerTypography.caption)
                        .foregroundStyle(Color.nordicSecondaryText)
                        .truncationMode(.middle)
                }
                .lineLimit(1)
            } icon: {
                Image(systemName: systemImage)
            }
        }
        .listRowBackground(Color.nordicSurface)
    }
}

#if os(iOS)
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
#endif
