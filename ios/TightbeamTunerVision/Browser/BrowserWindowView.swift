import SwiftUI
import WebKit

/// Opens `url` in a browser window of its own: an ordinary window in the Shared Space, a panel
/// among the chat windows in the Immersive Space.
@MainActor
func openBrowserWindow(_ url: URL, model: VisionAppModel, with openWindow: OpenWindowAction) {
    let request = model.openBrowser(url)
    if !model.isImmersiveActive {
        openWindow(id: VisionWindowID.browser, value: request)
    }
}

/// One web page in its own Shared Space window: back, forward, reload and the page address in the
/// window's toolbar, and the page below.
struct BrowserWindowView: View {
    let page: BrowserPage
    /// Brings back the agent list, as the Show Agents button over a chat window does.
    var onShowAgents: () -> Void = {}

    var body: some View {
        NavigationStack {
            BrowserWebView(page: page)
                .ignoresSafeArea(.container, edges: .bottom)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        Button(action: onShowAgents) {
                            Label("Show Agents", systemImage: "magnifyingglass")
                        }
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
/// into the page's field being typed in.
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
                Button { page.webView.copy(nil) } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                Button { page.webView.paste(nil) } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
                BrowserOpenInSafariButton(page: page)
            }
            .labelStyle(.iconOnly)
            .buttonBorderShape(.circle)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            BrowserWebView(page: page)
        }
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
    private(set) var isLoading = false
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    init(url: URL) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        webView = WKWebView(frame: .zero, configuration: configuration)
        self.url = url
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isInspectable = true
        observations = [
            webView.observe(\.url, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { if let url = view.url { self?.url = url } }
            },
            webView.observe(\.title, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.title = view.title.flatMap { $0.isEmpty ? nil : $0 } }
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
        ]
        webView.load(URLRequest(url: url))
    }

    func load(_ url: URL) {
        self.url = url
        webView.load(URLRequest(url: url))
    }

    func reload() {
        if webView.url == nil, let url {
            webView.load(URLRequest(url: url))
        } else {
            webView.reload()
        }
    }

    /// A link that asks for a new window opens in this one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil { webView.load(action.request) }
        return nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        reload()
    }
}

/// Shows the page's web view. The web view sits in a holder of its own, because the same page
/// moves between a Shared Space window and an Immersive Space panel: the view that showed it
/// before may let go of its holder after the new one has taken the web view.
private struct BrowserWebView: UIViewRepresentable {
    let page: BrowserPage

    func makeUIView(context: Context) -> UIView {
        let holder = UIView()
        show(page, in: holder, context: context)
        return holder
    }

    /// A different page given to the same view replaces the one it showed, so the view never
    /// shows a page other than the one its controls drive.
    func updateUIView(_ holder: UIView, context: Context) {
        if context.coordinator.page !== page {
            show(page, in: holder, context: context)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        weak var page: BrowserPage?
    }

    private func show(_ page: BrowserPage, in holder: UIView, context: Context) {
        holder.subviews.forEach { $0.removeFromSuperview() }
        let webView = page.webView
        webView.removeFromSuperview()
        webView.frame = holder.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        holder.addSubview(webView)
        context.coordinator.page = page
    }
}
