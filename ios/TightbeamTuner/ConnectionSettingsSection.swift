import SwiftUI

/// The connection in Settings: the Chat server, and the gateway and Tightbeam user it is set up
/// with. Settings saves the draft.
struct ConnectionSettingsSection: View {
    @Binding var draft: Connection
    let asksForAll: Bool
    /// Why the connection failed.
    let error: String?

    var body: some View {
        Section {
            TextField("Chat server URL", text: $draft.chatServer)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                .autocorrectionDisabled()
            if asksForAll {
                TextField("Gateway URL", text: $draft.gateway)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                TextField("Tightbeam user", text: $draft.tightbeamUser)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            if let error {
                Text(error).foregroundStyle(Color.nordicDanger)
            }
        } header: {
            Text("Chat")
        } footer: {
            Text(verbatim: "Tuner gets everything from your Tightbeam Chat server, such as https://chat.example.com.")
        }
    }
}
