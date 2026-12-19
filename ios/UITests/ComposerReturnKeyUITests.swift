import XCTest

/// With a hardware keyboard the message field behaves like Chat's own composer: Return sends,
/// and Shift+Return or Control+Return starts a new line.
@MainActor
final class ComposerReturnKeyUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        server = try await PageServer.start(pages: ["/chat": UITestChat.page])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchArguments += UITestChat.seededDefaults()
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testHardwareReturnSendsAndShiftOrControlReturnStartsANewLine() throws {
        app.launch()
        // An iPad in portrait opens on the chat area, with the agent list behind Show Sidebar.
        let sidebar = app.buttons["Show Sidebar"]
        if sidebar.waitForExistence(timeout: 10) { sidebar.tap() }
        let agent = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch
        XCTAssertTrue(agent.waitForExistence(timeout: 20))
        agent.tap()
        XCTAssertTrue(app.staticTexts[UITestChat.replyText].waitForExistence(timeout: 20))
        let field = app.textViews["Message"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()

        // The simulator sends the hardware Return key for "\n"; XCUIKeyboardKey.return sends nothing.
        let returnKey = XCUIKeyboardKey(rawValue: "\n")
        field.typeText("One")
        field.typeKey(returnKey, modifierFlags: .shift)
        field.typeText("Two")
        field.typeKey(returnKey, modifierFlags: .control)
        field.typeText("Three")
        // The last word can reach the field a moment after the typing is reported done.
        let typed = expectation(for: NSPredicate(format: "value == %@", "One\nTwo\nThree"), evaluatedWith: field)
        _ = XCTWaiter.wait(for: [typed], timeout: 10)
        XCTAssertEqual(field.value as? String, "One\nTwo\nThree")
        let anySent = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Sent:'")).firstMatch
        XCTAssertFalse(anySent.exists)

        field.typeKey(returnKey, modifierFlags: [])
        let sent = app.staticTexts["Sent: \"One\\nTwo\\nThree\""]
        XCTAssertTrue(sent.waitForExistence(timeout: 10),
                      app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | "))
        XCTAssertEqual(field.value as? String ?? "", "")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "hardware-return-sent"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
