import XCTest

/// Web links in a chat open in Tuner's own browser, never in Safari: on the right of the window in
/// place of the chat, or in Immersive in a window there, without leaving it. Pages come from a small HTTP server in this runner, so nothing
/// leaves the machine.
@MainActor
final class VisionChatLinksUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!
    private let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
    private let visits = Visits()

    override func setUp() async throws {
        continueAfterFailure = false
        safari.terminate()
        let visits = visits
        server = try await PageServer.start(pages: [:], routes: [
            "/chat": { _ in PageServer.Response(body: Self.chatPage(load: visits.chatLoaded())) },
            "/go": { request in
                PageServer.Response(body: visits.shouldFollowLink(load: request.query["load"] ?? "") ? "go" : "wait")
            },
            "/linked": { request in
                let kind = request.query["kind"] ?? ""
                visits.linkOpened(kind)
                return PageServer.Response(body: """
                    <!doctype html><html><head><title>Linked</title>\(UITestChat.style)</head>
                    <body><p>Opened by \(kind)</p></body></html>
                    """)
            },
        ])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchArguments += UITestChat.seededDefaults()
        app.launch()
        chooseAgent()
        XCTAssertTrue(app.staticTexts["Chat with links"].waitForExistence(timeout: 20))
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testPlainLinkOpensInTunersBrowser() { tapOpensBrowser(app.links["Plain link"], kind: "plain") }

    func testNewWindowLinkOpensInTunersBrowser() { tapOpensBrowser(app.links["New window link"], kind: "blank") }

    func testScriptedWindowOpensInTunersBrowser() { tapOpensBrowser(app.buttons["Script link"], kind: "script") }

    /// The Immersive Space's panels are not exposed to UI tests, so the chat's page there follows
    /// its own link when told to, and the test sees the browser window's page load.
    func testLinkInImmersiveOpensInTunerWithoutLeavingIt() {
        let sharedLoad = visits.chatLoads
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 10))
        immersive.tap()
        XCTAssertTrue(waitFor(timeout: 40) { visits.chatLoads > sharedLoad }, "The chat did not open in Immersive")
        XCTAssertTrue(waitFor(timeout: 20) { !immersive.exists }, "The window did not give way to Immersive")

        visits.followLink()
        XCTAssertTrue(waitFor(timeout: 30) { visits.opened == ["plain"] }, "Opened: \(visits.opened)")
        XCTAssertFalse(waitFor(timeout: 5) { safari.state == .runningForeground || app.state != .runningForeground },
                       "The link left Tuner")
        // Leaving Immersive brings the window back.
        XCTAssertFalse(immersive.exists)
    }

    // MARK: - Helpers

    private func tapOpensBrowser(_ link: XCUIElement, kind: String) {
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        // Web content reports itself not hittable on visionOS, so it is tapped by position. The
        // window is turned toward the viewer, and taps land a little above the reported frame.
        for dy in [0.5, 0.9, 1.3] where visits.opened.isEmpty {
            link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: dy)).tap()
            _ = waitFor(timeout: 5) { !visits.opened.isEmpty || safari.state == .runningForeground }
        }
        XCTAssertEqual(visits.opened, [kind])
        XCTAssertTrue(app.staticTexts["Opened by \(kind)"].waitForExistence(timeout: 20))
        let address = app.textFields["BrowserAddress"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertEqual(address.value as? String, server.url("/linked?kind=\(kind)").absoluteString)
        XCTAssertNotEqual(safari.state, .runningForeground)
        // Choosing the agent goes back to its chat.
        chooseAgent()
        XCTAssertTrue(app.staticTexts["Chat with links"].waitForExistence(timeout: 20))
        XCTAssertFalse(address.exists)
    }

    private func chooseAgent() {
        let agent = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch
        XCTAssertTrue(agent.waitForExistence(timeout: 20))
        agent.tap()
    }

    private func waitFor(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }

    private nonisolated static func chatPage(load: Int) -> String {
        """
        <!doctype html><html><head>\(UITestChat.style)</head><body>
        <p>Chat with links</p>
        <p><a id="plain" href="/linked?kind=plain">Plain link</a></p>
        <p><a href="/linked?kind=blank" target="_blank">New window link</a></p>
        <p><button style="font: 28px -apple-system" onclick="window.open('/linked?kind=script')">Script link</button></p>
        <script>
        const poll = setInterval(async () => {
          const answer = await (await fetch('/go?load=\(load)')).text();
          if (answer !== 'go') return;
          clearInterval(poll);
          document.getElementById('plain').click();
        }, 500);
        </script></body></html>
        """
    }
}

