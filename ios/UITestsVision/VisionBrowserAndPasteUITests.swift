import XCTest

/// Drives the Vision Pro app end to end in the Shared Space: web addresses typed in the agent
/// search open browser windows, and text copies and pastes in chat and browser windows. Pages come
/// from a small HTTP server in this runner, so nothing leaves the machine. The simulator does not
/// expose the Immersive Space's panels to UI tests.
@MainActor
final class VisionBrowserAndPasteUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!

    private static let replyText = UITestChat.replyText
    private static let browserText = "Browser page for copying"

    override func setUp() async throws {
        continueAfterFailure = false
        server = try await PageServer.start(pages: [
            "/chat": UITestChat.page,
            "/page": Self.browserPage,
            "/next": Self.nextPage,
        ])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchArguments += UITestChat.seededDefaults()
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    // MARK: - Browser windows from the search field

    func testTypedAddressOpensItsOwnBrowserWindowWithNavigation() throws {
        app.launch()
        let search = app.textFields["Search agents or URL"]
        XCTAssertTrue(search.waitForExistence(timeout: 20))

        // A word is still an agent search.
        search.tap()
        search.typeText("Copy")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch
            .waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["OpenAddress"].exists)
        clear(search)

        // A bare domain opens over HTTPS.
        search.typeText("example.com/some/path")
        let open = app.buttons["OpenAddress"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertTrue(open.label.contains("https://example.com/some/path"), open.label)
        clear(search)

        // An explicit URL opens as typed, in a window with the page and its address.
        let pageURL = server.url("/page").absoluteString
        search.typeText(pageURL + "\n")
        XCTAssertTrue(app.staticTexts[Self.browserText].waitForExistence(timeout: 20))
        let address = app.textFields["BrowserAddress"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertEqual(address.value as? String, pageURL)
        attachScreenshot("browser-window")

        // Back, forward and reload.
        center(app.links["Next page"]).tap()
        XCTAssertTrue(app.staticTexts["Second page"].waitForExistence(timeout: 10))
        XCTAssertEqual(address.value as? String, server.url("/next").absoluteString)
        app.buttons["Back"].tap()
        XCTAssertTrue(app.staticTexts[Self.browserText].waitForExistence(timeout: 10))
        app.buttons["Forward"].tap()
        XCTAssertTrue(app.staticTexts["Second page"].waitForExistence(timeout: 10))
        app.buttons["Reload"].tap()
        XCTAssertTrue(app.staticTexts["Second page"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Open in Safari"].isEnabled)
    }

    func testBrowserWindowBringsBackTheAgentList() throws {
        app.launch()
        let search = app.textFields["Search agents or URL"]
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        search.tap()
        search.typeText(server.url("/page").absoluteString + "\n")
        XCTAssertTrue(app.staticTexts[Self.browserText].waitForExistence(timeout: 20))
        let showAgents = app.buttons["Show Agents"]
        XCTAssertTrue(showAgents.waitForExistence(timeout: 5))
        showAgents.tap()
        let lists = app.textFields.matching(identifier: "Search agents or URL")
        XCTAssertTrue(waitFor(timeout: 10) { lists.count == 1 && search.exists })
        attachScreenshot("browser-show-agents")
    }

    func testEachTypedAddressOpensItsOwnWindow() throws {
        app.launch()
        let search = app.textFields["Search agents or URL"]
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        search.tap()
        let pageURL = server.url("/page").absoluteString
        search.typeText(pageURL + "\n")
        let addresses = app.textFields.matching(identifier: "BrowserAddress")
        XCTAssertTrue(waitFor(timeout: 20) { addresses.count == 1 })
        // The same address again is a second window, not the first one brought forward.
        focus(search)
        search.typeText(pageURL + "\n")
        XCTAssertTrue(waitFor(timeout: 20) { addresses.count == 2 })
        attachScreenshot("two-browser-windows")
    }

    func testCopyFromBrowserPageAndPasteIntoItsField() throws {
        app.launch()
        let search = app.textFields["Search agents or URL"]
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        search.tap()
        search.typeText(server.url("/page").absoluteString + "\n")
        let text = app.staticTexts[Self.browserText]
        XCTAssertTrue(text.waitForExistence(timeout: 20))

        copy(text)
        let input = app.textFields["Page field"]
        paste(into: input)
        XCTAssertTrue(waitFor { (input.value as? String).map(Self.browserText.contains) == true
            && (input.value as? String) != "" },
                      "Got \(String(describing: input.value))")
    }

    func testCopyFromConversationAndPasteIntoMessageFieldWhileTyping() throws {
        let field = try openChat()
        // The message field has the keyboard, as it does after sending.
        focus(field)
        field.typeText("Quote")
        XCTAssertEqual(field.value as? String, "Quote")

        copy(app.staticTexts[Self.replyText])
        paste(into: field)
        // Holding in the field selects its word, which the pasted word replaces.
        XCTAssertTrue(waitFor { (field.value as? String).map { $0 != "Quote" && Self.replyText.contains($0) } == true },
                      "Got \(String(describing: field.value))")
        attachScreenshot("chat-paste")
    }

    func testCopyFromConversationAndPasteIntoEmptyMessageField() throws {
        let field = try openChat()
        copy(app.staticTexts[Self.replyText])
        paste(into: field)
        XCTAssertTrue(waitFor { (field.value as? String).map { !$0.isEmpty && Self.replyText.contains($0) } == true },
                      "Got \(String(describing: field.value))")
    }

    // MARK: - Hardware keyboard Return

    /// The visionOS simulator sends hardware keys without their modifiers, so Shift+Return and
    /// Control+Return are tested on iPhone (ComposerReturnKeyUITests), with the same message field.
    func testHardwareReturnSends() throws {
        let field = try openChat()
        focus(field)
        field.typeText("One")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Sent:'")).firstMatch.exists)
        // The simulator sends the hardware Return key for "\n"; XCUIKeyboardKey.return sends nothing.
        field.typeKey(XCUIKeyboardKey(rawValue: "\n"), modifierFlags: [])
        XCTAssertTrue(app.staticTexts["Sent: \"One\""].waitForExistence(timeout: 10),
                      app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | "))
        XCTAssertEqual(field.value as? String ?? "", "")
        attachScreenshot("hardware-return-sent")
    }

    // MARK: - Helpers

    private func openChat() throws -> XCUIElement {
        app.launch()
        let search = app.textFields["Search agents or URL"]
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        search.tap()
        search.typeText("Copy\n")
        XCTAssertTrue(app.staticTexts[Self.replyText].waitForExistence(timeout: 20))
        let field = app.textViews["Message"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        return field
    }

    /// Selects a word of `element` with a long press and chooses Copy.
    private func copy(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        // Web text reports itself not hittable, so press at its first word.
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).press(forDuration: 1.5)
        let copy = app.menuItems["Copy"]
        if !copy.waitForExistence(timeout: 5) {
            attachScreenshot("no-copy-menu")
            XCTFail("No Copy command after selecting text")
            return
        }
        copy.tap()
    }

    private func paste(into element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        focus(element).press(forDuration: 1.5)
        let paste = app.menuItems["Paste"]
        if !paste.waitForExistence(timeout: 5) {
            attachScreenshot("no-paste-menu")
            XCTFail("No Paste command in the field")
            return
        }
        paste.tap()
    }

    /// Taps `field` until it has the keyboard and returns the point that worked. A window placed
    /// beside the agent list is turned toward the viewer, and the simulator's synthesized taps
    /// land up to a few lines above the element's reported frame there.
    @discardableResult
    private func focus(_ field: XCUIElement) -> XCUICoordinate {
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        for dy in [0.5, 2.0, 1.5, 2.5, 1.0, 3.0, 3.5, 0.0, -0.5] {
            let point = field.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: dy))
            point.tap()
            if waitFor(timeout: 2, { hasFocus(field) }) { return point }
        }
        XCTFail("Could not give \(field) the keyboard")
        return center(field)
    }

    private func hasFocus(_ element: XCUIElement) -> Bool {
        (element.value(forKey: "hasKeyboardFocus") as? Bool) == true
    }

    /// Web content reports itself not hittable on visionOS, so it is tapped by position.
    private func center(_ element: XCUIElement) -> XCUICoordinate {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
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

    // MARK: - Pages

    private static let browserPage = """
        <!doctype html><html><head><title>Browser Test</title>\(UITestChat.style)</head><body>
        <p>\(browserText)</p>
        <p><input aria-label="Page field" placeholder="Page field"></p>
        <p><a href="/next">Next page</a></p>
        </body></html>
        """

    private static let nextPage = """
        <!doctype html><html><head><title>Second</title>\(UITestChat.style)</head><body><p>Second page</p></body></html>
        """
}
