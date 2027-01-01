import SwiftUI
import WebKit

/// One web page on the right of the window outside the Immersive Space: close, back, forward, reload
/// and the page address in the toolbar, and the page below.
struct BrowserWindowView: View {
    let page: BrowserPage
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            BrowserPageContent(page: page)
                .ignoresSafeArea(.container, edges: .bottom)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        Button("Close Page", systemImage: "xmark", action: onClose)
                        BrowserBackButton(page: page)
                        BrowserForwardButton(page: page)
                    }

                    ToolbarItem(placement: .principal) {
                        BrowserAddressField(page: page)
                    }

                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if page.isLoading {
                            BrowserStopButton(page: page)
                        } else {
                            Button { page.reload() } label: {
                                Label("Reload", systemImage: "arrow.clockwise")
                            }
                        }
                        BrowserOpenInSafariButton(page: page)
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
        }
        .navigationTitle(page.title ?? page.url?.host() ?? "Browser")
    }
}

/// One web page as a panel in the Immersive Space. Its bar holds back, forward, the address, Copy,
/// Paste and Open in Safari; reload and close sit under the panel, as on a chat window.
///
/// The Immersive Space shows no menus, so selecting text in the page offers no Copy and holding in
/// a field offers no Paste. The bar's Copy copies the page's selected text, and its Paste pastes
/// into the page's field being typed in. With a pop-up open over the page, both act on the pop-up.
struct BrowserPanelView: View {
    let page: BrowserPage

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                BrowserBackButton(page: page)
                BrowserForwardButton(page: page)
                BrowserAddressField(page: page)
                    .frame(maxWidth: .infinity)
                if page.isLoading {
                    BrowserStopButton(page: page)
                }
                Button { (page.popup ?? page).webView.copy(nil) } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                Button { (page.popup ?? page).webView.paste(nil) } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
                BrowserOpenInSafariButton(page: page)
            }
            .labelStyle(.iconOnly)
            .buttonBorderShape(.circle)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            BrowserPageContent(page: page)
        }
    }
}

/// The page, and over it any pop-up it opened, such as a site's sign-in window.
private struct BrowserPageContent: View {
    let page: BrowserPage

    var body: some View {
        ZStack {
            BrowserWebView(page: page)
            if let popup = page.popup {
                Color.black.opacity(0.35)
                    .onTapGesture {}
                BrowserPopupView(popup: popup) { page.closePopup() }
                    .padding(32)
            }
        }
    }
}

/// A pop-up window a page opened: its title and site, a button that closes it, and its page.
private struct BrowserPopupView: View {
    let popup: BrowserPage
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(popup.title ?? popup.url?.host() ?? "Pop-up")
                        .font(.headline)
                        .lineLimit(1)
                    if popup.title != nil, let host = popup.url?.host() {
                        Text(host)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Button(action: onClose) {
                    Label("Close Pop-up", systemImage: "xmark")
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.circle)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            BrowserWebView(page: popup)
        }
        .frame(maxWidth: 640)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityIdentifier("BrowserPopup")
    }
}

/// A browser window's title, in the type of a chat window's: the page's title, and under it the
/// site it is on.
struct BrowserWindowTitle: View {
    let page: BrowserPage