/// What the test's pages were asked for. The server's routes run on its own queue.
private final class Visits: @unchecked Sendable {
    private let lock = NSLock()
    private var loads = 0
    private var links: [String] = []
    private var following = false

    var chatLoads: Int { lock.withLock { loads } }
    var opened: [String] { lock.withLock { links } }

    func chatLoaded() -> Int { lock.withLock { loads += 1; return loads } }
    func linkOpened(_ kind: String) { lock.withLock { links.append(kind) } }

    /// Has the chat page loaded last follow its link, once.
    func followLink() { lock.withLock { following = true } }

    func shouldFollowLink(load: String) -> Bool {
        lock.withLock {
            guard following, load == String(loads) else { return false }
            following = false
            return true
        }
    }
}

/// Tests the app's handling of a URL delivered to the Immersive drop destination.
/// The debug controls deliver items directly because XCTest cannot target that attachment.
@MainActor
final class VisionLinkDropRoutingUITests: ImmersiveControlsTestCase {
    private var server: PageServer!

    override func setUp() async throws {
        continueAfterFailure = false
        let controls = controls
        server = try await PageServer.start(pages: ["/chat": UITestChat.page, "/dropped": "Dropped browser link"], routes: [
            "/controls": { PageServer.Response(body: controls.answer($0.query["state"] ?? "")) },
        ])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchEnvironment["TUNER_UITEST_DROPPED_LINK"] = server.url("/dropped").absoluteString
        app.launchArguments += UITestChat.seededDefaults()
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testDeliveredLinksUseInternalBrowserAndNativeAgentRoutes() throws {
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 30))
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20))
        wait("the empty room") { $0.windowsOpen.isEmpty }

        try press("Deliver browser URL to drop destination")
        wait("one new internal browser") { $0.windowsOpen.count == 1 && $0.windowsOpen.keys.allSatisfy { $0.hasPrefix("browser:") } }
        let browser = try XCTUnwrap(controls.report?.windowsOpen.keys.first)

        try press("Deliver tuner URL to drop destination")
        wait("the agent and the original browser") { Set($0.windowsOpen.keys) == [browser, "s_uitest"] }
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertFalse(immersive.exists)
    }
}

@MainActor
final class VisionComposerPopoverUITests: ImmersiveControlsTestCase {
    private var server: PageServer!
    private let reconnects = Reconnects()
    private let presented = "Dismiss presented composer popover"

    override func setUp() async throws {
        continueAfterFailure = false
        let controls = controls, reconnects = reconnects
        server = try await PageServer.start(pages: ["/chat": Self.page], routes: [
            "/controls": { PageServer.Response(body: controls.answer($0.query["state"] ?? "")) },
            "/reconnect": { _ in reconnects.note(); return PageServer.Response(body: "") },
        ])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchArguments += UITestChat.seededDefaults()
        app.launch()
        let agent = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch
        XCTAssertTrue(agent.waitForExistence(timeout: 20))
        agent.tap()
        XCTAssertTrue(app.textViews["Message"].waitForExistence(timeout: 20))
    }

    override func tearDown() async throws {
        server?.stop()
    }

