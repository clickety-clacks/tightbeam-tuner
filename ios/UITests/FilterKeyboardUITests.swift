import XCTest

/// Filtering the agent list with the keyboard docked under it: the last agents scroll clear of the
/// keyboard, and Tuner keeps running, also after it was left and opened again.
@MainActor
final class FilterKeyboardUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        server = try await PageServer.start(pages: ["/chat": UITestChat.page])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: (10..<70).map { "Agent \($0)" })
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testTheLastFilteredAgentsScrollClearOfTheKeyboard() throws {
        app.launch()
        // An iPad in portrait opens on the chat area, with the agent list behind Show Sidebar.
        let sidebar = app.buttons["Show Sidebar"]
        if sidebar.waitForExistence(timeout: 10) { sidebar.tap() }
        let field = app.searchFields["Filter agents"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.tap()
        field.typeText("a")
        assertTheLastAgentIsClear("filtered")

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        field.tap()
        field.typeText("g")
        assertTheLastAgentIsClear("opened-again")
    }

    private func assertTheLastAgentIsClear(_ name: String) {
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
        let list = app.collectionViews.firstMatch
        let last = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch
        // The list runs on under the keyboard: drag in the part of it that shows.
        let shown = (keyboard.frame.minY - list.frame.minY) / list.frame.height
        for _ in 0..<12 {
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7 * shown)).press(
                forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2 * shown)),
                withVelocity: .fast, thenHoldForDuration: 0
            )
        }
        XCTAssertTrue(last.waitForExistence(timeout: 10))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertTrue(keyboard.exists)
        XCTAssertLessThanOrEqual(last.frame.maxY, keyboard.frame.minY)
    }
}
