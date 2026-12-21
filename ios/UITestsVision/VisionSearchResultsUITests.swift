import XCTest

/// Types a web address that twelve agents match into the Immersive search field, at its usual place
/// and dragged high in view, and leaves the list up for a while. UI tests cannot reach the Immersive
/// Space's panels, and their screenshots are blank on visionOS: to see that all eleven lines are in
/// view, record the simulator with `xcrun simctl io <device> recordVideo` while this test runs.
@MainActor
final class VisionSearchResultsUITests: ImmersiveControlsTestCase {
    private static let address = "example.com"

    private var server: PageServer!
    override func setUp() async throws {
        continueAfterFailure = false
        let controls = controls
        server = try await PageServer.start(pages: ["/chat": UITestChat.page], routes: [
            "/controls": { PageServer.Response(body: controls.answer($0.query["state"] ?? "")) },
        ])
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testListsMatchesAtTheUsualPlaceAndDraggedHigh() throws {
        try listMatches()
        app.terminate()
        // 30° above eye level, where a full list would reach far past the top of the view.
        try listMatches(draggedTo: [0, 0.55, -0.95])
    }

    private func listMatches(draggedTo place: [Double]? = nil) throws {
        controls.startOver()
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_IMMERSIVE_TYPING"] = Self.address
        app.launchArguments += UITestChat.seededDefaults(
            extraAgentNames: (1...12).map { "\(Self.address) worker \($0)" }
        )
        if let place {
            let numbers = place.map { "<real>\($0)</real>" }.joined()
            app.launchArguments += [
                "-immersiveHUDOffset.v1",
                "<?xml version=\"1.0\"?><plist version=\"1.0\"><array>\(numbers)</array></plist>",
            ]
        }
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 30))
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20), "The window did not give way to Immersive")
        let search = "Search agents or URL"
        wait("the Immersive search field to take the keyboard") { $0.keyboard == search }
        typeFirst("e", "Immersive search") { self.controls.report?.fields[search] == "e" }
        type("xample.com")
        wait("the whole address and its browser result") {
            $0.fields[search] == Self.address && $0.buttons.contains("Open in Browser")
        }
        // Time for the list to arrive and the field to settle, for captures.
        sleep(8)

        // Return is only how this fixture leaves the room after checking the search.
        type("\n")
        if !immersive.waitForExistence(timeout: 5) {
            print("Simulator Return did not reach the HUD. Leaving through the fixture submit action.")
            _ = controls.next(press: "Submit HUD query")
            XCTAssertTrue(immersive.waitForExistence(timeout: 20), "The search layout fixture did not leave Immersive")
        }
    }
}

/// Drives the actual custom hover phases in the RealityView attachment. Use simctl to capture
/// the attachment, which XCTest cannot see in its screenshots.
@MainActor
final class VisionAgentBarIdleUITests: ImmersiveControlsTestCase {
    private var server: PageServer!
    private let search = "Search agents or URL"

