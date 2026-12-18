import XCTest

/// Opens two browser windows and four chats and taps Immersive, first with no fist and then
/// holding one in front of the head, which the app does when launched for this test since the
/// simulator tracks no hands. It checks that the open pages' site icon is fetched and that the
/// windows survive entering the space: the space's panels are not exposed to UI tests, and a UI
/// test's screenshots are blank on visionOS. To see the browser windows' tabs beside the chats'
/// flags, at rest and round the fist, and a browser window's name badge, capture the simulator with
/// `xcrun simctl io <device> screenshot` while this test runs.
@MainActor
final class VisionBrowserIndicatorUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!
    private let requests = IconRequests()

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
            "/never.png": { _ in PageServer.Response(body: "", delay: 600) },
        ])
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testBrowserWindowsBesideChatsInImmersiveAtRest() throws { try openImmersive(gathering: false) }

    func testBrowserWindowsBesideChatsInImmersiveRoundAFist() throws { try openImmersive(gathering: true) }

    private func openImmersive(gathering: Bool) throws {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        if gathering { app.launchEnvironment["TUNER_UITEST_FORCE_GATHER"] = "1" }
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: Self.agents)
        app.launch()
        // The browser windows first, so the chats opened after them take the places in front.
        open("http://localhost:\(server.port)/loading")
        open(server.url("/site").absoluteString)
        XCTAssertTrue(app.staticTexts["Site with an icon"].waitForExistence(timeout: 20))
        XCTAssertTrue(waitFor { requests.count > 0 }, "The site's icon was not fetched")
        for query in ["Copy", "Second", "Third", "Fourth"] { open(query) }
        // Last, so it is in front: its badge shows the site's name during the gather.
        if gathering { open(server.url("/front").absoluteString) }
        showAgents()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 10))
        immersive.tap()
        XCTAssertTrue(waitFor(timeout: 20) { !immersive.exists }, "The agent list did not give way to Immersive")
        // Time for the windows to be arranged and the gather to ease in, for captures.
        sleep(12)
        XCTAssertEqual(app.state, .runningForeground)
    }

    private func showAgents() {
        if !app.textFields["Search agents or URL"].exists { app.buttons["Show Agents"].firstMatch.tap() }
    }

    private func open(_ query: String) {
        showAgents()
        let search = app.textFields["Search agents or URL"]
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        search.tap()
        search.typeText(query + "\n")
        sleep(3)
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
