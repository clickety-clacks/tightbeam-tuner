import XCTest

/// Tuner opens as it was when it quit: the same chats and web pages at the same places in the
/// Immersive Space, or the same chat or page in the window outside. UI tests cannot see the
/// Immersive Space's panels, so the app reports what is open there to this runner's HTTP server,
/// which also sees every page the app loads.
@MainActor
final class VisionReopenUITests: XCTestCase {
    private static let agents = ["Reopen Second Agent", "Reopen Third Agent"]
    private static let word = "leave"

    /// What the app has asked the server for since `reset()`.
    private final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        private var windows: [[String: [Double]]] = []

        func add(_ path: String) { lock.withLock { paths.append(path) } }
        func addReport(_ report: [String: [Double]]) { lock.withLock { windows.append(report) } }
        func reset() { lock.withLock { paths = []; windows = [] } }
        func count(_ path: String) -> Int { lock.withLock { paths.filter { $0 == path }.count } }
        var reports: [[String: [Double]]] { lock.withLock { windows } }
    }

    private let requests = Requests()
    private var server: PageServer!
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        let requests = requests
        func page(_ path: String, _ html: String) -> PageServer.Route {
            { request in
                requests.add(path + (request.query["session"].map { "?" + $0 } ?? ""))
                return PageServer.Response(body: html)
            }
        }
        let icon = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).pngData { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        let pages: [String: PageServer.Route] = [
            "/chat": page("/chat", UITestChat.page),
            // Goes on to another page by itself, as if a link had been followed.
            "/opened": page("/opened", """
                <!doctype html><html><head><title>Opened</title>\(UITestChat.style)</head><body><p>Opened page</p>
                <script>setTimeout(() => { location.href = '/followed' }, 500)</script></body></html>
                """),
            "/followed": page("/followed", """
                <!doctype html><html><head><title>Followed</title>\(UITestChat.style)</head><body><p>Followed page</p></body></html>
                """),
            "/one": page("/one", Self.iconPage("Page One", text: "First page words")),
            "/two": page("/two", Self.iconPage("Page Two", text: "Second page words")),
            "/icon.png": { _ in PageServer.Response(png: icon) },
            "/windows": { request in
                if let report = try? JSONDecoder().decode([String: [Double]].self, from: Data((request.query["windows"] ?? "").utf8)) {
                    requests.addReport(report)
                }
                return PageServer.Response(body: "")
            },
        ]
        server = try await PageServer.start(pages: [:], routes: pages.merging(UITestChat.chatServerRoutes(agentNames: [UITestChat.agentName] + Self.agents)) { $1 })
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    private static func iconPage(_ title: String, text: String) -> String {
        """
        <!doctype html><html><head><title>\(title)</title>\(UITestChat.style)<link rel="icon" sizes="64x64" href="/icon.png"></head>
        <body><p>\(text)</p></body></html>
        """
    }

    private func launch(reopening: Bool, environment: [String: String] = [:], arguments: [String] = []) {
        requests.reset()
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_WINDOW_REPORT"] = server.url("/windows").absoluteString
        app.launchEnvironment["TUNER_UITEST_IMMERSIVE_TYPING"] = Self.word
        app.launchEnvironment.merge(environment) { $1 }
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: Self.agents, reopening: reopening) + arguments
        app.launch()
    }

    private var immersive: XCUIElement { app.buttons["Immersive"] }

    /// Quits in the Immersive Space with three chats and two pages open there, both pages opened
    /// at one address and since moved on.
    func testImmersiveComesBackAsItWas() throws {
        // One chat starts resized, at a place of its own.
        let layout = """
            <plist version="1.0"><dict><key>s_uitest</key><array><real>-1.2</real><real>1.3</real><real>-1.0</real>\
            <real>820</real><real>900</real></array></dict></plist>
            """
        let opened = server.url("/opened").absoluteString
        launch(reopening: false, environment: ["TUNER_UITEST_FLOAT_ALL_CHATS": "1"],
               arguments: ["-immersiveChatLayout.v1", layout])
        // Each visit takes in the page on the right of the window, so two visits collect two pages.
        openAddress(opened)
        enterImmersive()
        leaveImmersive()
        openAddress(opened)
        requests.reset()
        enterImmersive()
        XCTAssertTrue(waitFor(timeout: 60) { self.restingReport != nil }, "The windows never came to rest")
        let before = try XCTUnwrap(restingReport)
        let pages = before.filter { $0.key.hasPrefix("browser:") }
        XCTAssertEqual(before.count, 5, "\(before)")
        XCTAssertEqual(pages.count, 2, "\(before)")
        XCTAssertEqual(before["s_uitest"].map { Array($0.suffix(2)) }, [820, 900], "The resized chat")
        app.terminate()

        launch(reopening: true)
        XCTAssertTrue(waitFor(timeout: 40) { self.restingReport != nil }, "Tuner did not go back into Immersive")
        let after = try XCTUnwrap(requests.reports.first)
        XCTAssertEqual(Set(after.keys), Set(before.keys))
        for report in [after, try XCTUnwrap(restingReport)] {
            for (key, window) in before {
                for (was, now) in zip(window, report[key] ?? []) {
                    XCTAssertEqual(was, now, accuracy: 0.01, "\(key): \(window) came back as \(report[key] ?? [])")
                }
            }
        }
        // Every chat loads again, and each browser on the page it had moved on to.
        XCTAssertTrue(waitFor(timeout: 20) { self.requests.count("/followed") == 2 }, "Pages loaded: \(requests.count("/followed"))")
        XCTAssertEqual(requests.count("/opened"), 0)
        for session in ["s_uitest", "s_uitest2", "s_uitest3"] {
            XCTAssertGreaterThan(requests.count("/chat?" + session), 0, "\(session) did not load")
        }

        // Typing reaches Immersive after a launch straight into it, and leaving brings the window.
        XCTAssertFalse(immersive.exists, "The window is open in Immersive")
        leaveImmersive()
        app.terminate()

        // Having left Immersive, the next launch stays outside it, with everything kept for it.
        launch(reopening: true)
        XCTAssertTrue(immersive.waitForExistence(timeout: 30))
        sleep(5)
        XCTAssertTrue(immersive.exists, "Tuner went into Immersive by itself")
        XCTAssertTrue(requests.reports.isEmpty)
        immersive.tap()
        XCTAssertTrue(waitFor(timeout: 40) { self.restingReport != nil }, "Immersive did not open")
        XCTAssertEqual(restingReport.map { Set($0.keys) }, Set(before.keys))
    }

    /// After an update, What's New opens in the window first, and closing it goes back into Immersive.
    func testNotesAfterAnUpdateAreReadBeforeGoingBackIntoImmersive() throws {
        launch(reopening: false, environment: ["TUNER_UITEST_FLOAT_ALL_CHATS": "1"])
        XCTAssertTrue(immersive.waitForExistence(timeout: 30))
        immersive.tap()
        XCTAssertTrue(waitFor(timeout: 60) { self.restingReport != nil }, "Immersive did not open")
        let before = try XCTUnwrap(restingReport)
        XCTAssertEqual(before.count, 3)
        app.terminate()

        // Quitting again with the notes still open keeps Immersive for the launch after.
        let update = ["TUNER_UITEST_BUILD": "105"]
        for closes in [false, true] {
            launch(reopening: true, environment: update, arguments: ["-releaseNotesLastSeenBuild", "104"])
            XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 30), "What's New did not open")
            sleep(5)
            XCTAssertTrue(app.buttons["Continue"].exists, "What's New closed by itself")
            XCTAssertTrue(requests.reports.isEmpty, "Immersive opened over What's New")
            if closes { app.buttons["Continue"].tap() } else { app.terminate() }
        }
        XCTAssertTrue(waitFor(timeout: 40) { self.restingReport != nil }, "Tuner did not go back into Immersive")
        XCTAssertEqual(restingReport.map { Set($0.keys) }, Set(before.keys))
        XCTAssertFalse(immersive.exists, "The window is open in Immersive")
    }

    /// Settings opens in the window when the connection is incomplete, and finishing it goes back
    /// into Immersive.
    func testAnIncompleteConnectionIsFinishedBeforeGoingBackIntoImmersive() throws {
        launch(reopening: false, environment: ["TUNER_UITEST_FLOAT_ALL_CHATS": "1"])
        XCTAssertTrue(immersive.waitForExistence(timeout: 30))
        immersive.tap()
        XCTAssertTrue(waitFor(timeout: 60) { self.restingReport != nil }, "Immersive did not open")
        let before = try XCTUnwrap(restingReport)
        app.terminate()

        // The same server, without the Tightbeam user.
        let incomplete = UITestChat.seededDefaults(chatServer: server.url("").absoluteString, user: "", reopening: true)
        launch(reopening: true, arguments: Array(incomplete.prefix(2)))
        let field = app.textFields["Chat server URL"]
        XCTAssertTrue(field.waitForExistence(timeout: 30), "Settings did not open")
        sleep(5)
        XCTAssertTrue(field.exists, "Settings closed by itself")
        XCTAssertTrue(requests.reports.isEmpty, "Immersive opened over Settings")
        app.buttons["Save and connect"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 30), "Settings did not close once connected")
        XCTAssertTrue(waitFor(timeout: 40) { self.restingReport != nil }, "Tuner did not go back into Immersive")
        XCTAssertEqual(restingReport.map { Set($0.keys) }, Set(before.keys))
    }

    /// The window outside comes back with its chat or page, also after it was closed.
    func testWindowOutsideComesBack() throws {
        launch(reopening: false)
        let row = app.staticTexts[Self.agents[0]].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(app.buttons["Reload Chat"].waitForExistence(timeout: 20))
        app.terminate()

        launch(reopening: true)
        XCTAssertTrue(app.buttons["Reload Chat"].waitForExistence(timeout: 30), "The chat did not come back")
        XCTAssertTrue(waitFor(timeout: 20) { self.requests.count("/chat?s_uitest2") > 0 })
        XCTAssertEqual(requests.count("/chat?s_uitest"), 0, "Another chat opened")

        openAddress(server.url("/opened").absoluteString)
        XCTAssertTrue(app.staticTexts["Followed page"].waitForExistence(timeout: 20))
        app.terminate()

        launch(reopening: true, environment: ["TUNER_UITEST_CLOSE_BUTTON": "1"])
        XCTAssertTrue(app.staticTexts["Followed page"].waitForExistence(timeout: 30), "The page did not come back")
        XCTAssertEqual(requests.count("/opened"), 0)
        XCTAssertTrue(immersive.exists)

        app.buttons["Close Window"].tap()
        XCTAssertTrue(waitFor(timeout: 10) { self.app.state != .runningForeground || !self.immersive.exists },
                      "The window did not close")
        app.terminate()

        launch(reopening: true)
        XCTAssertTrue(immersive.waitForExistence(timeout: 30), "The closed window did not come back")
        XCTAssertTrue(app.staticTexts["Followed page"].waitForExistence(timeout: 20), "The page did not come back")
    }

    /// Every page opened in the window has a row in the list and stays open, as it was, until it is
    /// closed there or with its own button: also while a chat or another page is on the right, after
    /// a visit to the Immersive Space, where it does not float by itself, and after Tuner quits.
    func testOpenPagesStayInTheListUntilClosed() throws {
        launch(reopening: false)
        XCTAssertTrue(immersive.waitForExistence(timeout: 30))
        XCTAssertFalse(app.staticTexts["Web Pages"].exists, "A section without pages")
        openAddress(server.url("/one").absoluteString)
        XCTAssertTrue(pageText("First page words").waitForExistence(timeout: 20))
        openAddress(server.url("/two").absoluteString)
        XCTAssertTrue(pageText("Second page words").waitForExistence(timeout: 20))
        XCTAssertTrue(waitFor(timeout: 10) { self.pageRows == ["Page One", "Page Two"] }, "Rows: \(pageRows)")
        attachScreenshot("list-page-chosen")

        // Between the pages and a chat, with nothing loading again.
        pageRow("Page One").tap()
        XCTAssertTrue(pageText("First page words").waitForExistence(timeout: 10))
        XCTAssertFalse(pageText("Second page words").exists)
        let chat = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", Self.agents[0])).firstMatch
        chat.tap()
        XCTAssertTrue(app.buttons["Reload Chat"].waitForExistence(timeout: 20), "The chat did not take the page's place")
        XCTAssertFalse(pageText("First page words").exists)
        XCTAssertEqual(pageRows, ["Page One", "Page Two"])
        attachScreenshot("list-chat-chosen")
        pageRow("Page Two").tap()
        XCTAssertTrue(pageText("Second page words").waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Reload Chat"].exists)
        chat.tap()
        XCTAssertTrue(app.buttons["Reload Chat"].waitForExistence(timeout: 20))
        XCTAssertEqual([requests.count("/one"), requests.count("/two")], [1, 1], "A page loaded again")

        enterImmersive()
        XCTAssertTrue(waitFor(timeout: 60) { self.restingReport != nil }, "Immersive did not open")
        XCTAssertEqual(restingReport.map { Array($0.keys) }, ["s_uitest2"])
        leaveImmersive()
        XCTAssertTrue(waitFor(timeout: 10) { self.pageRows == ["Page One", "Page Two"] }, "Rows: \(pageRows)")

        pageRow("Page One").swipeLeft()
        let close = app.buttons["Close Page"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        attachScreenshot("list-row-swiped")
        close.tap()
        XCTAssertTrue(waitFor(timeout: 10) { self.pageRows == ["Page Two"] }, "Rows: \(pageRows)")
        XCTAssertTrue(app.buttons["Reload Chat"].exists, "Closing a page out of sight changed the right side")
        sleep(1)
        app.terminate()

        launch(reopening: true)
        XCTAssertTrue(app.buttons["Reload Chat"].waitForExistence(timeout: 30), "The chat did not come back")
        XCTAssertEqual(pageRows, ["Page Two"])
        XCTAssertEqual(requests.count("/two"), 0, "A page loaded before it was shown")
        attachScreenshot("list-reopened")
        pageRow("Page Two").tap()
        XCTAssertTrue(pageText("Second page words").waitForExistence(timeout: 20))
        app.buttons["Close Page"].tap()
        XCTAssertTrue(app.staticTexts["Choose an agent"].waitForExistence(timeout: 10))
        XCTAssertEqual(pageRows, [])
        XCTAssertFalse(app.staticTexts["Web Pages"].exists, "A section without pages")
    }

    private func pageText(_ text: String) -> XCUIElement { app.webViews.staticTexts[text] }

    private var pageRowQuery: XCUIElementQuery { app.buttons.matching(identifier: "OpenPage") }
    private var pageRows: [String] { pageRowQuery.allElementsBoundByIndex.map(\.label) }
    private func pageRow(_ title: String) -> XCUIElement { pageRowQuery.matching(NSPredicate(format: "label == %@", title)).firstMatch }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// The last report, once three in a row agree.
    private var restingReport: [String: [Double]]? {
        let last = requests.reports.suffix(3)
        guard last.count == 3, let report = last.last, !report.isEmpty else { return nil }
        let agree = last.allSatisfy { other in
            other.count == report.count && report.allSatisfy { key, window in
                other[key].map { zip($0, window).allSatisfy { abs($0 - $1) < 0.001 } } == true
            }
        }
        return agree ? report : nil
    }

    private func enterImmersive() {
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20), "The window did not give way to Immersive")
        sleep(3)
    }

    /// The first key typed into an Immersive field after a launch can be lost, in any app.
    private func leaveImmersive() {
        app.typeKey(.delete, modifierFlags: [])
        for key in Self.word + "\n" { app.typeKey(XCUIKeyboardKey(rawValue: String(key)), modifierFlags: []) }
        XCTAssertTrue(immersive.waitForExistence(timeout: 30), "Typing did not arrive")
    }

    private func openAddress(_ address: String) {
        let field = app.searchFields["Search agents or URL"]
        XCTAssertTrue(field.waitForExistence(timeout: 30))
        field.tap()
        field.typeText(address + "\n")
        XCTAssertTrue(app.textFields["BrowserAddress"].waitForExistence(timeout: 20), "The page did not open")
    }

    private func waitFor(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }
}
