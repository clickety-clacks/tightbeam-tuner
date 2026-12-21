import SwiftUI
import WebKit

struct ChatRecoveryBackoff {
    private(set) var nextInterval: TimeInterval = 1
    private let maximumInterval: TimeInterval = 120

    func delay(minimum: TimeInterval = 0) -> TimeInterval {
        max(minimum, nextInterval)
    }

    mutating func advance(minimum: TimeInterval = 0) {
        nextInterval = min(max(minimum, nextInterval) * 2, maximumInterval)
    }

    mutating func nextDelay(minimum: TimeInterval = 0) -> TimeInterval {
        let delay = self.delay(minimum: minimum)
        advance(minimum: minimum)
        return delay
    }

    mutating func reset() {
        nextInterval = 1
    }
}

enum ChatRecoveryAction: Equatable {
    case wait
    case reload
    case reconnect
}

enum ChatRecoveryPolicy {
    static let resumeHealthCheckDelay: TimeInterval = 20

    static func action(
        isReady: Bool,
        connection: ChatHostBridge.Connection,
        canReconnectInPlace: Bool,
        reconnectIsPending: Bool,
        chatReconnectIsPending: Bool = false,
        isUnavailable: Bool = false
    ) -> ChatRecoveryAction {
        guard !reconnectIsPending, !chatReconnectIsPending else { return .wait }

        switch connection {
        case .connected:
            return .wait
        case .reconnecting:
            return isUnavailable ? .reload : .wait
        case .unsupported, .unauthorized:
            return .wait
        case .connecting:
            if isUnavailable { return .reload }
            return isReady ? .wait : .reload
        case .disconnected:
            if isReady {
                return canReconnectInPlace ? .reconnect : .reload
            }
            return .reload
        }
    }
}

/// A keyboard page zoom command, as in Safari's View menu.
enum ChatPageZoomChange {
    case zoomIn, zoomOut, actualSize

    /// The zoom after this change at `current`, or nil at the last step.
    @MainActor func zoom(from current: Double) -> Double? {
        let steps = ChatWebView.Coordinator.pageZoomSteps
        let next: Double? = switch self {
        case .zoomIn: steps.first { $0 > current + 0.001 }
        case .zoomOut: steps.last { $0 < current - 0.001 }
        case .actualSize: 1
        }
        return next == current ? nil : next
    }
}

/// Hosts Chat in a web view. The page reads its safe area as `env(safe-area-inset-*)`.
/// SwiftUI's own safe areas reach the web view through UIKit, but a SwiftUI `safeAreaInset`
/// does not, so the floating composer's height is added to the page's bottom safe area here.
/// Chat then keeps its newest message and Latest messages clear of the composer.
struct ChatWebView: UIViewControllerRepresentable {
    let url: URL
    let reloadToken: Int
    let bridge: ChatHostBridge
    /// Height of the native composer floating over the bottom of the page.
    var composerInset: CGFloat = 0
    var onUserInteraction: (() -> Void)? = nil
    /// Opens a web link tapped in the chat. Without it, links open in the system's browser.
    var onOpenLink: ((URL) -> Void)? = nil

    static let pinchHandlerName = "tunerPinch"

    /// Tells the page that the person has used this chat outside the page, so a read it is
    /// holding can go out. Has no effect unless `onUserInteraction` is set.
    static let releaseReadsScript = "window.__tunerReleaseReads?.()"

