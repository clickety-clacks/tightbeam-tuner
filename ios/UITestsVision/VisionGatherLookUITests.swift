import XCTest

/// Opens five chat windows and taps Immersive, first with no fist and then holding one in front of
/// the head, which the app does when launched for this test since the simulator tracks no hands.
/// It checks nothing after the tap: the Immersive Space's panels are not exposed to UI tests, and a
/// UI test's screenshots are blank on visionOS. To see the fade, the white circle and the name
/// badges, capture the simulator with `xcrun simctl io <device> screenshot` while this test runs.
@MainActor
final class VisionGatherLookUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!

    private static let agents = ["Gather Left Agent", "Gather Right Agent", "Gather Far Agent", "Gather Back Agent"]

    override func setUp() async throws {
        continueAfterFailure = false
        server = try await PageServer.start(pages: ["/chat": UITestChat.page])
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testTapsImmersiveWithAndWithoutAHeldFist() throws {
        try openImmersive(gathering: false)
        app.terminate()
        try openImmersive(gathering: true)
    }

    /// Opens a chat window for every agent, then enters the Immersive Space.
    private func openImmersive(gathering: Bool) throws {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        if gathering { app.launchEnvironment["TUNER_UITEST_FORCE_GATHER"] = "1" }
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: Self.agents)
        app.launch()
        let replies = app.staticTexts.matching(identifier: UITestChat.replyText)
        let expected = Self.agents.count + 1
        if !waitFor(timeout: 8, { replies.count == expected }) {
            for query in ["Copy"] + Self.agents.map({ String($0.split(separator: " ")[1]) }) {
                let search = app.textFields["Search agents or URL"]
                if !search.exists { app.buttons["Show Agents"].firstMatch.tap() }
                XCTAssertTrue(search.waitForExistence(timeout: 20))
                search.tap()
                search.typeText(query + "\n")
                sleep(3)
            }
        }
        XCTAssertTrue(waitFor { replies.count == expected }, "Expected \(expected) chat windows")
        let search = app.textFields["Search agents or URL"]
        if !search.exists { app.buttons["Show Agents"].firstMatch.tap() }
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 10))
        immersive.tap()
        // Time for the windows to be arranged and the gather to ease in, for captures.
        sleep(10)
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
