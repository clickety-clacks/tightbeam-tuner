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
        server = try await PageServer.start(pages: [:], routes: [
            "/chat": page("/chat", UITestChat.page),
            // Goes on to another page by itself, as if a link had been followed.
            "/opened": page("/opened", """
                <!doctype html><html><head><title>Opened</title>\(UITestChat.style)</head><body><p>Opened page</p>
                <script>setTimeout(() => { location.href = '/followed' }, 500)</script></body></html>
                """),
            "/followed": page("/followed", """
                <!doctype html><html><head><title>Followed</title>\(UITestChat.style)</head><body><p>Followed page</p></body></html>
                """),
            "/windows": { request in
                if let report = try? JSONDecoder().decode([String: [Double]].self, from: Data((request.query["windows"] ?? "").utf8)) {
                    requests.addReport(report)
                }
                return PageServer.Response(body: "")
            },
        ])
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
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

        launch(reopening: true, arguments: ["-connection.v1", try connectionWithoutUser()])
        let field = app.textFields["Tightbeam user"]
        XCTAssertTrue(field.waitForExistence(timeout: 30), "Settings did not open")
        sleep(5)
        XCTAssertTrue(field.exists, "Settings closed by itself")
        XCTAssertTrue(requests.reports.isEmpty, "Immersive opened over Settings")
        field.tap()
        field.typeText("tester")
        app.buttons["Save and connect"].tap()
        // Nothing answers at the test's address. With the connection complete, Settings can be closed.
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 30), "The connection is still incomplete")
        cancel.tap()
        XCTAssertTrue(waitFor(timeout: 40) { self.restingReport != nil }, "Tuner did not go back into Immersive")
        XCTAssertEqual(restingReport.map { Set($0.keys) }, Set(before.keys))
    }

    /// The seeded connection with its Tightbeam user left out, as a launch argument.
    private func connectionWithoutUser() throws -> String {
        let arguments = UITestChat.seededDefaults()
        let seeded = arguments[try XCTUnwrap(arguments.firstIndex(of: "-connection.v1")) + 1]
        let digits = Array(seeded.filter(\.isHexDigit))
        let data = Data(stride(from: 0, to: digits.count, by: 2).compactMap { UInt8(String(digits[$0...$0 + 1]), radix: 16) })
        var connection = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        connection["tightbeamUser"] = ""
        return "<" + (try JSONSerialization.data(withJSONObject: connection)).map { String(format: "%02x", $0) }.joined() + ">"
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
