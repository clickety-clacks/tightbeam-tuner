import XCTest

/// Enters Immersive with five chats floating, first with no fist and then holding one in front of
/// the head, which the app does when launched for this test since the simulator tracks no hands.
/// It checks only that the window outside closes: the Immersive Space's panels are not exposed to
/// UI tests, and a UI test's screenshots are blank on visionOS. To see the fade, the white circle
/// and the name badges, capture the simulator with `xcrun simctl io <device> screenshot` while this
/// test runs.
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

    /// Enters the Immersive Space with every agent's chat floating in it.
    private func openImmersive(gathering: Bool) throws {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        if gathering { app.launchEnvironment["TUNER_UITEST_FORCE_GATHER"] = "1" }
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: Self.agents)
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 20))
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20), "The window did not give way to Immersive")
        // Time for the windows to be arranged and the gather to ease in, for captures.
        sleep(10)
    }
}
