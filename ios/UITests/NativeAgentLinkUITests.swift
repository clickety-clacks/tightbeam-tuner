import XCTest

@MainActor
final class NativeAgentLinkUITests: XCTestCase {
    func testSystemAgentLinksSelectTheExactChatAndKeepDocumentDelivery() async throws {
        continueAfterFailure = false
        let server = try await PageServer.start(pages: ["/chat": UITestAgentLinks.page], routes: [
            "/__chat/api/tuner/roster": { _ in PageServer.Response(body: UITestAgentLinks.roster, delay: 2) },
        ])
        defer { server.stop() }
        let app = XCUIApplication()
        defer { app.terminate() }
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchArguments = UITestAgentLinks.coldDefaults(server: server)

        app.open(UITestAgentLinks.link)
        XCTAssertTrue(app.staticTexts[UITestAgentLinks.reply].waitForExistence(timeout: 30))
        XCUIDevice.shared.system.open(UITestAgentLinks.otherLink)
        XCTAssertTrue(app.staticTexts[UITestAgentLinks.otherReply].waitForExistence(timeout: 20))

        let sidebar = app.navigationBars.buttons.firstMatch
        if UIDevice.current.userInterfaceIdiom == .phone, sidebar.exists {
            sidebar.tap()
            XCTAssertTrue(app.navigationBars["Agents"].waitForExistence(timeout: 10))
            XCUIDevice.shared.system.open(UITestAgentLinks.otherLink)
            XCTAssertTrue(app.staticTexts[UITestAgentLinks.otherReply].waitForExistence(timeout: 20))
        }
    }

    func testSystemFileURLStillStagesTheSharedDocument() async throws {
        continueAfterFailure = false
        let server = try await PageServer.start(pages: ["/chat": UITestAgentLinks.page])
        defer { server.stop() }
        let app = XCUIApplication()
        defer { app.terminate() }
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchArguments = UITestChat.seededDefaults(
            extraAgentNames: [UITestAgentLinks.name],
            agentDetails: [[:], ["sessionKey": UITestAgentLinks.key]]
        )
        app.open(UITestAgentLinks.link)
        XCTAssertTrue(app.staticTexts[UITestAgentLinks.reply].waitForExistence(timeout: 30))
        guard let path = ProcessInfo.processInfo.environment["TUNER_UITEST_SHARED_FILE"] else {
            throw XCTSkip("The simulator run did not supply a document")
        }
        let document = URL(fileURLWithPath: path)
        app.open(document)
        // A document can start a new app instance. Its bytes wait for a visible chat.
        XCUIDevice.shared.system.open(UITestAgentLinks.link)
        XCTAssertTrue(app.staticTexts[UITestAgentLinks.reply].waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["Remove " + document.lastPathComponent].waitForExistence(timeout: 20))
    }
}
