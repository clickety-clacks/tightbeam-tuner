import XCTest

/// Typing in the Immersive Space, on the first visit and after leaving and entering again. UI tests
/// cannot reach the Immersive Space's panels, so the app is launched with its immersive search field
/// taking the keyboard. The test types a word there with real key presses, and only that word leaves
/// Immersive, so the list coming back shows that the typing arrived.
@MainActor
final class VisionImmersiveTypingUITests: XCTestCase {
    private static let word = "leave"

    private var server: PageServer!
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        server = try await PageServer.start(pages: ["/chat": UITestChat.page])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_IMMERSIVE_TYPING"] = Self.word
        app.launchArguments += UITestChat.seededDefaults()
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testTypingArrivesOnEveryVisitToImmersive() throws {
        app.launch()
        for visit in 1...8 {
            // Straight back in as soon as the list returns, while the last visit may still be closing.
            let immersive = app.buttons["Immersive"]
            XCTAssertTrue(immersive.waitForExistence(timeout: 30), "Visit \(visit): typing did not arrive")
            // A second tap while Immersive is opening must not leave the window open.
            if visit.isMultiple(of: 3) { immersive.doubleTap() } else { immersive.tap() }

            // Everything outside closes for the visit. The system can bring a window back a moment
            // later, which Tuner closes again: one left open takes the keyboard.
            let list = app.searchFields["Search agents or URL"]
            XCTAssertTrue(waitFor(timeout: 20) { !list.exists }, "Visit \(visit): the list did not close")
            sleep(3)
            XCTAssertFalse(list.exists, "Visit \(visit): the list is open in Immersive")

            // The first key typed into an Immersive field after a launch can be lost, in any app.
            if visit == 1 { app.typeKey(.delete, modifierFlags: []) }
            for key in Self.word + "\n" {
                app.typeKey(XCUIKeyboardKey(rawValue: String(key)), modifierFlags: [])
            }
        }
        XCTAssertTrue(app.buttons["Immersive"].waitForExistence(timeout: 30), "Last visit: typing did not arrive")
    }

    private func waitFor(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }
}
