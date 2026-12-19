import XCTest

/// Connecting a new device, on every platform.
@MainActor
final class ConnectingUITests: XCTestCase {
    private var chat: PageServer!
    /// One without Tuner's agent list.
    private var older: PageServer!
    /// One that doesn't say its gateway and user.
    private var silent: PageServer!
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        chat = try await start { _ in }
        older = try await start { $0["/__chat/api/tuner/roster"] = nil }
        silent = try await start { $0["/chat-config.json"] = { _ in PageServer.Response(body: "{}") } }
        app = XCUIApplication()
        app.launchArguments += UITestChat.seededDefaults() + ["-connection.v1", "", "-rosterSnapshot.v1", ""]
    }

    override func tearDown() async throws {
        app?.terminate()
        [chat, older, silent].forEach { $0?.stop() }
    }

    /// The Chat server's address is all a new device needs. One that can't serve Tuner changes
    /// nothing, and Tuner says why.
    func testTheChatServersAddressConnects() throws {
        app.launch()
        let field = app.textFields["Chat server URL"]
        XCTAssertTrue(field.waitForExistence(timeout: 30), "Settings did not open")
        XCTAssertFalse(app.textFields["Gateway URL"].exists, "Asks for what the server says")
        XCTAssertFalse(app.textFields["Tightbeam user"].exists, "Asks for what the server says")
        keepPicture("new-device")

        connect(to: older, in: field)
        XCTAssertTrue(text(containing: "Update Tightbeam Chat on the server").waitForExistence(timeout: 20))
        keepPicture("older-chat")

        connect(to: chat, in: field)
        XCTAssertTrue(field.waitForNonExistence(timeout: 30), "Settings did not close once connected")
        let agent = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch
        // An iPad in portrait opens on the chat area, with the agent list behind Show Sidebar.
        let sidebar = app.buttons["Show Sidebar"]
        if !agent.waitForExistence(timeout: 5), sidebar.exists { sidebar.tap() }
        XCTAssertTrue(agent.waitForExistence(timeout: 30), "The agents are not listed")
        keepPicture("connected")
        agent.tap()
        XCTAssertTrue(app.staticTexts[UITestChat.replyText].waitForExistence(timeout: 30), "The chat did not open")
    }

    /// A server that doesn't say its gateway and user has Tuner ask for them.
    func testAsksForWhatTheServerDoesNotSay() throws {
        app.launch()
        let field = app.textFields["Chat server URL"]
        XCTAssertTrue(field.waitForExistence(timeout: 30), "Settings did not open")
        connect(to: silent, in: field)
        let gateway = app.textFields["Gateway URL"], user = app.textFields["Tightbeam user"]
        XCTAssertTrue(gateway.waitForExistence(timeout: 20), "Does not ask for the gateway")
        gateway.tap()
        gateway.typeText("http://127.0.0.1:9")
        user.tap()
        user.typeText("tester")
        app.buttons["Save and connect"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 30), "Settings did not close once connected")
    }

    private func start(_ change: (inout [String: PageServer.Route]) -> Void) async throws -> PageServer {
        var routes = UITestChat.chatServerRoutes()
        change(&routes)
        return try await PageServer.start(pages: ["/": UITestChat.page], routes: routes)
    }

    private func connect(to server: PageServer, in field: XCUIElement) {
        field.tap()
        if let value = field.value as? String, value != "Chat server URL", !value.isEmpty {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
        }
        field.typeText(server.url("").absoluteString)
        app.buttons["Save and connect"].tap()
    }

    private func text(containing part: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    private func keepPicture(_ name: String) {
#if !os(visionOS) // Its simulator takes no pictures from a test.
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
#endif
    }
}
