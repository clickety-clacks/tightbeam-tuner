import XCTest

/// Types a web address that twelve agents match into the Immersive search field, at its usual place
/// and dragged high in view, and leaves the list up for a while. UI tests cannot reach the Immersive
/// Space's panels, and their screenshots are blank on visionOS: to see that all eleven lines are in
/// view, record the simulator with `xcrun simctl io <device> recordVideo` while this test runs.
@MainActor
final class VisionSearchResultsUITests: XCTestCase {
    private static let address = "example.com"

    private var server: PageServer!
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        server = try await PageServer.start(pages: ["/chat": UITestChat.page])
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
        app = XCUIApplication()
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
        sleep(3)

        // The first key typed into an Immersive field after a launch can be lost, in any app.
        app.typeKey(.delete, modifierFlags: [])
        type(Self.address)
        // Time for the list to arrive and the field to settle, for captures.
        sleep(8)

        // For this test, Return leaves Immersive when the address arrived whole.
        type("\n")
        XCTAssertTrue(immersive.waitForExistence(timeout: 30), "Typing did not arrive")
    }

    private func type(_ text: String) {
        for key in text { app.typeKey(XCUIKeyboardKey(rawValue: String(key)), modifierFlags: []) }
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
        server = try await PageServer.start(pages: [:], routes: [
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

    func testQuerySurvivesCollapseAndResultsKeepBarExpanded() throws {
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 30))
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20))

        try press("Show agent bar hover")
        XCTAssertNil(controls.report?.keyboard, "Visual hover must leave keyboard focus alone")
        try typeIn(search, "")
        typeFirst("q", "The agent bar") { controls.report?.fields[search] == "q" }
        // This query has no matches. Appending .com adds an address result.
        type("uartz")
        wait("the unmatched query") { $0.fields[search] == "quartz" }

        shot("expanded")
        try press("End agent bar hover")
        wait("the query while idle") { $0.fields[search] == "quartz" }
        shot("circle")
        // A temporary active phase returns to normal hover handling when its animation completes.
        try press("Pulse agent bar hover")
        shot("during-idle-delay", for: 1)
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        shot("after-idle-delay")
        XCTAssertEqual(controls.report?.fields[search], "quartz")

        try press("Show agent bar hover")
        shot("expanded-again")
        XCTAssertEqual(controls.report?.fields[search], "quartz")
        type(".com")
        wait("the matched query") { $0.fields[search] == "quartz.com" }
        try press("End agent bar hover")
        RunLoop.current.run(until: Date().addingTimeInterval(3.5))
        shot("results")
        XCTAssertEqual(controls.report?.fields[search], "quartz.com")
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