    override func setUp() async throws {
        continueAfterFailure = false
        let controls = controls
        server = try await PageServer.start(pages: ["/chat": UITestChat.page], routes: [
            "/controls": { PageServer.Response(body: controls.answer($0.query["state"] ?? "")) },
        ])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchArguments += UITestChat.seededDefaults()
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testCollapsedCircleTapFocusesTheEditorAndFindsAnAgent() {
        app.launchEnvironment["TUNER_UITEST_AGENT_BAR_WINDOW"] = "1"
        app.launch()
        let circle = app.buttons["Open Agent Search"]
        XCTAssertTrue(circle.waitForExistence(timeout: 15))
        pause(3.5)
        XCTAssertFalse(app.buttons["Menu"].exists, "The idle Menu should not be a target")
        let before = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        before.name = "Agent Bar circle before tapping"
        before.lifetime = .keepAlways
        add(before)

        circle.tap()
        XCTAssertTrue(circle.waitForNonExistence(timeout: 5), "The circle should give way to the editor")
        let editor = app.textFields[search]
        let focused = NSPredicate { _, _ in editor.value(forKey: "hasKeyboardFocus") as? Bool == true }
        expectation(for: focused, evaluatedWith: editor)
        waitForExpectations(timeout: 5)
        typeFirst("c", "Search after tapping the circle") { (editor.value as? String) == "c" }
        type("opy")
        XCTAssertTrue(app.staticTexts[UITestChat.agentName].waitForExistence(timeout: 10))
        let after = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        after.name = "Agent search results after tapping the circle"
        after.lifetime = .keepAlways
        add(after)

        let menu = app.buttons["Menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        XCTAssertTrue(app.buttons["Exit Immersive"].waitForExistence(timeout: 5))
    }

    func testActivatedBarReturnsToIdleWhenSearchLosesFocus() throws {
        try enterImmersive()
        try press("End agent bar hover")
        try press("Open Agent Search")
        wait("the activated search and Menu") { $0.keyboard == search && $0.buttons.contains("Menu") }
        print("AGENT_BAR_COLLAPSE_RECORD")
        pause(2)

        try typeIn("Message", "")
        wait("the bar to collapse without changing composer focus") {
            $0.keyboard == "Message" && !$0.buttons.contains("Menu")
        }
        pause(2)
        XCTAssertEqual(controls.report?.fields[search], "")
        XCTAssertEqual(controls.report?.keyboard, "Message")
    }

    func testVisualHoverFocusAndQuerySurviveTheMorph() throws {
        try enterImmersive()
        try press("End agent bar hover")
        pause(3.5)
        shot("circle")
        try press("Show agent bar hover")
        XCTAssertNil(controls.report?.keyboard, "Visual hover must leave keyboard focus alone")
        XCTAssertFalse(controls.report?.buttons.contains("Menu") == true, "Gaze alone should leave Menu hidden")
        shot("expanded")
        try press("Pulse agent bar hover")
        shot("during-idle-delay", for: 1)
        pause(3)
        shot("after-idle-delay")

        try press("Show agent bar hover")
        try press("Head toward agent bar")
        try typeIn(search, "")
        try press("End agent bar hover")
        pause(3.5)
        XCTAssertEqual(controls.report?.keyboard, search)
        shot("focused-without-hover")
        typeFirst("q", "The agent bar") { controls.report?.fields[search] == "q" }
        type("uartz")
        wait("the unmatched query") { $0.fields[search] == "quartz" }

        try press("Head away from agent bar")
        pause(13)
        XCTAssertEqual(controls.report?.keyboard, search, "A nonempty query must keep its focus")
        try typeIn("Message", "")
        wait("the composer to own focus without clearing the query") {
            $0.keyboard == "Message" && $0.fields[search] == "quartz"
        }
        shot("query-with-composer-focus")
        try typeIn(search, ".com")
        wait("the address result") { $0.fields[search] == "quartz.com" }
        try typeIn("Message", "")
        shot("results")
        XCTAssertEqual(controls.report?.fields[search], "quartz.com")
        XCTAssertEqual(controls.report?.keyboard, "Message")

        try typeIn(search, "")
        try press("Clear search")
        wait("the empty focused search") { $0.keyboard == search && $0.fields[search] == "" }
        try typeIn("Message", "")
        pause(3.5)
        XCTAssertEqual(controls.report?.keyboard, "Message", "The search must leave the composer's keyboard alone")
        shot("circle-with-composer-focus")
        try press("Show agent bar hover")
        XCTAssertEqual(controls.report?.keyboard, "Message", "Visual expansion cannot take the keyboard")
        XCTAssertEqual(controls.report?.fields[search], "")
    }

    func testEmptySearchFocusExpiresOnlyAfterContinuousLookAway() throws {
        try enterImmersive()
        try press("Show agent bar hover")
        try press("Head toward agent bar")
        try typeIn(search, "")
        try press("End agent bar hover")

        try press("Head away from agent bar")
        pause(8)
        try press("Head toward agent bar")
        pause(1)
        try press("Head away from agent bar")
        pause(6)
        XCTAssertEqual(controls.report?.keyboard, search, "Looking back resets the away interval")

        typeFirst("q", "The agent bar while looking away") { controls.report?.fields[search] == "q" }
        try press("Clear search")
        wait("the search to become empty") { $0.fields[search] == "" }
        pause(7)
        XCTAssertEqual(controls.report?.keyboard, search, "Typing and clearing restarts the away interval")

        try press("Head tracking unavailable for agent bar")
        pause(13)
        XCTAssertEqual(controls.report?.keyboard, search, "Unavailable tracking cannot release focus")
        let start = Date()
        try press("Head away from agent bar")
        wait("the empty search to release its own focus", timeout: 16) { $0.keyboard == nil }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 11.5)
        XCTAssertEqual(controls.report?.fields[search], "")
    }

    private func enterImmersive() throws {
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 30))
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20))
    }

    private func pause(_ duration: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(duration))
    }

    func testIdleDelayIsExposedInFollowingSettings() {
        app.launchArguments += ["-settingsTab", "following"]
        app.launch()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20))
        settings.tap()
        let defaultDelay = app.staticTexts["Agent bar idle delay, 3 s"]
        let increasedDelay = app.staticTexts["Agent bar idle delay, 4 s"]
        XCTAssertTrue(defaultDelay.waitForExistence(timeout: 10))
        app.steppers.buttons["plus"].tap()
        XCTAssertTrue(increasedDelay.waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        settings.tap()
        XCTAssertTrue(increasedDelay.waitForExistence(timeout: 5))
        app.steppers.buttons["minus"].tap()
        XCTAssertTrue(defaultDelay.waitForExistence(timeout: 5))
    }

    private func shot(_ name: String, for duration: TimeInterval = 3) {
        print("AGENT_BAR_SHOT \(name)")
        RunLoop.current.run(until: Date().addingTimeInterval(duration))
    }
}
