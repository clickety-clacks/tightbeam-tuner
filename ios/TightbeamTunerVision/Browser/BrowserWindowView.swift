import SwiftUI
import WebKit

/// Opens `url` in a browser window of its own.
@MainActor
func openBrowserWindow(_ url: URL, with openWindow: OpenWindowAction) {
    openWindow(id: VisionWindowID.browser, value: BrowserWindowRequest(url: url))
}

/// One web page in its own window: back, forward, reload and the page address in the window's
/// toolbar, and the page below. A window opened over the Immersive Space floats beside it.
struct BrowserWindowView: View {
    @State private var page: BrowserPage
    @State private var address = ""
    @FocusState private var addressFocused: Bool
    @Environment(\.openURL) private var openURL

    init(url: URL) {
        _page = State(initialValue: BrowserPage(url: url))
    }

    var body: some View {
        NavigationStack {
            BrowserWebView(page: page)
                .ignoresSafeArea(.container, edges: .bottom)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        Button { page.webView.goBack() } label: {
                            Label("Back", systemImage: "chevron.backward")
                        }
                        .disabled(!page.canGoBack)

                        Button { page.webView.goForward() } label: {
                            Label("Forward", systemImage: "chevron.forward")
                        }
                        .disabled(!page.canGoForward)
                    }

                    ToolbarItem(placement: .principal) {
                        addressField
                    }

                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if page.isLoading {
                            Button { page.webView.stopLoading() } label: {
                                Label("Stop", systemImage: "xmark")
                            }
                        } else {
                            Button { page.reload() } label: {
                                Label("Reload", systemImage: "arrow.clockwise")
                            }
                        }

                        // Sites' passkeys and saved passwords are offered by Safari, not by web
                        // pages inside other apps.
                        Button {
                            if let url = page.url { openURL(url) }
                        } label: {
                            Label("Open in Safari", systemImage: "safari")
                        }
                        .disabled(page.url == nil)
                        .help("Open in Safari to sign in with a passkey or saved password")
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
        }
        .navigationTitle(page.title ?? page.url?.host() ?? "Browser")
        .onAppear { address = page.url?.absoluteString ?? "" }
        .onChange(of: page.url) { _, url in
            if !addressFocused { address = url?.absoluteString ?? "" }
        }
        .onChange(of: addressFocused) { _, focused in
            if !focused { address = page.url?.absoluteString ?? "" }
        }
    }

    private var addressField: some View {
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
        .frame(minWidth: 320, idealWidth: 560, maxWidth: 640)
        .background(.regularMaterial, in: Capsule())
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

private struct BrowserWebView: UIViewRepresentable {
    let page: BrowserPage

    func makeUIView(context: Context) -> WKWebView { page.webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
