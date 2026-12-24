import SwiftUI

struct VisionAgentChatContentView: View {
    let model: VisionAppModel
    let agentID: String
    /// Reload requests from the window's reload button, which its host draws.
    let reloadRequests: Int
    /// In the Immersive Space, told where the composer is, for sharing the window (`ChatAttachmentCapture`).
    let captureProbe: SharedWindowViewProbe?

    @State private var bridge: ChatHostBridge?
    @State private var bridgeURL: URL?
    @State private var composerHeight: CGFloat = 0
    @Environment(\.panelWebPages) private var panelWebPages

    init(
        model: VisionAppModel,
        agentID: String,
        reloadRequests: Int = 0,
        captureProbe: SharedWindowViewProbe? = nil
    ) {
        self.model = model
        self.agentID = agentID
        self.reloadRequests = reloadRequests
        self.captureProbe = captureProbe
        let initialURL = model.chatURL(for: agentID)
        _bridgeURL = State(initialValue: initialURL)
        _bridge = State(initialValue: initialURL.map { Self.makeBridge(url: $0, agentID: agentID, model: model) })
    }

    private static func makeBridge(url: URL, agentID: String, model: VisionAppModel) -> ChatHostBridge {
        let bridge = ChatHostBridge(
            chatURL: url,
            outgoingObserver: { [feed = model.repliedFeed] outgoing in
                feed.observePromptStatus(outgoing.status, sessionKey: outgoing.sessionKey,
                                         correlationID: outgoing.correlationId)
            },
            sceneHost: model.playground,
            shouldShowSceneLinks: { (model.isImmersiveActive || model.isOpeningImmersive) && model.openChatIDs.contains(agentID) }
        )
        bridge.promptSubmitted = { [feed = model.repliedFeed] key in feed.observeNativeSubmission(to: key) }
        return bridge
    }

    private var agent: Agent? {
        model.agent(for: agentID)
    }

    private var title: String {
        model.displayName(for: agentID)
    }

    private var chatURL: URL? {
        let url = model.chatURL(for: agentID)
        #if DEBUG
        return url.map { UITestZoomKeys.chatURL($0, immersive: panelWebPages != nil) }
        #else
        return url
        #endif
    }

    private var flameState: ChatFlameState {
        model.flameState(for: agentID)
    }

    var body: some View {
        Group {
            if let url = chatURL, let activeBridge = resolvedBridge(for: url) {
                ChatWebView(
                    url: url,
                    reloadToken: reloadRequests,
                    bridge: activeBridge,
                    composerInset: activeBridge.hostComposerActive ? composerHeight : 0,
                    onUserInteraction: {
                        model.recordWindowInteraction(for: agentID)
                    },
                    // Safari would end Immersive, so links open in Tuner's browser: a window of
                    // their own there, the right side of the window outside.
                    onOpenLink: { model.openBrowser($0) }
                )
                // The representable installs its page's script handler at creation.
                .id(ObjectIdentifier(activeBridge))
                .onChange(of: ObjectIdentifier(activeBridge), initial: true) {
                    if let panelWebPages {
                        model.bindSceneChat(activeBridge, window: agentID)
                        panelWebPages.add { [weak activeBridge, weak model, agentID] in
                            activeBridge?.webView?.removeFromSuperview()
                            if let activeBridge { model?.unbindSceneChat(activeBridge, window: agentID) }
                        }
                    }
                }
                // As on iOS, the page runs under the composer and insets its own content.
                .ignoresSafeArea(.container, edges: .bottom)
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
                        .onGeometryChange(for: CGRect.self) {
                            $0.frame(in: .named(ComposerPopoverHost.coordinateSpace))
                        } action: { [captureProbe] in captureProbe?.composerFrame = $0 }
                        .onDisappear { [captureProbe] in captureProbe?.composerFrame = nil }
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

    private func resolvedBridge(for url: URL) -> ChatHostBridge? {
        if bridgeURL == url, let bridge {
            return bridge
        }
        return nil
    }

    private func syncBridge(for url: URL?) {
        guard let url else {
            if let bridge { model.unbindSceneChat(bridge, window: agentID) }
            bridge = nil
            bridgeURL = nil
            return
        }
        guard bridgeURL != url || bridge == nil else { return }
        if let bridge { model.unbindSceneChat(bridge, window: agentID) }
        bridgeURL = url
        bridge = Self.makeBridge(url: url, agentID: agentID, model: model)
    }
}

/// A chat window's title, floating on its own above the window with no panel behind it: the
/// agent's name with its reply state, and under it the harness maker's logo with the agent's
/// archetype and model, as in the iPhone agent list. Both lines are twice the list's size.
struct ChatWindowTitle: View {
    let model: VisionAppModel
    let agentID: String

    static let nameFont = Font.custom("DM Sans", size: 34, relativeTo: .headline).weight(.semibold)
    static let detailsFont = Font.custom("DM Sans", size: 24, relativeTo: .caption).weight(.semibold)

    var body: some View {
        let agent = model.agent(for: agentID)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Text(model.displayName(for: agentID))
                    .font(Self.nameFont)
                    .lineLimit(1)
                statusBadge
            }
            if let agent, agent.rowDescription != nil || agent.harnessMaker != nil {
                HStack(spacing: 8) {
                    if let maker = agent.harnessMaker {
                        HarnessMakerLogo(maker: maker, size: 22, relativeTo: .caption)
                    }
                    if let rowDescription = agent.rowDescription {
                        Text(rowDescription)
                            .lineLimit(1)
                    }
                }
                .font(Self.detailsFont)
                .opacity(0.8)
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.45), radius: 3)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch model.flameState(for: agentID) {
        case .working:
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Waiting for reply")
        case .answered:
            Image(systemName: "arrowshape.turn.up.left.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Color.chatOk)
                .accessibilityLabel("Replied")
        case .none:
            EmptyView()
        }
    }
}
