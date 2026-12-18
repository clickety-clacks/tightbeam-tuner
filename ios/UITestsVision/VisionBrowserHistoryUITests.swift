import XCTest

/// Pages opened in the browser come back as suggestions in the agent list's search field, by
/// title or by address, also after Tuner quits and opens again. Pages come from a small HTTP
/// server in this runner, so nothing leaves the machine. The simulator does not expose the
/// Immersive Space's search field to UI tests.
@MainActor
final class VisionBrowserHistoryUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!
    /// The history outlives a test, so each test's page has a name and address of its own.
    private let token = "h" + UUID().uuidString.prefix(8).lowercased()

    override func setUp() async throws {
        continueAfterFailure = false
        let title = "Visited \(token) Page"
        server = try await PageServer.start(pages: [
            "/visited-\(token)": """
                <!doctype html><html><head><title>\(title)</title>\(UITestChat.style)</head><body>
                <p>Page worth finding again</p></body></html>
                """,
        ])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchArguments += UITestChat.seededDefaults()
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testVisitedPageIsSuggestedByTitleAndAddressAcrossLaunches() throws {
        app.launch()
        let search = app.searchFields["Search agents or URL"]
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        search.tap()

        // Nothing is suggested before the page is visited.
        search.typeText(token)
        let suggestion = app.buttons.matching(identifier: "HistorySuggestion").firstMatch
        XCTAssertFalse(suggestion.waitForExistence(timeout: 3))
        clear(search)

        search.typeText(server.url("/visited-\(token)").absoluteString + "\n")
        XCTAssertTrue(app.staticTexts["Page worth finding again"].waitForExistence(timeout: 20))

        // By title: words of it in any order, in any case.
        search.tap()
        search.typeText("page \(token.uppercased())")
        XCTAssertTrue(suggestion.waitForExistence(timeout: 10))
        XCTAssertTrue(suggestion.label.contains("Visited \(token) Page"), suggestion.label)
        attachScreenshot("history-by-title")

        // Choosing it opens the page again, in place of the chat chosen meanwhile.
        clear(search)
        let agent = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch
        XCTAssertTrue(agent.waitForExistence(timeout: 10))
        agent.tap()
        let page = app.staticTexts["Page worth finding again"]
        XCTAssertTrue(waitFor { !page.exists })
        search.tap()
        search.typeText("page \(token)")
        XCTAssertTrue(suggestion.waitForExistence(timeout: 10))
        suggestion.tap()
        XCTAssertTrue(page.waitForExistence(timeout: 20))

        // By address, after Tuner quits and opens again.
        app.terminate()
        app.launch()
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        search.tap()
        search.typeText("visited-\(token)")
        XCTAssertTrue(suggestion.waitForExistence(timeout: 10))
        XCTAssertTrue(suggestion.label.contains(server.url("/visited-\(token)").absoluteString), suggestion.label)
        attachScreenshot("history-by-address-after-relaunch")

        // Return opens the best suggestion when no agent matches.
        search.typeText("\n")
        XCTAssertTrue(page.waitForExistence(timeout: 20))
    }

    private func clear(_ field: XCUIElement) {
        let value = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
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
}
