import SwiftUI

/// The connection in Settings: which Tightbeam Tuner is connected to, and the setup code that
/// connects it. Until there is one, this is the first screen.
struct ConnectionSettingsSection: View {
    let store: TunerStore
    /// Called once Tuner is connected.
    let onConnected: () -> Void
    @State private var code = ""
    @State private var connecting = false
    @State private var failure: String?

    private static let installSteps = URL(string: "https://github.com/clickety-clacks/tightbeam#readme")!

    var body: some View {
        if !store.connection.isComplete {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Tuner needs your own Tightbeam").font(TunerTypography.title)
                    Text("Tightbeam runs your AI agents on a computer you control. Tuner shows those agents and lets you talk to them. It does nothing without one.")
                        .foregroundStyle(Color.nordicSecondaryText)
                }
                Link("How to install Tightbeam", destination: Self.installSteps)
            }
        }
        Section {
            if store.connection.isComplete {
                LabeledContent("Server", value: URL(string: store.connection.chatServer)?.host ?? store.connection.chatServer)
                LabeledContent("Tightbeam user", value: store.connection.tightbeamUser)
            }
            TextField("Setup code", text: $code)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit(connect)
            Button(connecting ? "Connecting…" : "Connect", action: connect)
                .disabled(connecting || code.isEmpty)
            if let failure {
                Text(failure).foregroundStyle(Color.nordicDanger)
            }
        } header: {
            Text("Connection")
        } footer: {
            Text(store.connection.isComplete
                 ? "To connect to another Tightbeam, or with a new access key, paste its setup code."
                 : "Paste the setup code from your Tightbeam Chat server. Whoever runs the server can print one.")
        }
    }

    private func connect() {
        guard !connecting, !code.isEmpty else { return }
        guard let setupCode = SetupCode(code) else {
            failure = "That isn't a Tuner setup code. Copy the whole code and paste it again."
            return
        }
        connecting = true
        failure = nil
        Task {
            do {
                try await store.connect(with: setupCode)
                code = ""
                onConnected()
            } catch {
                failure = error.localizedDescription
            }
            connecting = false
        }
    }
}
