import XCTest

/// Sign-ins to web apps in Tuner's browser windows: a site's login, kept in its cookies and its
/// local storage, is still there in a new window and after Tuner quits and opens again, and a
/// sign-in that opens its own pop-up window finishes back in the page that opened it. Pages come
/// from a small HTTP server in this runner, so nothing leaves the machine.
@MainActor
final class VisionBrowserLoginUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!
    /// Each test signs in with a value of its own, since cookies for the loopback address are
    /// shared by every port and outlive a test.
    private let token = UUID().uuidString.prefix(8).lowercased()

    override func setUp() async throws {
        continueAfterFailure = false
        server = try await PageServer.start(pages: [
            "/app": Self.popupOpenerPage,
            "/popup": Self.popupPage,
        ], routes: [
            "/login": Self.login,
            "/whoami": Self.whoami,
        ])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchArguments += UITestChat.seededDefaults()
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    /// A site that signs in with a cookie that lasts (a "remember me" login).
    func testLastingLoginIsKeptAfterRelaunch() throws {
        try signIn()
        // The login shows in a window opened afterwards.
        try open(server.url("/whoami"))
        expectSignedIn(lasting: true, session: true, storage: true, "new-window")

        app.terminate()
        app.launch()
        try open(server.url("/whoami"))
        expectSignedIn(lasting: true, session: nil, storage: true, "after-relaunch")
    }

    /// A site that signs in with a cookie that ends with the browser session, the default for many
    /// web app frameworks. Tuner quitting is not the person signing out, so it is kept too.
    func testSessionLoginIsKeptAfterRelaunch() throws {
        try signIn()
        app.terminate()
        app.launch()
        try open(server.url("/whoami"))
        expectSignedIn(lasting: true, session: true, storage: true, "session-after-relaunch")
    }

    /// A sign-in in a pop-up window (Google, Apple, single sign-on) reports back to the page that
    /// opened it, then closes, leaving the page signed in.
    func testPopupSignInFinishesInTheOpeningPage() throws {
        app.launch()
        try open(server.url("/app"))
        let signIn = app.buttons["Sign in with pop-up"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 20))
        signIn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        let approve = app.buttons["Approve sign-in"]
        XCTAssertTrue(approve.waitForExistence(timeout: 20), "The pop-up did not open")
        attachScreenshot("popup-open")
        XCTAssertFalse(app.staticTexts["No opener"].exists, "The pop-up lost the page that opened it")
        approve.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        XCTAssertTrue(app.staticTexts["Signed in via pop-up"].waitForExistence(timeout: 20),
                      app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | "))
        XCTAssertTrue(waitFor { !approve.exists }, "The pop-up did not close")
        attachScreenshot("popup-signed-in")
    }

    // MARK: - Helpers

    private func signIn() throws {
        app.launch()
        try open(server.url("/login?token=\(token)"))
        XCTAssertTrue(app.staticTexts["Signed in"].waitForExistence(timeout: 20))
        // The page's local storage is written by script just after the page shows.
        XCTAssertTrue(app.staticTexts["Stored"].waitForExistence(timeout: 10))
    }

    /// Opens `url` from the agent list's search field in a new browser window.
    private func open(_ url: URL) throws {
        let search = app.textFields["Search agents or URL"]
        if !search.waitForExistence(timeout: 5) {
            let showAgents = app.buttons["Show Agents"].firstMatch
            XCTAssertTrue(showAgents.waitForExistence(timeout: 15))
            showAgents.tap()
        }
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        search.tap()
        search.typeText(url.absoluteString + "\n")
    }

    /// Checks what the `/whoami` page shown last says it was sent. `nil` checks nothing.
    private func expectSignedIn(lasting: Bool?, session: Bool?, storage: Bool?, _ name: String) {
        let shown = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Lasting cookie:'")).firstMatch
        XCTAssertTrue(shown.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Local storage:'")).firstMatch
            .waitForExistence(timeout: 10))
        attachScreenshot(name)
        func expect(_ line: String, _ want: Bool?) {
            guard let want else { return }
            let value = want ? String(token) : "none"
            let shown = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", line + ":")).firstMatch
            XCTAssertEqual(shown.label, "\(line): \(value)", name)
        }
        expect("Lasting cookie", lasting)
        expect("Session cookie", session)
        expect("Local storage", storage)
    }

    private func waitFor(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: - Pages

    /// Signs in: a cookie that lasts a month, one that ends with the browser session, and a value
    /// in local storage, all holding the test's token.
    private static let login: PageServer.Route = { request in
        let token = request.query["token"] ?? ""
        return PageServer.Response(headers: [
            "Set-Cookie: lasting=\(token); Max-Age=2592000; Path=/",
            "Set-Cookie: session=\(token); Path=/",
        ], body: """
            <!doctype html><html><head><title>Login</title>\(UITestChat.style)</head><body>
            <p>Signed in</p><p id="stored"></p>
            <script>
            localStorage.setItem('login', '\(token)');
            document.getElementById('stored').textContent = 'Stored';
            </script></body></html>
            """)
    }

    /// Shows which of the sign-in's cookies the browser sent, and what local storage holds.
    private static let whoami: PageServer.Route = { request in
        var cookies: [String: String] = [:]
        for pair in request.cookie.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 { cookies[parts[0]] = parts[1] }
        }
        return PageServer.Response(body: """
            <!doctype html><html><head><title>Who am I</title>\(UITestChat.style)</head><body>
            <p>Lasting cookie: \(cookies["lasting"] ?? "none")</p>
            <p>Session cookie: \(cookies["session"] ?? "none")</p>
            <p id="storage"></p>
            <script>
            document.getElementById('storage').textContent = 'Local storage: ' + (localStorage.getItem('login') || 'none');
            </script></body></html>
            """)
    }

    /// A web app whose sign-in opens a pop-up window that reports back to it.
    private static let popupOpenerPage = """
        <!doctype html><html><head><title>Popup App</title>\(UITestChat.style)</head><body>
        <p><button id="signin" style="font: 28px -apple-system; padding: 16px">Sign in with pop-up</button></p>
        <p id="status">Signed out</p>
        <script>
        document.getElementById('signin').onclick = () => {
          window.open('/popup', 'signin', 'width=480,height=640');
        };
        window.addEventListener('message', (event) => {
          if (event.data === 'signed-in') document.getElementById('status').textContent = 'Signed in via pop-up';
        });
        </script></body></html>
        """

    private static let popupPage = """
        <!doctype html><html><head><title>Sign In</title>\(UITestChat.style)</head><body>
        <p id="opener"></p>
        <p><button id="approve" style="font: 28px -apple-system; padding: 16px">Approve sign-in</button></p>
        <script>
        document.getElementById('opener').textContent = window.opener ? 'Has opener' : 'No opener';
        document.getElementById('approve').onclick = () => {
          if (window.opener) window.opener.postMessage('signed-in', '*');
          window.close();
        };
        </script></body></html>
        """
}
