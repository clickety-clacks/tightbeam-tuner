import XCTest

/// Fisting in the Immersive Space: while a fist gathers the off-screen indicators into a ring
/// round it, everything else fades to a quarter and a thin white circle is drawn round the fist
/// where the indicators sit, with an agent name badge over each window in view. The simulator
/// tracks no hands, so the app is launched holding a fist in front of the head. The Immersive
/// Space's panels are not exposed to UI tests, so the result is seen in the screenshots attached
/// to the test, one without the fist and one with it.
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

    func testGatherDimsTheSceneAndDrawsTheRing() throws {
        try openImmersive(gathering: false)
        attachScreenshot("immersive-no-fist")
        app.terminate()

        try openImmersive(gathering: true)
        attachScreenshot("immersive-fist-gathered")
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
        // The windows are arranged, and the dimming and ring eased in.
        sleep(10)
    }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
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
