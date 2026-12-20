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

    // The simulator sends the hardware Return key for "\n"; XCUIKeyboardKey.return sends nothing.
    private let returnKey = XCUIKeyboardKey(rawValue: "\n")

    private func openComposer() throws -> XCUIElement {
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
        return field
    }

    func testHardwareReturnSendsAndShiftOrControlReturnStartsANewLine() throws {
        let field = try openComposer()

        field.typeText("One")
        // Nothing is typed straight after Control+Return. On a busy Mac the simulator's UIKit can then
        // drop text in any UITextView, even a bare one, until a later key such as Shift+Return.
        field.typeKey(returnKey, modifierFlags: .control)
        assertText("One\n", in: field)
        field.typeKey(returnKey, modifierFlags: .shift)
        field.typeText("Two")
        assertText("One\n\nTwo", in: field)
        let anySent = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Sent:'")).firstMatch
        XCTAssertFalse(anySent.exists)

        field.typeKey(returnKey, modifierFlags: [])
        let sent = app.staticTexts["Sent: \"One\\n\\nTwo\""]
        XCTAssertTrue(sent.waitForExistence(timeout: 10),
                      app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | "))
        XCTAssertEqual(field.value as? String ?? "", "")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "hardware-return-sent"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// An inline suggestion changes none of that: it is neither sent nor kept.
    func testHardwareReturnIgnoresAnInlineSuggestion() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "The iPad simulator offers no inline suggestions")
        let field = try openComposer()

        var text = try typeUntilSuggestion(in: field, after: "")
        field.typeKey(returnKey, modifierFlags: .control)
        assertText(text + "\n", in: field)
        // See above: Shift+Return before typing again after Control+Return.
        field.typeKey(returnKey, modifierFlags: .shift)
        assertText(text + "\n\n", in: field)

        text = try typeUntilSuggestion(in: field, after: text + "\n\n")
        field.typeKey(returnKey, modifierFlags: .shift)
        assertText(text + "\n", in: field)

        text = try typeUntilSuggestion(in: field, after: text + "\n")
        field.typeKey(returnKey, modifierFlags: [])
        assertSent(text, from: field)
    }

    /// The Send button sends only what was typed, as Return does.
    func testSendButtonIgnoresAnInlineSuggestion() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "The iPad simulator offers no inline suggestions")
        let field = try openComposer()

        let text = try typeUntilSuggestion(in: field, after: "")
        app.buttons["Send"].tap()
        assertSent(text, from: field)
    }

    /// Types unfinished phrases until iOS suggests the rest of one, and returns the field's text
    /// without the suggestion.
    private func typeUntilSuggestion(in field: XCUIElement, after start: String) throws -> String {
        var typed = start
        for phrase in ["thank yo", "how are yo", "see you tomorr", "happy birthd", "thank yo", "how are yo"] {
            // Key by key: iOS seldom offers a suggestion after typeText's faster typing.
            for key in phrase { field.typeKey(XCUIKeyboardKey(rawValue: String(key)), modifierFlags: []) }
            typed += phrase
            // iOS may capitalize a letter.
            let suggested = expectation(for: NSPredicate(format: "value MATCHES[c] %@", typed + "[a-z]+"), evaluatedWith: field)
            if XCTWaiter.wait(for: [suggested], timeout: 3) == .completed, let value = field.value as? String {
                return String(value.prefix(typed.count))
            }
            field.typeKey(returnKey, modifierFlags: .shift)
            typed += "\n"
        }
        throw XCTSkip("iOS offered no inline suggestion")
    }

    private func assertSent(_ text: String, from field: XCUIElement) {
        let sent = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Sent:'")).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 10))
        XCTAssertEqual(sent.label, "Sent: \"" + text.replacingOccurrences(of: "\n", with: "\\n") + "\"")
        assertText("", in: field)
    }

    private func assertText(_ text: String, in field: XCUIElement) {
        let typed = expectation(for: NSPredicate(format: "value == %@", text), evaluatedWith: field)
        _ = XCTWaiter.wait(for: [typed], timeout: 10)
        XCTAssertEqual(field.value as? String, text)
    }
}