    var body: some View {
        let host = page.url?.host()
        VStack(alignment: .leading, spacing: 4) {
            Text(page.title ?? host ?? "Browser")
                .font(ChatWindowTitle.nameFont)
                .lineLimit(1)
            if page.title != nil, let host {
                Text(host)
                    .font(ChatWindowTitle.detailsFont)
                    .lineLimit(1)
                    .opacity(0.8)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct BrowserBackButton: View {
    let page: BrowserPage

    var body: some View {
        Button { page.webView.goBack() } label: {
            Label("Back", systemImage: "chevron.backward")
        }
        .disabled(!page.canGoBack)
    }
}

private struct BrowserForwardButton: View {
    let page: BrowserPage

    var body: some View {
        Button { page.webView.goForward() } label: {
            Label("Forward", systemImage: "chevron.forward")
        }
        .disabled(!page.canGoForward)
    }
}

private struct BrowserStopButton: View {
    let page: BrowserPage

    var body: some View {
        Button { page.webView.stopLoading() } label: {
            Label("Stop", systemImage: "xmark")
        }
    }
}

/// Sites' passkeys and saved passwords are offered by Safari, not by web pages inside other apps.
private struct BrowserOpenInSafariButton: View {
    let page: BrowserPage
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            if let url = page.url { openURL(url) }
        } label: {
            Label("Open in Safari", systemImage: "safari")
        }
        .disabled(page.url == nil)
        .help("Open in Safari to sign in with a passkey or saved password")
    }
}

/// The page's address, editable: Return opens what was typed.
private struct BrowserAddressField: View {
    let page: BrowserPage
    @State private var address = ""
    @FocusState private var addressFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: page.url?.scheme == "https" ? "lock.fill" : "globe")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Address", text: $address)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.go)
                .focused($addressFocused)
                .onSubmit {
                    if let url = BrowserAddress.url(from: address) { page.load(url) }
                    addressFocused = false
                }
                .accessibilityLabel("Page address")
                .accessibilityIdentifier("BrowserAddress")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minWidth: 200, idealWidth: 560, maxWidth: 640)
        .background(.regularMaterial, in: Capsule())
        .onAppear { address = page.url?.absoluteString ?? "" }
        .onChange(of: page.url) { _, url in
            if !addressFocused { address = url?.absoluteString ?? "" }
        }
        .onChange(of: addressFocused) { _, focused in
            if focused { page.onInteraction?() }
            if !focused { address = page.url?.absoluteString ?? "" }
        }
    }
}

/// The page shown in one browser window, and what its toolbar shows.
@MainActor @Observable
final class BrowserPage: NSObject, WKNavigationDelegate, WKUIDelegate {
    @ObservationIgnored let webView: WKWebView
    private(set) var url: URL?
    private(set) var title: String?
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    enum NavigationPhase: String {
        case idle, loading, loaded, failed
    }

    private(set) var navigationPhase: NavigationPhase = .idle
    @ObservationIgnored private var navigationInFlight: WKNavigation?
    @ObservationIgnored private var lastNavigationPhase: NavigationPhase = .idle
    private(set) var isLoading = false
    /// How much of the page has loaded, from 0 to 1.
    private(set) var loadProgress = 0.0
    /// How many times its usual size the page is shown.
    private(set) var zoom = 1.0
    /// The icon of the site the page is on, once found.
    private(set) var siteIcon: UIImage?
    /// The icon as a small PNG, to keep across launches.
    private(set) var siteIconData: Data?
    /// A window the page opened with script, such as a site's sign-in pop-up, shown over the page
    /// until it closes itself or is closed.
    private(set) var popup: BrowserPage?
    /// Told when the person touches, scrolls or types in the page or its pop-up.
    @ObservationIgnored var onInteraction: (() -> Void)?
    @ObservationIgnored var onOpenLink: ((URL) -> Void)?
    @ObservationIgnored private weak var opener: BrowserPage?
    @ObservationIgnored private let history: BrowserHistory?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var iconSearch: Task<Void, Never>?

    /// The name of the site the page is on.
    var siteName: String { BrowserSite.name(of: url) ?? title ?? "Browser" }

