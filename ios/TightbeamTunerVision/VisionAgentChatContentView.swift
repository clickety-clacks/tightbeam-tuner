import SwiftUI

struct VisionAgentChatContentView: View {
    let model: VisionAppModel
    let agentID: String
    let onClose: (() -> Void)?
    let onShowAgents: (() -> Void)?

    @State private var reloadToken = 0
    @State private var bridge: ChatHostBridge?
    @State private var bridgeURL: URL?
    @State private var composerHeight: CGFloat = 0

    init(
        model: VisionAppModel,
        agentID: String,
        onClose: (() -> Void)? = nil,
        onShowAgents: (() -> Void)? = nil
    ) {
        self.model = model
        self.agentID = agentID
        self.onClose = onClose
        self.onShowAgents = onShowAgents
        let initialURL = model.chatURL(for: agentID)
        _bridgeURL = State(initialValue: initialURL)
        _bridge = State(initialValue: initialURL.map { url in
            ChatHostBridge(
                chatURL: url,
                outgoingObserver: { outgoing in
                    model.repliedFeed.observePromptStatus(
                        outgoing.status,
                        sessionKey: outgoing.sessionKey,
                        correlationID: outgoing.correlationId
                    )
                }
            )
        })
    }

    private var agent: Agent? {
        model.agent(for: agentID)
    }

    private var title: String {
        model.displayName(for: agentID)
    }

    private var chatURL: URL? {
        model.chatURL(for: agentID)
    }

    private var flameState: ChatFlameState {
        model.flameState(for: agentID)
    }

    var body: some View {
        Group {
            if let url = chatURL, let activeBridge = resolvedBridge(for: url) {
                ChatWebView(
                    url: url,
                    reloadToken: reloadToken,
                    bridge: activeBridge,
                    composerInset: activeBridge.hostComposerActive ? composerHeight : 0,
                    onUserInteraction: {
                        model.recordWindowInteraction(for: agentID)
                    }
                )
                // As on iOS, the page runs under the composer and insets its own content.
                .ignoresSafeArea(.container, edges: .bottom)
                .safeAreaInset(edge: .top, spacing: 0) {
                    chatHeaderBar
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if activeBridge.hostComposerActive {
                        NativeChatComposer(
                            draft: model.draftBinding(for: agentID),
                            attachments: model.attachmentsBinding(for: agentID),
                            pasteState: model.pasteBinding(for: agentID),
                            bridge: activeBridge,
                            agent: agent,
                            glassHeight: nil,
                            onUserInteraction: {
                                model.recordWindowInteraction(for: agentID)
                            }
                        ) { _ in }
                        .padding(.bottom, 10)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
                    }
                }
                .simultaneousGesture(
                    TapGesture().onEnded {
                        model.recordWindowInteraction(for: agentID)
                    }
                )
            } else {
                ContentUnavailableView(
                    "Connection not configured",
                    systemImage: "network.slash",
                    description: Text("Configure your Tightbeam Chat server in Settings to open \(title).")
                )
                .safeAreaInset(edge: .top, spacing: 0) {
                    chatHeaderBar
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.chatBackground)
        .navigationTitle(title)
        .onAppear {
            syncBridge(for: chatURL)
        }
        .onChange(of: chatURL) { _, newURL in
            syncBridge(for: newURL)
        }
        .onChange(of: flameState) { old, _ in
            // The reply was just read, perhaps from the header or message field, which the page
            // cannot see. Let the page tell the gateway.
            if old == .answered { bridge?.webView?.evaluateJavaScript(ChatWebView.releaseReadsScript) }
        }
    }

    private var chatHeaderBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(TunerTypography.title)
                        .foregroundStyle(Color.nordicText)
                        .lineLimit(1)
                    statusBadge
                }
                if let agent, agent.rowDescription != nil || agent.harnessMaker != nil {
                    HStack(spacing: 4) {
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

            if let onShowAgents {
                Button(action: onShowAgents) {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Show Agents")
            }

            Button {
                model.recordWindowInteraction(for: agentID)
                reloadToken += 1
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Reload Chat")

            if let onClose {
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Close Chat")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch flameState {
        case .working:
            ProgressView()
                .controlSize(.mini)
                .accessibilityLabel("Waiting for reply")
        case .answered:
            Image(systemName: "arrowshape.turn.up.left.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.chatOk)
                .accessibilityLabel("Replied")
        case .none:
            EmptyView()
        }
    }

    private func resolvedBridge(for url: URL) -> ChatHostBridge? {
        if bridgeURL == url, let bridge {
            return bridge
        }
        return nil
    }

    private func syncBridge(for url: URL?) {
        guard let url else {
            bridge = nil
            bridgeURL = nil
            return
        }
        guard bridgeURL != url || bridge == nil else { return }
        bridgeURL = url
        bridge = ChatHostBridge(
            chatURL: url,
            outgoingObserver: { outgoing in
                model.repliedFeed.observePromptStatus(
                    outgoing.status,
                    sessionKey: outgoing.sessionKey,
                    correlationID: outgoing.correlationId
                )
            }
        )
    }
}
