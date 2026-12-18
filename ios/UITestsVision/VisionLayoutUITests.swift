import XCTest

/// The Immersive Space's layout in the running app: a page's window opens in front, popping in as
/// the window it covers moves aside; two fists turn, raise and flick the turntable outward; then the
/// page is dragged over a neighbour, which peeks out and springs back. The app plays the hands
/// itself (`UITestLayoutScript`). It checks only that the app is still running afterwards: the
/// Immersive Space's panels are not exposed to UI tests, and a UI test's screenshots are blank on
/// visionOS. To see the layout move, record the simulator with
/// `xcrun simctl io <device> recordVideo` while this test runs.
@MainActor
final class VisionLayoutUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!

    private static let agents = ["Layout Second Agent", "Layout Third Agent"]

    override func setUp() async throws {
        continueAfterFailure = false
        server = try await PageServer.start(pages: [
            "/chat": UITestChat.page,
            "/page": "<!doctype html><html><head><title>Opened Page</title>\(UITestChat.style)</head><body><h1>Opened page</h1></body></html>",
        ])
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testOpeningDraggingAndTurningInImmersive() throws {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchEnvironment["TUNER_UITEST_LAYOUT_PAGE"] = server.url("/page").absoluteString
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: Self.agents)
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 20))
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20), "The window did not give way to Immersive")
        // The script's 25 seconds, then time for everything to come to rest.
        sleep(32)
        XCTAssertEqual(app.state, .runningForeground)
    }
}
