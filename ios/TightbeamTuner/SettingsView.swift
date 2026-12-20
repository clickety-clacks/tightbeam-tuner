import SwiftUI

struct SettingsView: View {
    let store: TunerStore
    @Binding var showing: Bool
    @State private var draft = Connection()
    @State private var connectionError: String?
    /// A new device is asked only for the Chat server, unless that doesn't say the rest.
    @State private var asksForAll = false
    @State private var connecting: Task<Void, Never>?
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("maxRecents") private var maxRecents = 10

    var body: some View {
        NavigationStack {
            settingsForm
            .navigationTitle("Tightbeam Tuner")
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
                            }
                            connecting = nil
                        }
                    }
                    .disabled(draft.origin(draft.chatServer) == nil || connecting != nil)
                }
            }
            .onAppear {
                draft = store.connection
                asksForAll = store.connection.isComplete
            }
        }
        .onDisappear { connecting?.cancel() }
#if os(visionOS)
        .playsSoundPreviews()
#endif
    }

    @ViewBuilder
    private var settingsForm: some View {
#if DEBUG && os(visionOS)
        if let slider = ProcessInfo.processInfo.environment["TUNER_UITEST_SETTINGS_SLIDER"] {
            ScrollViewReader { proxy in
                form.task {
                    await Task.yield()
                    proxy.scrollTo(slider, anchor: .top)
                }
            }
        } else {
            form
        }
#else
        form
#endif
    }

    private var form: some View {
        Form {
            Group {
#if os(visionOS)
                // Once Tuner is connected, what is changed often comes before the connection.
                if store.connection.isComplete {
                    preferences
                    connectionSettings
                } else {
                    connectionSettings
                    preferences
                }
#else
                connectionSettings
                preferences
#endif
                Section("About") {
                    LabeledContent("Version", value: ReleaseNotes.currentVersion)
                    if let compatibility = ReleaseNotes.currentCompatibilityStatement {
                        LabeledContent("Compatibility", value: compatibility)
                    }
                    NavigationLink("Release Notes") { ReleaseNotesView() }
                }
            }
            .listRowBackground(Color.nordicSurface)
        }
        .nordicListStyle()
    }

    private var connectionSettings: some View {
        ConnectionSettingsSection(draft: $draft, asksForAll: asksForAll, error: connectionError)
    }

    @ViewBuilder
    private var preferences: some View {
#if os(visionOS)
        SoundVolumeSection()
#endif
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
#if !os(visionOS)
        Section {
            Stepper(value: $maxRecents, in: 0...TunerStore.storedRecents) {
                LabeledContent("Recent agents", value: maxRecents == 0 ? "Off" : "\(maxRecents)")
            }
        } header: {
            Text("Agent list")
        } footer: {
            Text("How many recently opened agents appear above the agent tree.")
        }
#else
        VisionImmersiveFollowSettingsSection()
        VisionRowSettingsSection()
        VisionEdgeScalingSection()
#endif
    }
}
