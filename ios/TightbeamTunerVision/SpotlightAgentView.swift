import SwiftUI
import UIKit

struct SpotlightAgentView: View {
    @Bindable var model: VisionAppModel
    let isImmersive: Bool
    let onOpenAgent: (Agent) -> Void
    let onToggleImmersive: () -> Void

    @State private var query = ""
    @State private var showingRosterError = false
    @FocusState private var searchFocused: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openWindow) private var openWindow

    init(
        model: VisionAppModel,
        isImmersive: Bool,
        onOpenAgent: @escaping (Agent) -> Void,
        onToggleImmersive: @escaping () -> Void
    ) {
        self.model = model
        self.isImmersive = isImmersive
        self.onOpenAgent = onOpenAgent
        self.onToggleImmersive = onToggleImmersive
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The page to open when the search field holds a web address rather than an agent search.
    private var queryURL: URL? {
        BrowserAddress.url(from: query)
    }

    private var searchResults: [Agent] {
        model.searchAgents(matching: query)
    }

    private var replies: [Agent] {
        model.repliesAgents
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 12)

            spotlightSearchField
                .padding(.horizontal, 20)
                .padding(.bottom, 14)

            Divider()
                .opacity(0.25)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if let queryURL {
                        openAddressSection(queryURL)
                    } else if !trimmedQuery.isEmpty {
                        searchResultsSection
                    }
                    if trimmedQuery.isEmpty || !replies.isEmpty {
                        repliesSection
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
        }
        .font(TunerTypography.body)
        .foregroundStyle(Color.nordicText)
        .sheet(isPresented: $model.showingSettings) {
            SettingsView(store: model.store, showing: $model.showingSettings)
                .interactiveDismissDisabled(!model.store.connection.isComplete)
        }
        .sheet(isPresented: Binding(get: { !model.whatsNew.isEmpty }, set: { if !$0 { model.whatsNew = [] } })) {
            WhatsNewView(notes: model.whatsNew)
        }
        .sheet(isPresented: $showingRosterError) {
            if let error = model.store.error {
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
        .onChange(of: model.store.error) { _, error in
            if error == nil { showingRosterError = false }
        }
        .onChange(of: model.store.connection) { _, _ in
            model.syncFeed()
        }
        .onChange(of: scenePhase) { oldPhase, newPhase in
            if oldPhase != .active && newPhase == .active {
                Task { await model.store.refresh() }
            } else if oldPhase == .active && newPhase != .active {
                model.store.persistRosterSnapshotIfAvailable()
            }
        }
        .task {
            model.startIfNeeded()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            // The narrower immersive panel has no room for the title beside "Exit Immersive".
            if !isImmersive {
                Text("Tightbeam Tuner")
                    .font(TunerTypography.sectionTitle)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            if model.store.isLoading {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Loading agents")
            } else if model.store.error != nil {
                Button {
                    showingRosterError = true
                } label: {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(Color.nordicCaution)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Show agent list error")
            }

            Spacer(minLength: 8)

            Button {
                onToggleImmersive()
            } label: {
                Label(isImmersive ? "Exit Immersive" : "Immersive", systemImage: "visionpro")
                    .font(TunerTypography.compactBody.weight(.semibold))
                    .lineLimit(1)
            }
            .buttonStyle(.borderedProminent)
            .tint(isImmersive ? Color.nordicDanger : Color.chatAccent)
            .controlSize(.regular)
            .fixedSize()

            Button {
                model.showingSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Settings")
        }
    }

    private var spotlightSearchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Color.nordicSecondaryText)

            TextField("Search agents or URL", text: $query)
                .font(TunerTypography.title)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($searchFocused)
                .onSubmit {
                    if let queryURL {
                        openAddress(queryURL)
                    } else if let top = searchResults.first {
                        selectAgent(top)
                    }
                }

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.nordicSecondaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var searchResultsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("Results", count: searchResults.count)

            if searchResults.isEmpty {
                Text("No matching agents")
                    .font(TunerTypography.compactBody)
                    .foregroundStyle(Color.nordicSecondaryText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            } else {
                VStack(spacing: 4) {
                    ForEach(searchResults) { agent in
                        SpotlightAgentRow(
                            agent: agent,
                            flameState: model.flameState(for: agent.id),
                            isOpen: model.openChatIDs.contains(agent.id)
                        ) {
                            selectAgent(agent)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var repliesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("Replies", count: replies.count)

            if replies.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "sparkle.magnifyingglass")
                        .font(.system(size: 26))
                        .foregroundStyle(Color.nordicSecondaryText)
                    Text("No active replies")
                        .font(TunerTypography.title)
                    Text("Search above to open any agent window. Waiting and replied chats stay listed here.")
                        .font(TunerTypography.supporting)
                        .foregroundStyle(Color.nordicSecondaryText)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
                .padding(.horizontal, 20)
            } else {
                VStack(spacing: 4) {
                    ForEach(replies) { agent in
                        SpotlightAgentRow(
                            agent: agent,
                            flameState: model.flameState(for: agent.id),
                            isOpen: model.openChatIDs.contains(agent.id)
                        ) {
                            onOpenAgent(agent)
                        }
                    }
                }
            }
        }
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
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
        .padding(.horizontal, 8)
    }

    private func openAddressSection(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Web")
                .font(TunerTypography.caption)
                .foregroundStyle(Color.nordicSecondaryText)
                .padding(.horizontal, 8)

            Button {
                openAddress(url)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "safari")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color.nordicSecondaryText)
                        .frame(width: 22, height: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Open in Browser")
                            .font(TunerTypography.title)
                            .foregroundStyle(Color.nordicText)
                        Text(url.absoluteString)
                            .font(TunerTypography.caption)
                            .foregroundStyle(Color.nordicSecondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityIdentifier("OpenAddress")
        }
    }

    private func openAddress(_ url: URL) {
        query = ""
        openBrowserWindow(url, model: model, with: openWindow)
    }

    private func selectAgent(_ agent: Agent) {
        query = ""
        onOpenAgent(agent)
    }
}

private struct SpotlightAgentRow: View {
    let agent: Agent
    let flameState: ChatFlameState
    let isOpen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                statusLeadingIcon
                    .frame(width: 22, height: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(agent.name)
                        .font(TunerTypography.title)
                        .foregroundStyle(Color.nordicText)
                        .lineLimit(1)

                    if agent.rowDescription != nil || agent.harnessMaker != nil {
                        HStack(spacing: 5) {
                            if let maker = agent.harnessMaker {
                                HarnessMakerLogo(maker: maker, size: 11, relativeTo: .caption)
                            }
                            if let rowDescription = agent.rowDescription {
                                Text(rowDescription)
                                    .lineLimit(1)
                            }
                        }
                        .font(TunerTypography.caption)
                        .foregroundStyle(Color.nordicSecondaryText)
                    }
                }

                Spacer(minLength: 8)

                if isOpen {
                    Image(systemName: "macwindow")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.nordicSecondaryText)
                        .accessibilityLabel("Window open")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isOpen ? Color.nordicSelection.opacity(0.6) : Color.clear)
        )
    }

    @ViewBuilder
    private var statusLeadingIcon: some View {
        switch flameState {
        case .working:
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Waiting for reply")
        case .answered:
            Image(systemName: "arrowshape.turn.up.left.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.chatOk)
                .accessibilityLabel("Replied")
        case .none:
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.nordicSecondaryText)
                .accessibilityHidden(true)
        }
    }
}
