import XCTest

/// Drives the Vision Pro app end to end outside the Immersive Space: one window with the agent list
/// beside the chosen chat, web addresses typed in the list's field opening on the right, and text
/// copying and pasting in chats and pages. Pages come from a small HTTP server in this runner, so
/// nothing leaves the machine. The simulator does not expose the Immersive Space's panels to UI
/// tests.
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

    // MARK: - One window

    /// The window is the iPad layout: the list stays on the left while the chat chosen in it shows on
    /// the right, beside the Immersive button.
    func testChoosingAnAgentShowsItsChatBesideTheList() throws {
        app.launch()
        let filter = filterField()
        XCTAssertTrue(app.staticTexts["Choose an agent"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Immersive"].exists)
        agentRow().tap()
        XCTAssertTrue(app.staticTexts[Self.replyText].waitForExistence(timeout: 20))
        XCTAssertTrue(app.textViews["Message"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Reload Chat"].exists)
        XCTAssertTrue(filter.exists, "The list stays beside the chat")
        XCTAssertTrue(agentRow().exists)
        attachScreenshot("one-window-chat")
    }

    /// Return in the list's field opens the best match, also from a page on the right.
    func testReturnOpensTheBestMatchingAgent() throws {
        app.launch()
        let filter = filterField()
        filter.tap()
        filter.typeText(server.url("/page").absoluteString + "\n")
        XCTAssertTrue(app.staticTexts[Self.browserText].waitForExistence(timeout: 20))
        filter.tap()
        filter.typeText("copy test")
        XCTAssertEqual(filter.value as? String, "copy test")
        filter.typeText("\n")
        XCTAssertTrue(app.staticTexts[Self.replyText].waitForExistence(timeout: 20))
        XCTAssertFalse(app.staticTexts[Self.browserText].exists)
    }

    // MARK: - Web addresses typed in the list

    func testTypedAddressShowsItsPageOnTheRightWithNavigation() throws {
        app.launch()
        let filter = filterField()

        // A word still filters the agents.
        filter.tap()
        filter.typeText("Copy")
        XCTAssertTrue(agentRow().waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["OpenAddress"].exists)
        clear(filter)

        // A bare domain opens over HTTPS.
        filter.typeText("example.com/some/path")
        let open = app.buttons["OpenAddress"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertTrue(open.label.contains("https://example.com/some/path"), open.label)
        clear(filter)

        // An explicit URL opens as typed, on the right of the same window, with its address.
        let pageURL = server.url("/page").absoluteString
        filter.typeText(pageURL + "\n")
        XCTAssertTrue(app.staticTexts[Self.browserText].waitForExistence(timeout: 20))
        let address = app.textFields["BrowserAddress"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertEqual(address.value as? String, pageURL)
        XCTAssertTrue(filter.exists, "The list stays beside the page")
        attachScreenshot("browser-page")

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

        // Choosing an agent takes the right side back for its chat.
        agentRow().tap()
        XCTAssertTrue(app.staticTexts[Self.replyText].waitForExistence(timeout: 20))
        XCTAssertFalse(address.exists)
    }

    func testCopyFromBrowserPageAndPasteIntoItsField() throws {
        app.launch()
        let filter = filterField()
        filter.tap()
        filter.typeText(server.url("/page").absoluteString + "\n")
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
        field.focus()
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

    func testCopySettingsPastesAllTabsWithSavedConnectionAndEffectiveValues() throws {
        app.launchArguments += [
            "-indicatorAppearance.horizontal", "52.5",
            "-indicatorAppearance.vertical", "24.75",
            "-settingsTab", "general",
            "-safeArea.top", "21.25",
            // Each side's own value, not the one earlier builds saved for both.
            "-safeArea.sides", "40", "-safeArea.left", "26.5", "-safeArea.right", "33.5",
            "-immersiveHeadStability.deadZone", "2.5",
            "-immersiveHeadStability.smoothRamp", "5.5",
            "-immersiveForwardHysteresis", "12.5",
            "-immersiveEdgeScaling.sidewaysZone", "12",
            "-immersiveEdgeScaling.sidewaysRamp", "14",
            "-immersiveEdgeScaling.sidewaysShape", "72",
            "-immersiveEdgeScaling.sidewaysEndpoint", "63",
            "-immersiveEdgeScaling.upDownZone", "19",
            "-immersiveEdgeScaling.upDownRamp", "24",
            "-immersiveEdgeScaling.upDownShape", "31",
            "-immersiveEdgeScaling.upDownEndpoint", "81",
            // An explicit Depth choice wins over the earlier relative setting.
            "-immersiveEdgeScaling.depthDistance", "0",
            "-immersiveEdgeScaling.depthEnabled", "YES",
            "-immersiveEdgeScaling.depthTarget", "62.5",
        ]
        let field = try openChat()

        app.buttons["Settings"].tap()
        let dark = app.buttons["Dark"]
        XCTAssertTrue(dark.waitForExistence(timeout: 10))
        dark.tap()
        let user = app.textFields["Tightbeam user"]
        XCTAssertTrue(user.waitForExistence(timeout: 5))
        user.tap()
        user.typeText("-draft")
        let draft = try XCTUnwrap(user.value as? String)
        XCTAssertTrue(draft.contains("-draft"))

        let copy = app.buttons["Copy Settings"]
        // Back up the form to the top of General, where Copy Settings is, by scrolling the form itself.
        let form = app.collectionViews.matching(NSPredicate(format: "identifier != 'Sidebar' AND label != 'Sidebar'"))
            .allElementsBoundByIndex.last
        for _ in 0..<8 where !(copy.exists && copy.isHittable) { form?.swipeDown(velocity: .slow) }
        XCTAssertTrue(copy.isHittable)
        copy.tap()
        XCTAssertTrue(app.staticTexts["Settings copied to clipboard"].waitForExistence(timeout: 5))
        XCTAssertTrue(dark.isSelected)
        XCTAssertEqual(user.value as? String, draft, "Copy leaves the draft alone")
        app.buttons["Cancel"].tap()

        paste(into: field)
        XCTAssertTrue(waitFor { (field.value as? String)?.hasSuffix("Depth distance from head: 62.5 cm") == true })
        let pasted = try XCTUnwrap(field.value as? String)
        let sections = pasted.components(separatedBy: "\n\n").map { $0.components(separatedBy: "\n") }
        XCTAssertEqual(sections.compactMap(\.first), [
            "General", "Sounds", "Flames", "Gestures", "Indicators", "Following", "Window Scaling",
        ])
        let following = try XCTUnwrap(sections.first { $0.first == "Following" })
        XCTAssertTrue(following.contains("Forward hysteresis: 12.5 s"))
        let names = sections.flatMap { section in
            section.dropFirst().map { line in
                String(line.prefix(while: { $0 != ":" })).trimmingCharacters(in: .whitespaces)
            }
        }
        XCTAssertEqual(names, [
            "Theme", "Device connection (saved)", "Chat server URL", "Gateway URL", "Tightbeam user",
            "Master", "Flame", "Tap", "Gather", "Release", "List row in", "List row out",
            "Distance", "Speed", "Size", "Flicker", "Brightness",
            "Turntable, following the fists", "Row height", "Force to switch rows", "Hold to make room",
            "Horizontal threshold", "Vertical threshold",
            "Top", "Bottom", "Left", "Right", "Off-screen window indicators", "Arm list",
            "Head stability dead zone", "Head stability smooth ramp", "Forward hysteresis",
            "Sideways keep full size for", "Sideways ease into shrinking over", "Sideways shrink sooner or later", "Sideways size at a 90° turn",
            "Up and down keep full size for", "Up and down ease into shrinking over", "Up and down shrink sooner or later", "Up and down size at a 90° turn", "Depth",
            "Depth distance from head",
        ])
        let lines = sections.flatMap { $0 }
        for expected in [
            "Theme: Dark", "  Chat server URL: https://chat.invalid",
            "  Gateway URL: http://127.0.0.1:9", "  Tightbeam user: tester",
            "Master: 1.0×", "Distance: 114.0 pt",
            "Hold to make room: 4.0 s", "Top: 21.25°", "Bottom: 18.0°", "Left: 26.5°", "Right: 33.5°",
            "Off-screen window indicators: 6.0 rad/s",
            "Head stability dead zone: 2.5°", "Head stability smooth ramp: 5.5°",
            "Sideways keep full size for: 12°", "Sideways ease into shrinking over: 14°", "Sideways shrink sooner or later: 72", "Sideways size at a 90° turn: 63%",
            "Up and down keep full size for: 19°", "Up and down ease into shrinking over: 24°", "Up and down shrink sooner or later: 31", "Up and down size at a 90° turn: 81%",
            "Depth: On", "Depth distance from head: 62.5 cm",
        ] {
            XCTAssertTrue(lines.contains(expected), "Missing \(expected)")
        }

        let indicators = try XCTUnwrap(sections.first { $0.first == "Indicators" })
        XCTAssertEqual(Array(indicators.dropFirst().prefix(2)), ["Horizontal threshold: 52.5°", "Vertical threshold: 24.75°"])

        app.buttons["Settings"].tap()
        XCTAssertTrue(user.waitForExistence(timeout: 5))
        XCTAssertEqual(user.value as? String, "tester", "Copy uses the saved connection and leaves it alone")
        XCTAssertTrue(dark.isSelected, "Copy leaves the selected theme alone")
    }

    // MARK: - Hardware keyboard Return

    /// The visionOS simulator sends hardware keys without their modifiers, so Shift+Return and
    /// Control+Return are tested on iPhone (ComposerReturnKeyUITests), with the same message field.
    func testHardwareReturnSends() throws {
        let field = try openChat()
        field.focus()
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
        let row = agentRow()
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(app.staticTexts[Self.replyText].waitForExistence(timeout: 20))
        let field = app.textViews["Message"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        return field
    }

    private func filterField() -> XCUIElement {
        let field = app.searchFields["Search agents or URL"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        return field
    }

    private func agentRow() -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch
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
        element.focus().press(forDuration: 1.5)
        let paste = app.menuItems["Paste"]
        if !paste.waitForExistence(timeout: 5) {
            attachScreenshot("no-paste-menu")
            XCTFail("No Paste command in the field")
            return
        }
        paste.tap()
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
