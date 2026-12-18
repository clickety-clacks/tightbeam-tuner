import XCTest

/// The chat zoom scales whole chat pages, text included, in every chat. The keys that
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

    func testSavedZoomScalesTextAndLayoutInEveryChat() throws {
        let normal = try chatFrames(zoom: "1")
        app.terminate()
        let zoomed = try chatFrames(zoom: "1.5")
        for (before, after) in zip(normal, zoomed) {
            XCTAssertEqual(after.height / before.height, 1.5, accuracy: 0.08, "Text: \(before) -> \(after)")
            XCTAssertEqual(after.width / before.width, 1.5, accuracy: 0.08, "Text: \(before) -> \(after)")
            XCTAssertGreaterThan(after.minY / before.minY, 1.3, "Layout: \(before) -> \(after)")
        }
    }

    /// The reply's frame in each of two agents' chats, chosen one after the other in the list.
    private func chatFrames(zoom: String) throws -> [CGRect] {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: [Self.secondAgent])
        app.launchArguments += ["-chatPageZoom", zoom]
        app.launch()
        return try [UITestChat.agentName, Self.secondAgent].map { name in
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 20))
            row.tap()
            let reply = app.staticTexts[UITestChat.replyText]
            XCTAssertTrue(waitFor { reply.exists }, "Expected \(name)'s chat")
            sleep(2)
            return reply.frame
        }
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