    /// A page in a window of its own, loading `url`.
    /// `title` and `siteIconData` stand in until the page has loaded.
    convenience init(url: URL, zoom: Double = 1, title: String? = nil, siteIconData: Data? = nil, history: BrowserHistory?) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let interaction = InteractionHandler()
        configuration.userContentController.add(interaction, contentWorld: .defaultClient, name: InteractionHandler.name)
        configuration.userContentController.addUserScript(WKUserScript(
            source: InteractionHandler.script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient
        ))
        self.init(configuration: configuration, url: url, history: history)
        self.zoom = zoom
        self.title = title
        self.siteIconData = siteIconData
        siteIcon = siteIconData.flatMap(UIImage.init(data:))
        interaction.page = self
        BrowserCookies.afterRestore { [weak self] in
            self?.webView.load(URLRequest(url: url))
        }
    }

    /// A pop-up `opener` opened. WebKit loads it, in the web view made with the configuration it
    /// gave, so the pop-up and its opener can reach each other.
    private convenience init(popupOf opener: BrowserPage, configuration: WKWebViewConfiguration) {
        self.init(configuration: configuration, url: nil, history: nil)
        self.opener = opener
    }

    private init(configuration: WKWebViewConfiguration, url: URL?, history: BrowserHistory?) {
        webView = WKWebView(frame: .zero, configuration: configuration)
        self.url = url
        self.history = history
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isInspectable = true
        observations = [
            webView.observe(\.url, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { if let url = view.url { self?.urlChanged(url) } }
            },
            webView.observe(\.title, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.titleChanged(view.title) }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.canGoBack = view.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.canGoForward = view.canGoForward }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.isLoading = view.isLoading }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.loadProgress = view.estimatedProgress }
            },
        ]
    }

    func load(_ url: URL) {
        urlChanged(url)
        webView.load(URLRequest(url: url))
    }

    func reload() {
        if webView.url == nil, let url {
            webView.load(URLRequest(url: url))
        } else {
            webView.reload()
        }
    }

    /// Zooms the page, or the pop-up over it, by the same steps as chats.
    func changeZoom(_ change: ChatPageZoomChange) {
        let page = popup ?? self
        if let zoom = change.zoom(from: page.zoom) { page.zoom = zoom }
    }

    /// Closes the pop-up shown over the page.
    func closePopup() {
        popup = nil
    }

    /// An icon belongs to its site, so it goes when the page moves to another.
    private func urlChanged(_ newURL: URL) {
        if newURL.host() != url?.host() {
            iconSearch?.cancel()
            siteIcon = nil
            siteIconData = nil
        }
        url = newURL
    }

    private func findSiteIcon() {
        iconSearch?.cancel()
        iconSearch = Task { [weak self] in
            // Lets go of the page before fetching, so a slow icon does not keep a closed one open.
            guard let addresses = await self?.iconAddresses() else { return }
            let icon = await BrowserSite.icon(at: addresses)
            guard !Task.isCancelled, let icon else { return }
            self?.siteIcon = icon
            self?.siteIconData = icon.preparingThumbnail(of: CGSize(width: 64, height: 64))?.pngData()
        }
    }

    private func iconAddresses() async -> [URL] {
        await BrowserSite.iconAddresses(for: webView)
    }

    private func titleChanged(_ newTitle: String?) {
        title = newTitle.flatMap { $0.isEmpty ? nil : $0 }
        // A page that names itself after it loads keeps that name in the history.
        if let title, let url = webView.url, !webView.isLoading {
            history?.updateTitle(title, for: url)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        navigationInFlight = navigation
        navigationPhase = .loading
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationFailed(navigation, error: error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationFailed(navigation, error: error)
    }

    private func navigationFailed(_ navigation: WKNavigation?, error: Error) {
        guard navigation === navigationInFlight else { return }
        let failure = error as NSError
        if failure.domain == NSURLErrorDomain, failure.code == NSURLErrorCancelled {
            navigationPhase = lastNavigationPhase
            navigationInFlight = nil
        } else {
            finishNavigation(.failed)
        }
    }

    private func finishNavigation(_ phase: NavigationPhase) {
        navigationInFlight = nil
        lastNavigationPhase = phase
        navigationPhase = phase
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if navigation === navigationInFlight { finishNavigation(.loaded) }
        if let url = webView.url { history?.record(url, title: title) }
        if opener == nil { findSiteIcon() }
    }

    /// Main-frame links are handled here. WebKit asks the UI delegate about new windows.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.targetFrame?.isMainFrame == true, openLink(action, leaving: webView.url) {
            decisionHandler(.cancel)
        } else {
            decisionHandler(.allow)
        }
    }

    private func openLink(_ action: WKNavigationAction, leaving currentDocument: URL? = nil) -> Bool {
        guard action.navigationType == .linkActivated, let url = action.request.url,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let onOpenLink else {
            return false
        }
        if let currentDocument, isFragmentLink(url, in: currentDocument) { return false }
        onOpenLink(url)
        return true
    }

    private func isFragmentLink(_ url: URL, in currentDocument: URL) -> Bool {
        guard var destination = URLComponents(url: url, resolvingAgainstBaseURL: true),
              destination.fragment != nil,
              var document = URLComponents(url: currentDocument, resolvingAgainstBaseURL: true) else {
            return false
        }
        destination.fragment = nil
        document.fragment = nil
        return destination == document
    }

    /// A link opens in its own Tuner window. Script pop-ups stay over their opener so a sign-in
    /// can report back.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil, openLink(action) { return nil }
        if action.navigationType == .other && opener == nil {
            let popup = BrowserPage(popupOf: self, configuration: configuration)
            self.popup = popup
            return popup.webView
        }
        if action.targetFrame == nil { webView.load(action.request) }
        return nil
    }

    /// The pop-up closed itself, as a sign-in pop-up does once it has reported back.
    func webViewDidClose(_ webView: WKWebView) {
        if let opener, opener.popup === self { opener.popup = nil }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finishNavigation(.failed)
        reload()
    }
}

