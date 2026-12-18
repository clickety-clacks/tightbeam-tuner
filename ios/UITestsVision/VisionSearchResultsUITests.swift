import XCTest

/// Types a web address that twelve agents match into the Immersive search field, at its usual place
/// and dragged high in view, and leaves the list up for a while. UI tests cannot reach the Immersive
/// Space's panels, and their screenshots are blank on visionOS: to see that all eleven lines are in
/// view, record the simulator with `xcrun simctl io <device> recordVideo` while this test runs.
@MainActor
final class VisionSearchResultsUITests: XCTestCase {
    private static let word = "leave"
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
        app.launchEnvironment["TUNER_UITEST_IMMERSIVE_TYPING"] = Self.word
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

        // The field clears and takes another word, so the list comes back.
        for _ in Self.address { app.typeKey(.delete, modifierFlags: []) }
        sleep(3)
        type(Self.word + "\n")
        XCTAssertTrue(immersive.waitForExistence(timeout: 30), "Typing did not arrive")
    }

    private func type(_ text: String) {
        for key in text { app.typeKey(XCUIKeyboardKey(rawValue: String(key)), modifierFlags: []) }
    }
}
