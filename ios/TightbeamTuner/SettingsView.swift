import SwiftUI

struct SettingsView: View {
    let store: TunerStore
    @Binding var showing: Bool
    @State private var draft = Connection()
    @State private var discoveryError: String?
    @State private var connecting = false
    @State private var publicKey = ""
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("maxRecents") private var maxRecents = 10

    var body: some View {
        NavigationStack {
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
            .navigationTitle("Tightbeam Tuner")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if store.connection.isComplete {
                        Button("Cancel") { showing = false }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(connecting ? "Connecting…" : "Save and connect") {
                        connecting = true
                        store.save(draft)
                        Task {
                            await store.refresh()
                            connecting = false
                            if let error = store.error { discoveryError = error }
                            else { showing = false }
                        }
                    }
                    .disabled(!draft.isComplete || publicKey.isEmpty || connecting)
                }
            }
            .onAppear {
                draft = store.connection
                publicKey = (try? SSHKeyStore.publicKeyLine()) ?? ""
            }
        }
#if os(visionOS)
        .playsSoundPreviews()
#endif
    }

    private var connectionSettings: some View {
        ConnectionSettingsSection(draft: $draft, discoveryError: $discoveryError, publicKey: publicKey)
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
#endif
    }
}