/// Hears from a page, as chats do, that the person is using it. A pop-up shares its opener's
/// handler, since WebKit makes it with the same configuration.
private final class InteractionHandler: NSObject, WKScriptMessageHandler {
    static let name = "tunerInteraction"
    /// Keys pressed with Command are for Tuner, not the page.
    static let script = """
        for (const type of ['pointerdown', 'touchstart', 'wheel', 'keydown']) {
          document.addEventListener(type, (event) => {
            if (event.isTrusted && !event.metaKey) window.webkit.messageHandlers.\(name).postMessage(null);
          }, { capture: true, passive: true });
        }
        """
    /// Weak, because the page's web view keeps this.
    weak var page: BrowserPage?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        page?.onInteraction?()
    }
}

/// Shows the page's web view. The web view sits in a holder of its own, because the same page
/// moves between the window and an Immersive Space panel: the view that showed it before may let
/// go of its holder after the new one has taken the web view.
private struct BrowserWebView: UIViewRepresentable {
    let page: BrowserPage

    func makeUIView(context: Context) -> ZoomedPageHolder {
        let holder = ZoomedPageHolder()
        show(page, in: holder, context: context)
        // Whatever it holds then: the page may have moved on to another holder by itself.
        context.environment.panelWebPages?.add { [weak holder] in
            holder?.subviews.forEach { $0.removeFromSuperview() }
        }
        return holder
    }

    /// A different page given to the same view replaces the one it showed, so the view never
    /// shows a page other than the one its controls drive.
    func updateUIView(_ holder: ZoomedPageHolder, context: Context) {
        if context.coordinator.page !== page {
            show(page, in: holder, context: context)
        }
        holder.zoom = page.zoom
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        weak var page: BrowserPage?
    }

    private func show(_ page: BrowserPage, in holder: ZoomedPageHolder, context: Context) {
        holder.subviews.forEach { $0.removeFromSuperview() }
        let webView = page.webView
        webView.removeFromSuperview()
        holder.zoom = page.zoom
        holder.addSubview(webView)
        context.coordinator.page = page
    }
}
