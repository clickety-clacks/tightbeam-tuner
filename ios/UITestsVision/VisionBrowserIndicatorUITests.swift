import XCTest

/// Enters Immersive with two browser windows and four chats floating, first with no fist and then
/// holding one in front of the head with a third page in front, which the app does when launched
/// for this test since the simulator tracks no hands. It checks that an open page's site icon is
/// fetched and that the window outside gives way: the Immersive Space's panels are not exposed to
/// UI tests, and a UI test's screenshots are blank on visionOS. To see the browser windows' tabs
/// beside the chats' flags, at rest and round the fist, and a browser window's name badge, capture
/// the simulator with `xcrun simctl io <device> screenshot` while this test runs.
@MainActor
final class VisionBrowserIndicatorUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!
    private let requests = IconRequests()
    private let closedPages = ClosedPages()

    private static let agents = ["Tabs Second Agent", "Tabs Third Agent", "Tabs Fourth Agent"]

    override func setUp() async throws {
        continueAfterFailure = false
        let icon = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).pngData { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            UIColor.white.setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 16, y: 16, width: 32, height: 32))
        }
        let requests = requests
        let closedPages = closedPages
        server = try await PageServer.start(pages: [
            "/chat": UITestChat.page,
            "/site": """
                <!doctype html><html><head><title>Site With Icon</title>\(UITestChat.style)
                <link rel="icon" sizes="64x64" href="/icon.png"></head><body><h1>Site with an icon</h1></body></html>
                """,
            "/front": "<!doctype html><html><head><title>Front Page</title>\(UITestChat.style)</head><body><h1>In front</h1></body></html>",
            // Keeps loading for as long as the test looks.
            "/loading": """
                <!doctype html><html><head><title>Loading Site</title>\(UITestChat.style)</head>
                <body><h1>Still loading</h1><img src="/never.png"></body></html>
                """,
        ], routes: [
            "/icon.png": { _ in requests.add(); return PageServer.Response(png: icon) },
            "/closed": { request in
                closedPages.report = request.query
                return PageServer.Response(body: "")
            },
            "/never.png": { _ in PageServer.Response(body: "", delay: 600) },
        ])
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testBrowserWindowsBesideChatsInImmersiveAtRest() throws { try openImmersive(gathering: false) }

    func testBrowserWindowsBesideChatsInImmersiveRoundAFist() throws { try openImmersive(gathering: true) }

    /// A closed page goes away though its tab has been shown, whether the tab had faded, as its
    /// window was brought in front, or was still showing. The app closes both pages itself, since
    /// the space's panels are not exposed to UI tests, and reports how many web views are left.
    func testClosedPagesGoAwayAfterTheirTabsHaveShown() throws {
        try openImmersive(gathering: false, closingPages: true)
        XCTAssertTrue(waitFor(timeout: 40) { closedPages.report != nil }, "The pages were not closed")
        XCTAssertEqual(closedPages.report?["closed"], "2")
        XCTAssertEqual(closedPages.report?["left"], "0", "Closed pages are still there")
    }

    private func openImmersive(gathering: Bool, closingPages: Bool = false) throws {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        if gathering { app.launchEnvironment["TUNER_UITEST_FORCE_GATHER"] = "1" }
        if closingPages { app.launchEnvironment["TUNER_UITEST_CLOSE_PAGES"] = server.url("/closed").absoluteString }
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchEnvironment["TUNER_UITEST_FLOAT_PAGES"] =
            "http://localhost:\(server.port)/loading \(server.url("/site").absoluteString)"
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: Self.agents)
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 20))
        if gathering {
            // The page shown in the window goes in front: its badge shows the site's name.
            let search = app.searchFields["Search agents or URL"]
            XCTAssertTrue(search.waitForExistence(timeout: 20))
            search.tap()
            search.typeText(server.url("/front").absoluteString + "\n")
            XCTAssertTrue(app.staticTexts["In front"].waitForExistence(timeout: 20))
        }
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20), "The window did not give way to Immersive")
        XCTAssertTrue(waitFor { requests.count > 0 }, "The site's icon was not fetched")
        // Time for the windows to be arranged and the gather to ease in, for captures.
        sleep(10)
        XCTAssertEqual(app.state, .runningForeground)
    }

    private func waitFor(timeout: TimeInterval = 15, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }
}

/// Requests for the site's icon. The server's routes run on its own queue.
private final class IconRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var requests = 0
    var count: Int { lock.withLock { requests } }
    func add() { lock.withLock { requests += 1 } }
}

/// What the app said after closing its pages.
private final class ClosedPages: @unchecked Sendable {
    private let lock = NSLock()
    private var query: [String: String]?
    var report: [String: String]? {
        get { lock.withLock { query } }
        set { lock.withLock { query = newValue } }
    }
}
