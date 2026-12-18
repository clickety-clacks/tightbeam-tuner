import XCTest

/// The chat zoom scales whole chat pages, text included, in every open chat window. The keys that
/// change it (Command-plus, Command-minus, Command-0) cannot be sent here: the visionOS simulator
/// drops the Command key. So the zoom is set as saved defaults, as the keys save it, and read when
/// the windows open.
@MainActor
final class VisionChatZoomUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!

    private static let secondAgent = "Zoom Test Agent"

    override func setUp() async throws {
        continueAfterFailure = false
        server = try await PageServer.start(pages: ["/chat": UITestChat.page])
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testSavedZoomScalesTextAndLayoutInEveryChatWindow() throws {
        let normal = try openTwoChats(zoom: "1")
        app.terminate()
        let zoomed = try openTwoChats(zoom: "1.5")
        for (before, after) in zip(normal, zoomed) {
            XCTAssertEqual(after.height / before.height, 1.5, accuracy: 0.08, "Text: \(before) -> \(after)")
            XCTAssertEqual(after.width / before.width, 1.5, accuracy: 0.08, "Text: \(before) -> \(after)")
            XCTAssertGreaterThan(after.minY / before.minY, 1.3, "Layout: \(before) -> \(after)")
        }
    }

    /// The reply's frame in each of two chat windows.
    private func openTwoChats(zoom: String) throws -> [CGRect] {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: [Self.secondAgent])
        app.launchArguments += ["-chatPageZoom", zoom]
        app.launch()
        let replies = app.staticTexts.matching(identifier: UITestChat.replyText)
        if !waitFor(timeout: 8, { replies.count == 2 }) {
            for query in ["Copy", "Zoom"] {
                let search = app.textFields["Search agents or URL"]
                XCTAssertTrue(search.waitForExistence(timeout: 20))
                search.tap()
                search.typeText(query + "\n")
                sleep(3)
            }
        }
        XCTAssertTrue(waitFor { replies.count == 2 }, "Expected two chat windows")
        sleep(2)
        return replies.allElementsBoundByIndex.map(\.frame)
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
