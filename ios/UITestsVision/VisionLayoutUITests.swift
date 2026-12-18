import XCTest

/// The Immersive Space's layout in the running app: a page's window opens in front, popping in as
/// the window it covers moves aside; it is dragged over a neighbour, which peeks out and springs
/// back; then two fists turn, raise and flick the turntable outward. The app plays the hands
/// itself (`UITestLayoutScript`), and the Immersive Space's panels are not exposed to UI tests, so
/// the result is seen in the sequence of screenshots attached to the test.
@MainActor
final class VisionLayoutUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!

    private static let agents = ["Layout Second Agent", "Layout Third Agent"]

    override func setUp() async throws {
        continueAfterFailure = false
        server = try await PageServer.start(pages: [
            "/chat": UITestChat.page,
            "/page": "<!doctype html><html><head><title>Opened Page</title>\(UITestChat.style)</head><body><h1>Opened page</h1></body></html>",
        ])
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testOpeningDraggingAndTurningInImmersive() throws {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_LAYOUT_PAGE"] = server.url("/page").absoluteString
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: Self.agents)
        app.launch()
        let replies = app.staticTexts.matching(identifier: UITestChat.replyText)
        let expected = Self.agents.count + 1
        if !waitFor(timeout: 8, { replies.count == expected }) {
            for query in ["Copy", "Second", "Third"] {
                let search = app.textFields["Search agents or URL"]
                if !search.exists { app.buttons["Show Agents"].firstMatch.tap() }
                XCTAssertTrue(search.waitForExistence(timeout: 20))
                search.tap()
                search.typeText(query + "\n")
                sleep(3)
            }
        }
        XCTAssertTrue(waitFor { replies.count == expected }, "Expected \(expected) chat windows")
        if !app.textFields["Search agents or URL"].exists { app.buttons["Show Agents"].firstMatch.tap() }
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 10))
        immersive.tap()
        let start = Date()
        while Date().timeIntervalSince(start) < 32 {
            let name = String(format: "layout-%05.2f", Date().timeIntervalSince(start))
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot(), quality: .medium)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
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
