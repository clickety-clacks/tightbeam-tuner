import SwiftUI

struct SettingsView: View {
    let store: TunerStore
    @Binding var showing: Bool
#if os(visionOS)
    /// Whether the window Settings is in draws its tabs, as in the Immersive Space. Anywhere else they
    /// sit along the leading edge of the sheet.
    var windowDrawsTabs = false
    @AppStorage(VisionSettingsTab.defaultsKey) private var tab = VisionSettingsTab.general
#endif
    @State private var draft = Connection()
    @State private var connectionError: String?
    /// A new device is asked only for the Chat server, unless that doesn't say the rest.
    @State private var asksForAll = false
    @State private var connecting: Task<Void, Never>?
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("maxRecents") private var maxRecents = 10

#if os(visionOS)
    var body: some View {
        HStack(spacing: VisionSettingsTabStrip.gap) {
            if !windowDrawsTabs {
                VisionSettingsTabStrip()
                    .frame(width: VisionSettingsTabStrip.width, alignment: .leading)
                    .padding(.leading, VisionSettingsTabStrip.gap)
                    .zIndex(1)
            }
            // Each tab opens at its top, with nothing left pushed from another.
            page(tab.title) { sections(of: tab) }
                .id(tab)
        }
        .onAppear {
            startDraft()
            // Nothing else can be used before there is a connection.
            if !store.connection.isComplete { tab = .general }
        }
        .onDisappear { connecting?.cancel() }
        .playsSoundPreviews()
    }

    /// What each tab holds. A new setting goes in the tab of its kind.
    @ViewBuilder
    private func sections(of tab: VisionSettingsTab) -> some View {
        switch tab {
        case .general:
            // Once Tuner is connected, what is changed often comes before the connection.
            if store.connection.isComplete {
                appearanceSettings
                connectionSettings
            } else {
                connectionSettings
                appearanceSettings
            }
            about
            CurveSettingsSection()
        case .sounds:
            SoundVolumeSection()
        case .flames:
            FlameSettingsSection()
        case .gestures:
            VisionTurntableSettingsSection()
            VisionRowSettingsSection()
        case .safeArea:
            SafeAreaSettingsSection()
        case .following:
            VisionFollowSettingsSection()
        case .windowScaling:
            VisionEdgeScalingSection()
        }
    }
#else
    var body: some View {
        page("Tightbeam Tuner") {
            connectionSettings
            appearanceSettings
            agentListSettings
            about
        }
        .onDisappear { connecting?.cancel() }
    }
#endif

    /// A list of settings, with the buttons that close Settings.
    private func page(_ title: String, @ViewBuilder sections: () -> some View) -> some View {
        NavigationStack {
            settingsForm(sections())
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if store.connection.isComplete {
                        Button("Cancel") { showing = false }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(connecting == nil ? "Save and connect" : "Connecting…") {
                        connectionError = nil
                        connecting = Task {
                            do {
                                try await store.connect(to: draft)
                                // Already closed, and perhaps opened again since.
                                if !Task.isCancelled { showing = false }
                            } catch {
                                if error as? ChatServerError == .incomplete { asksForAll = true }
                                connectionError = error.localizedDescription
#if os(visionOS)
                                // Where the error shows.
                                if !Task.isCancelled { tab = .general }
#endif
                            }
                            connecting = nil
                        }
                    }
                    .disabled(draft.origin(draft.chatServer) == nil || connecting != nil)
                }
            }
#if !os(visionOS)
            .onAppear(perform: startDraft)
#endif
        }
    }

    @ViewBuilder
    private func settingsForm<Sections: View>(_ sections: Sections) -> some View {
#if DEBUG && os(visionOS)
        if let slider = ProcessInfo.processInfo.environment["TUNER_UITEST_SETTINGS_SLIDER"] {
            ScrollViewReader { proxy in
                form(sections).task {
                    await Task.yield()
                    proxy.scrollTo(slider, anchor: .top)
                }
            }
        } else {
            form(sections)
        }
#else
        form(sections)
#endif
    }

    private func form<Sections: View>(_ sections: Sections) -> some View {
        Form {
            Group { sections }
                .listRowBackground(Color.nordicSurface)
        }
        .nordicListStyle()
    }

    private func startDraft() {
        draft = store.connection
        asksForAll = store.connection.isComplete
    }

    private var connectionSettings: some View {
        ConnectionSettingsSection(draft: $draft, asksForAll: asksForAll, error: connectionError)
    }

    private var about: some View {
        Section("About") {
            LabeledContent("Version", value: ReleaseNotes.currentVersion)
            if let compatibility = ReleaseNotes.currentCompatibilityStatement {
                LabeledContent("Compatibility", value: compatibility)
            }
            NavigationLink("Release Notes") { ReleaseNotesView() }
        }
    }

    private var appearanceSettings: some View {
        Section("Appearance") {
            Picker("Theme", selection: $appearance) {
                Text("System").tag("system")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            }
#if os(visionOS)
            // The menu a picker opens is not presented in the Immersive Space.
            .pickerStyle(.segmented)
#endif
        }
    }

#if !os(visionOS)
    private var agentListSettings: some View {
        Section {
            Stepper(value: $maxRecents, in: 0...TunerStore.storedRecents) {
                LabeledContent("Recent agents", value: maxRecents == 0 ? "Off" : "\(maxRecents)")
            }
        } header: {
            Text("Agent list")
        } footer: {
            Text("How many recently opened agents appear above the agent tree.")
        }
    }
#endif
}