    // Chat also marks a conversation read without being touched: when its page loads, and when it
    // comes back into view. Where Tuner tracks interaction, hold that write until the person uses
    // the chat. The gateway's marker then always means someone read it, on this device or another.
    private static let userInteractionScript = #"""
        (() => {
          const send = window.fetch;
          let held = [];
          let lastInteraction = -Infinity;
          const releaseReads = () => {
            lastInteraction = performance.now();
            const waiting = held;
            held = [];
            waiting.forEach((resume) => resume());
          };
          window.__tunerReleaseReads = releaseReads;
          const marksRead = (init) => {
            const body = init && init.body;
            if (typeof body !== 'string' || !body.includes('read-marker-set')) return false;
            try { return JSON.parse(body).verb === 'read-marker-set'; } catch { return false; }
          };
          window.fetch = (input, init) => {
            // A read the person's own scroll or tap just caused goes straight out.
            if (!marksRead(init) || performance.now() - lastInteraction < 2000) return send.call(window, input, init);
            return new Promise((resume) => held.push(resume)).then(() => send.call(window, input, init));
          };

          let lastNotified = 0;
          const notify = (event) => {
            if (event && event.isTrusted === false) return;
            releaseReads();
            const now = Date.now();
            if (now - lastNotified < 250) return;
            lastNotified = now;
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.tunerPinch) {
              window.webkit.messageHandlers.tunerPinch.postMessage({ userInteraction: true });
            }
          };
          document.addEventListener('pointerdown', notify, { capture: true, passive: true });
          document.addEventListener('touchstart', notify, { capture: true, passive: true });
          document.addEventListener('wheel', notify, { capture: true, passive: true });
          document.addEventListener('keydown', notify, { capture: true, passive: true });
        })();
        """#

    // Page gestures: pinch for text size, and swipe down to put the keyboard away.
    // WebKit claims pinches before a native gesture recognizer can see them, so the page handles
    // its own pinch gestures. Pinching sets the text size, the same setting Safari's text size
    // control uses, so text reflows instead of the page magnifying. The app keeps the result.
    private static let pinchScript = #"""
        (() => {
          const viewport = document.querySelector('meta[name=viewport]');
          if (viewport && !/user-scalable/.test(viewport.content)) viewport.content += ', maximum-scale=1, user-scalable=no';
          let zoom = Number(window.__tunerTextZoom) || 1;
          // The keyboard's page zoom, where the web view itself scales the page: the text size set
          // here includes it, since a set text size otherwise holds text at that size through it.
          let page = Number(window.__tunerPageZoom) || 1;
          const unified = UNIFIED_CHAT_TEXT_ZOOM;
          let start = zoom;
          let gestureZoom = null;
          const apply = (text = zoom) => { document.documentElement.style.webkitTextSizeAdjust = Math.round(text * page * 100) + '%'; };
          window.__tunerSetTextZoom = (value) => {
            zoom = value;
            // A shared update becomes the next pinch's starting size, without interrupting this pinch.
            if (gestureZoom === null) apply();
          };
          window.__tunerSetPageZoom = (value) => { page = value; apply(); };
          apply();
          document.addEventListener('gesturestart', (event) => {
            event.preventDefault();
            start = zoom;
            if (unified) gestureZoom = zoom;
          }, { passive: false });
          document.addEventListener('gesturechange', (event) => {
            event.preventDefault();
            // Step in 5% increments so text reflows only when its size visibly changes.
            const stepped = unified ? start + Math.round(start * (event.scale - 1) * 20) / 20
                                   : Math.round(start * event.scale * 20) / 20;
            const next = Math.min(Math.max(stepped, MIN_ZOOM), MAX_ZOOM);
            if (unified) {
              if (next !== gestureZoom) { gestureZoom = next; apply(next); }
            } else if (next !== zoom) { zoom = next; apply(); }
          }, { passive: false });
          document.addEventListener('gestureend', (event) => {
            event.preventDefault();
            if (gestureZoom !== null) {
              const finished = gestureZoom;
              gestureZoom = null;
              if (finished === start && zoom !== start) { apply(); return; }
              zoom = finished;
              apply();
            }
            window.webkit.messageHandlers.tunerPinch.postMessage({ zoom });
          }, { passive: false });
          // Swiping down on the conversation puts the keyboard away, as in Messages.
          let touchY = null;
          document.addEventListener('touchstart', (event) => {
            touchY = event.touches.length === 1 ? event.touches[0].clientY : null;
          }, { passive: true });
          document.addEventListener('touchmove', (event) => {
            if (touchY === null || event.touches.length !== 1) return;
            if (event.touches[0].clientY - touchY < 24) return;
            touchY = null;
            const active = document.activeElement;
            if (active && /^(TEXTAREA|INPUT)$/.test(active.tagName)) active.blur();
            window.webkit.messageHandlers.tunerPinch.postMessage({ dismissKeyboard: true });
          }, { passive: true });
        })();
        """#

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(bridge.declarationScript)
        configuration.userContentController.add(bridge, name: ChatHostBridge.messageHandlerName)
        let zoomRange = Coordinator.zoomRange
        #if os(visionOS)
        let unifiedTextZoom = true
        #else
        let unifiedTextZoom = false
        #endif
        let pinchScript = "window.__tunerTextZoom = \(Coordinator.savedTextZoom);\n"
            + "window.__tunerPageZoom = \(Coordinator.webViewPageZoom);\n" + Self.pinchScript
            .replacingOccurrences(of: "UNIFIED_CHAT_TEXT_ZOOM", with: "\(unifiedTextZoom)")
            .replacingOccurrences(of: "MIN_ZOOM", with: "\(zoomRange.lowerBound)")
            .replacingOccurrences(of: "MAX_ZOOM", with: "\(zoomRange.upperBound)")
        configuration.userContentController.addUserScript(WKUserScript(
            source: pinchScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        if onUserInteraction != nil {
            configuration.userContentController.addUserScript(WKUserScript(
                source: Self.userInteractionScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            ))
        }
        configuration.userContentController.add(context.coordinator, name: Self.pinchHandlerName)
        let webView = ChatPageView(frame: .zero, configuration: configuration)
        webView.bridge = bridge
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        // Chat scrolls its own conversation inside the page, so the system's blurred edge under
        // the toolbar would sit over the conversation as a fixed band. Let the toolbar float.
        webView.scrollView.topEdgeEffect.isHidden = true
        // Match Chat's page color so loading and overscroll show linen, not white.
        webView.isOpaque = false
        webView.backgroundColor = UIColor(resource: .chatBackground)
        webView.underPageBackgroundColor = UIColor(resource: .chatBackgroundEnd)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        if onUserInteraction != nil {
            webView.scrollView.panGestureRecognizer.addTarget(
                context.coordinator,
                action: #selector(Coordinator.handleScrollPan(_:))
            )
        }
        bridge.webView = webView
        webView.pageZoom = Coordinator.webViewPageZoom
        context.coordinator.bridge = bridge
        context.coordinator.webView = webView
        context.coordinator.onUserInteraction = onUserInteraction
        context.coordinator.onOpenLink = onOpenLink
        bridge.recoveryStateObserver = { [weak coordinator = context.coordinator] in
            coordinator?.bridgeStateDidChange()
        }
        webView.load(URLRequest(url: url))
        context.coordinator.loadedURL = url
        let controller = UIViewController()
        controller.view.backgroundColor = UIColor(resource: .chatBackground)
        controller.view.clipsToBounds = true
        let pageController = UIViewController()
        pageController.view = webView
        context.coordinator.pageController = pageController
        context.coordinator.composerInset = composerInset
        controller.addChild(pageController)
        pageController.view.frame = controller.view.bounds
        pageController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.addSubview(pageController.view)
        pageController.didMove(toParent: controller)
        return controller
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        context.coordinator.onUserInteraction = onUserInteraction
        context.coordinator.onOpenLink = onOpenLink
        context.coordinator.composerInset = composerInset
        guard let webView = context.coordinator.webView else { return }
        if context.coordinator.loadedURL != url {
            context.coordinator.cancelRecovery(resetBackoff: true)
            context.coordinator.cancelReconnectAttempt()
            context.coordinator.loadedURL = url
            webView.load(URLRequest(url: url))
        } else if context.coordinator.reloadToken != reloadToken {
            context.coordinator.cancelRecovery(resetBackoff: true)
            context.coordinator.cancelReconnectAttempt()
            context.coordinator.reloadToken = reloadToken
            webView.reload()
        }
    }

    static func dismantleUIViewController(_ controller: UIViewController, coordinator: Coordinator) {
        coordinator.stopRecovery()
        coordinator.closePage()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var loadedURL: URL?
        var reloadToken = 0
        var pageController: UIViewController?
        /// Height of the native composer over the bottom of the page, as it looks on screen.
        var composerInset: CGFloat = 0 {
            didSet { if composerInset != oldValue { insetPage() } }
        }
        weak var bridge: ChatHostBridge?
        var onUserInteraction: (() -> Void)?
        var onOpenLink: ((URL) -> Void)?
        private var wasInactive = false
        private var recoveryTask: Task<Void, Never>?
        private var recoveryGeneration = 0
        private var recoveryBackoff = ChatRecoveryBackoff()
        private var reconnectIsPending = false
        private var reconnectPendingTimeoutElapsed = false
        private var reconnectTimeoutTask: Task<Void, Never>?

        // Text size set by pinching (and by keyboard on Vision Pro), kept across launches.
        private static let zoomKey = "chatTextZoom"
        #if os(visionOS)
        private static let textZoomDidChange = Notification.Name("ChatTextZoomDidChange")
        #endif
        static let zoomRange: ClosedRange<Double> = 0.7...2.0

        static var savedTextZoom: Double {
            let defaults = UserDefaults.standard
            #if os(visionOS)
            // Keep an explicit pinch preference, including normal size. Only migrate a page-only preference.
            if defaults.object(forKey: zoomKey) == nil, defaults.object(forKey: pageZoomKey) != nil {
                let migrated = clampedZoom(defaults.double(forKey: pageZoomKey))
                defaults.set(migrated, forKey: zoomKey)
                return migrated
            }
            #endif
            return clampedZoom(defaults.double(forKey: zoomKey))
        }

        private static func clampedZoom(_ value: Double) -> Double {
            value > 0 ? min(max(value, zoomRange.lowerBound), zoomRange.upperBound) : 1
        }

        private static func saveTextZoom(_ value: Double) {
            UserDefaults.standard.set(value, forKey: zoomKey)
            #if os(visionOS)
            NotificationCenter.default.post(name: textZoomDidChange, object: nil)
            #endif
        }

        #if os(visionOS)
        static func changeTextZoom(_ change: ChatPageZoomChange) {
            let current = savedTextZoom
            let next = switch change {
            case .zoomIn: clampedZoom(current + 0.05)
            case .zoomOut: clampedZoom(current - 0.05)
            case .actualSize: 1.0
            }
            saveTextZoom(next)
        }
        #endif

        // The legacy Vision Pro preference is read for migration. On iPhone and iPad this still
        // drives whole-page zoom separately from pinch text size.
        private static let pageZoomKey = "chatPageZoom"
        /// Five-point page zoom grid used by the browser and by non-Vision chat page zoom.
        static let pageZoomSteps: [Double] = stride(from: 70, through: 200, by: 5).map { Double($0) / 100 }

        #if !os(visionOS)
        private static let pageZoomDidChange = Notification.Name("ChatPageZoomDidChange")
        static var savedPageZoom: Double {
            clampedZoom(UserDefaults.standard.double(forKey: pageZoomKey))
        }
        #endif

        /// Dedicated Vision Pro chats change text without magnifying the page.
        static var webViewPageZoom: Double {
            #if os(visionOS)
            1
            #else
            savedPageZoom
            #endif
        }

        private func insetPage() {
            pageController?.additionalSafeAreaInsets.bottom = composerInset
        }

        #if !os(visionOS)
        /// Zooms every open chat page and keeps the new size.
        static func changePageZoom(_ change: ChatPageZoomChange) {
            guard let next = change.zoom(from: savedPageZoom) else { return }
            UserDefaults.standard.set(next, forKey: pageZoomKey)
            NotificationCenter.default.post(name: pageZoomDidChange, object: nil)
        }

        @objc private func pageZoomChanged() {
            guard let webView else { return }
            webView.pageZoom = Self.savedPageZoom
            webView.evaluateJavaScript("window.__tunerSetPageZoom?.(\(Self.savedPageZoom))")
        }
        #endif

        @objc func handleScrollPan(_ recognizer: UIPanGestureRecognizer) {
            if recognizer.state == .began {
                onUserInteraction?()
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if let body = message.body as? [String: Any], body["userInteraction"] as? Bool == true {
                onUserInteraction?()
                return
            }
            if let body = message.body as? [String: Any], body["dismissKeyboard"] as? Bool == true {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                return
            }
            guard let body = message.body as? [String: Any],
                  let zoom = (body["zoom"] as? NSNumber)?.doubleValue,
                  Self.zoomRange.contains(zoom) else { return }
            Self.saveTextZoom(zoom)
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            cancelRecovery(resetBackoff: false)
            cancelReconnectAttempt()
            bridge?.pageStarted()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            bridge?.pageEnded()
            scheduleRecovery()
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            bridge?.pageEnded()
            scheduleRecovery()
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse
        ) async -> WKNavigationResponsePolicy {
            guard navigationResponse.isForMainFrame,
                  let response = navigationResponse.response as? HTTPURLResponse,
                  (500...599).contains(response.statusCode) else { return .allow }
            bridge?.pageEnded()
            scheduleRecovery()
            return .allow
        }

        // iOS can discard a background page's content process. A dead process is an immediate
        // failure signal; otherwise, foreground return gets a delayed health check.
        weak var webView: WKWebView?
        private var needsReload = false
        private var needsHealthCheck = false

        override init() {
            super.init()
            NotificationCenter.default.addObserver(self, selector: #selector(willResignActive),
                                                   name: UIApplication.willResignActiveNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(becameActive),
                                                   name: UIApplication.didBecomeActiveNotification, object: nil)
            #if os(visionOS)
            NotificationCenter.default.addObserver(self, selector: #selector(applySavedTextZoom),
                                                   name: Self.textZoomDidChange, object: nil)
            #else
            NotificationCenter.default.addObserver(self, selector: #selector(pageZoomChanged),
                                                   name: Self.pageZoomDidChange, object: nil)
            #endif
        }

        @objc private func applySavedTextZoom() {
            webView?.evaluateJavaScript("window.__tunerSetTextZoom?.(\(Self.savedTextZoom))")
        }

        @objc private func willResignActive() {
            wasInactive = true
            cancelRecovery(resetBackoff: false)
        }

        @objc private func becameActive() {
            guard let webView else { return }
            let shouldCheckHealth = wasInactive || needsHealthCheck
            wasInactive = false
            needsHealthCheck = false
            if needsReload || webView.url == nil {
                restart(webView)
                return
            }
            // A page whose content process is gone cannot run script.
            webView.evaluateJavaScript("1") { [weak self, weak webView] _, error in
                guard let self, let webView else { return }
                if error != nil {
                    self.restart(webView)
                } else if shouldCheckHealth {
                    self.scheduleRecovery(minimumDelay: ChatRecoveryPolicy.resumeHealthCheckDelay)
                }
            }
        }

        private func restart(_ webView: WKWebView) {
            needsReload = false
            needsHealthCheck = false
            if webView.url == nil, let loadedURL {
                webView.load(URLRequest(url: loadedURL))
            } else {
                webView.reload()
            }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            cancelRecovery(resetBackoff: false)
            cancelReconnectAttempt()
            bridge?.pageEnded()
            if UIApplication.shared.applicationState == .active {
                restart(webView)
            } else {
                needsReload = true
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // A reload starts from the size chosen when this view opened; reapply the latest.
            applySavedTextZoom()
            webView.evaluateJavaScript("window.__tunerSetPageZoom?.(\(Self.webViewPageZoom))")
            if isReadyAndConnected {
                cancelRecovery(resetBackoff: true)
            } else if bridge?.hostModeDeclined != true {
                // Give Chat longer than its Gateway request budget before resetting an unready page.
                scheduleRecovery(minimumDelay: ChatRecoveryPolicy.resumeHealthCheckDelay)
            }
        }

        func bridgeStateDidChange() {
            if bridge?.hostModeDeclined == true {
                cancelReconnectAttempt()
                cancelRecovery(resetBackoff: true)
            } else if isReadyAndConnected {
                cancelReconnectAttempt()
                cancelRecovery(resetBackoff: true)
            } else if bridge?.connection == .unsupported || bridge?.connection == .unauthorized {
                cancelReconnectAttempt()
                cancelRecovery(resetBackoff: false)
            } else if bridge?.isReconnectInProgress == true
                        || (bridge?.isReady == true && bridge?.connection == .connecting) {
                // Chat is already making progress; don't reset its page or queue another command.
                cancelRecovery(resetBackoff: false)
            } else if bridge?.recoveryConnection == .disconnected || bridge?.phaseIsUnavailable == true {
                if reconnectIsPending {
                    guard reconnectPendingTimeoutElapsed else { return }
                    cancelReconnectAttempt()
                }
                scheduleRecovery(minimumDelay: ChatRecoveryPolicy.resumeHealthCheckDelay)
            }
        }

        private var isReadyAndConnected: Bool {
            bridge?.isReady == true && bridge?.connection == .connected
        }

        private func scheduleRecovery(minimumDelay: TimeInterval = ChatRecoveryPolicy.resumeHealthCheckDelay) {
            guard recoveryTask == nil else { return }
            guard bridge?.hostModeDeclined != true else { return }
            guard UIApplication.shared.applicationState == .active, let webView else {
                needsHealthCheck = true
                return
            }
            guard !isReadyAndConnected else {
                cancelRecovery(resetBackoff: true)
                return
            }
            guard !reconnectIsPending,
                  bridge?.isReconnectInProgress != true,
                  !(bridge?.isReady == true && bridge?.connection == .connecting) else { return }

            let generation = recoveryGeneration
            let scheduledDelay = recoveryBackoff.delay(minimum: minimumDelay)
            recoveryTask = Task { @MainActor [weak self, weak webView] in
                do {
                    try await Task.sleep(for: .milliseconds(Int64(scheduledDelay * 1_000)))
                } catch {
                    return
                }
                guard let self, self.recoveryGeneration == generation else { return }
                self.recoveryTask = nil
                guard let webView, UIApplication.shared.applicationState == .active else {
                    self.needsHealthCheck = true
                    return
                }
                guard !self.isReadyAndConnected else {
                    self.cancelRecovery(resetBackoff: true)
                    return
                }

                let action = ChatRecoveryPolicy.action(
                    isReady: self.bridge?.isReady == true,
                    connection: self.bridge?.recoveryConnection ?? .connecting,
                    canReconnectInPlace: self.bridge?.canReconnectInPlace == true,
                    reconnectIsPending: self.reconnectIsPending,
                    chatReconnectIsPending: self.bridge?.isReconnectInProgress == true,
                    isUnavailable: self.bridge?.phaseIsUnavailable == true
                )
                switch action {
                case .wait:
                    return
                case .reload:
                    self.recoveryBackoff.advance(minimum: minimumDelay)
                    webView.reload()
                case .reconnect:
                    self.recoveryBackoff.advance(minimum: minimumDelay)
                    self.beginReconnect()
                }
            }
        }

        private func beginReconnect() {
            guard !reconnectIsPending, let bridge else { return }
            reconnectIsPending = true
            reconnectPendingTimeoutElapsed = false
            bridge.reconnect()
            reconnectTimeoutTask?.cancel()
            reconnectTimeoutTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: .seconds(ChatRecoveryPolicy.resumeHealthCheckDelay))
                } catch {
                    return
                }
                guard let self else { return }
                // Chat may still report `reconnecting` after this command without a new event; once that
                // reconnect has stalled, it is retried on the same schedule as `disconnected`.
                let connection = self.bridge?.recoveryConnection
                if connection == .reconnecting || connection == .connecting {
                    self.reconnectPendingTimeoutElapsed = true
                    self.reconnectTimeoutTask = nil
                    return
                }
                if connection == .disconnected {
                    self.cancelReconnectAttempt()
                    self.scheduleRecovery(minimumDelay: ChatRecoveryPolicy.resumeHealthCheckDelay)
                } else {
                    self.reconnectPendingTimeoutElapsed = true
                    self.reconnectTimeoutTask = nil
                }
            }
        }

        func cancelReconnectAttempt() {
            reconnectTimeoutTask?.cancel()
            reconnectTimeoutTask = nil
            reconnectIsPending = false
            reconnectPendingTimeoutElapsed = false
        }

        func cancelRecovery(resetBackoff: Bool) {
            recoveryGeneration &+= 1
            recoveryTask?.cancel()
            recoveryTask = nil
            if resetBackoff { recoveryBackoff.reset() }
        }

        func stopRecovery() {
            cancelRecovery(resetBackoff: true)
            cancelReconnectAttempt()
            bridge?.recoveryStateObserver = nil
        }

        /// Lets the page go. The page holds its script message handlers, one of which is this
        /// coordinator, which holds the page; left alone, it would keep running unseen.
        func closePage() {
            guard let webView, let bridge, bridge.isSending else {
                releasePage()
                return
            }
            // The page is still handing a prompt to the gateway. Keep it until the gateway has it,
            // however long that takes, so leaving a chat never drops a prompt.
            Task { @MainActor in
                while bridge.isSending {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                withExtendedLifetime(webView) { releasePage() }
            }
        }

        private func releasePage() {
            webView?.configuration.userContentController.removeAllScriptMessageHandlers()
            pageController = nil
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if action.navigationType == .linkActivated, let url = action.request.url {
                if !openInApp(url) { await UIApplication.shared.open(url) }
                return .cancel
            } else {
                return .allow
            }
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url, !openInApp(url) { UIApplication.shared.open(url) }
            return nil
        }

        /// Hands a web page to `onOpenLink`, where there is one. Other links, such as mail, are
        /// for the system.
        private func openInApp(_ url: URL) -> Bool {
            if (webView as? ChatPageView)?.bridge?.openSceneLink(url) == true { return true }
            guard let onOpenLink, let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { return false }
            onOpenLink(url)
            return true
        }
    }
}

/// The Chat page. Tapping a web page normally takes the keyboard from whatever field had it.
/// While Tuner's message field is typing, a tap on the conversation (or on Latest messages)
/// leaves the keyboard with it, as in Messages. Pressing and holding to select text still
/// gives the page the keyboard focus, so the selection can be copied.
private final class ChatPageView: WKWebView {
    weak var bridge: ChatHostBridge?

    override func becomeFirstResponder() -> Bool {
        // When Chat's own composer is in use, the page takes the keyboard as usual.
        guard let bridge, bridge.hostComposerActive, bridge.nativeComposerFocused, !isSelectingText else {
            return super.becomeFirstResponder()
        }
        return false
    }

    /// A press-and-hold is under way in the page: that is how text is selected, while a tap has
    /// already ended by the time the page asks for focus.
    private var isSelectingText: Bool {
        var views: [UIView] = [self]
        while let view = views.popLast() {
            if view.gestureRecognizers?.contains(where: { recognizer in
                recognizer is UILongPressGestureRecognizer
                    && (recognizer.state == .began || recognizer.state == .changed)
            }) == true {
                return true
            }
            views.append(contentsOf: view.subviews)
        }
        return false
    }
}