    func testSharedSpaceUsesNativeOutsideDismissalAndInsideActions() throws {
        let field = app.textViews["Message"]
        let point = CGPoint(x: field.frame.maxX - 10, y: field.frame.midY)
        func tapOutside(from anchor: XCUIElement) {
            let origin = anchor.frame.origin
            anchor.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: point.x - origin.x, dy: point.y - origin.y))
                .tap()
        }
        let add = app.buttons["Add attachment"]
        let photos = app.descendants(matching: .any).matching(identifier: "Photo Library").firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 15))
        XCTAssertTrue(waitFor { add.isEnabled })
        add.tap()
        XCTAssertTrue(photos.waitForExistence(timeout: 10))
        tapOutside(from: photos)
        XCTAssertTrue(photos.waitForNonExistence(timeout: 10))

        add.tap()
        XCTAssertTrue(photos.waitForExistence(timeout: 10))
        photos.tap()
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), "The system photo picker did not open")
        cancel.tap()

        let status = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Connection status:")).firstMatch
        let connect = app.buttons["Connect"]
        status.tap()
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        // Offset from a control in the popup so XCTest gets its scene ID. This is well to the
        // right of the card's 320-point ideal width, away from its button and selectable text.
        connect.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: 240, dy: 0)).tap()
        XCTAssertTrue(connect.waitForNonExistence(timeout: 10))
        status.tap()
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        connect.tap()
        XCTAssertTrue(connect.waitForNonExistence(timeout: 10))
        XCTAssertTrue(waitFor { self.reconnects.count > 0 })
    }

    func testImmersivePresentationDismissesAndBothInsideActionsStillWork() throws {
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 20))
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20))

        try press("Open composer attachments")
        wait("the system attachment presentation") { $0.buttons.contains("Popover Photo Library") }
        print("POPOVER_SHOT immersive-attachments")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        try exerciseDismissSurface()
        try press("Open composer attachments")
        try press("Popover Photo Library")
        wait("the inline photo library") { $0.buttons.contains("Inline Photo Library") }
        try press(presented)
        wait("the system presentation to end") { !$0.buttons.contains(self.presented) }

        try press("Composer connection status")
        wait("the system connection presentation") { $0.buttons.contains("Popover Connect") }
        print("POPOVER_SHOT immersive-connection")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        try exerciseDismissSurface()
        try press("Composer connection status")
        try press("Popover Connect")
        wait("the reconnect action to close the popover") { !$0.buttons.contains(self.presented) }
        XCTAssertTrue(waitFor { self.reconnects.count > 0 })

        try typeIn("Message", "")
        XCTAssertEqual(controls.report?.keyboard, "Message")
        try openAgentBarMenu()
        wait("the HUD menu after dismissal") { $0.buttons.contains("Exit Immersive") }
    }

    private func exerciseDismissSurface() throws {
        try press("Tap outside composer popover")
        wait("the outside collider dismissal to close the popup") { !$0.buttons.contains(self.presented) }
    }

    private func waitFor(seconds: TimeInterval = 10, _ done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        return done()
    }

    private final class Reconnects: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func note() { lock.withLock { value += 1 } }
    }

    private static let page = """
        <!doctype html><html><head><title>Composer fixture</title>\(UITestChat.style)</head>
        <body><p>Local conversation</p><script>
        window.__TIGHTBEAM_CHAT_COMMAND__ = (command) => {
            if (command.type === 'reconnect') fetch('/reconnect');
        };
        const host = window.__TIGHTBEAM_CHAT_HOST__;
        if (host) {
            host.onEvent({event:'ready', version:1, lifetimeId:'popover-fixture',
                sessionKey:new URLSearchParams(location.search).get('session') || 's_uitest',
                capabilities:{attachments:{mediaTypes:['image/png']}, reconnect:true}});
            host.onEvent({event:'connection', version:1, lifetimeId:'popover-fixture', state:'disconnected'});
        }
        </script></body></html>
        """
}
