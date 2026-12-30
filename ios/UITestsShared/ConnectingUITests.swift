import XCTest

/// Connecting a new device, on every platform.
@MainActor
final class ConnectingUITests: XCTestCase {
    private var chat: PageServer!
    /// One without Tuner's agent list.
    private var older: PageServer!
    /// One that doesn't say its gateway and user.
    private var silent: PageServer!
    /// A published one that lists its agents, without what Tuner has shown since.
    private var lacking: PageServer!
    /// One that takes a while to list its agents again, once it has listed them.
    private var slow: PageServer!
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        chat = try await start { _ in }
        older = try await start { $0["/__chat/api/tuner/roster"] = nil }
        lacking = try await start { routes in
            let body = #"{"agents":[{"sessionKey":"s_uitest","displayName":"\#(UITestChat.agentName)","archetype":"generic"}],"incompleteCount":0}"#
            routes["/__chat/api/tuner/roster"] = { _ in PageServer.Response(body: body) }
        }
        silent = try await start { $0["/chat-config.json"] = { _ in PageServer.Response(body: "{}") } }
        slow = try await start { routes in
            let list = routes["/__chat/api/tuner/roster"]!, asked = Counter()
            routes["/__chat/api/tuner/roster"] = { request in
                if asked.next() == 2 { Thread.sleep(forTimeInterval: 8) }
                return list(request)
            }
        }
        app = XCUIApplication()
        app.launchArguments += UITestChat.seededDefaults() + ["-connection.v1", "", "-rosterSnapshot.v1", ""]
    }

    override func tearDown() async throws {
        app?.terminate()
        [chat, older, lacking, silent, slow].forEach { $0?.stop() }
    }

    /// The Chat server's address is all a new device needs. One that can't serve Tuner changes
    /// nothing, and Tuner says why. On iPhone and iPad the chat it opens then fills the screen to
    /// the top edge, under the floating top buttons.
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
        showAgentList()
        XCTAssertTrue(agent.waitForExistence(timeout: 30), "The agents are not listed")
        keepPicture("connected")
        agent.tap()
        XCTAssertTrue(app.staticTexts[UITestChat.replyText].waitForExistence(timeout: 30), "The chat did not open")
#if os(iOS)
        assertChatReachesTheTop("chat-open")
        if UIDevice.current.userInterfaceIdiom == .pad {
            // A regular-width chat reaches the top in either orientation, with or without the agent list beside it.
            XCUIDevice.shared.orientation = .landscapeLeft
            defer { XCUIDevice.shared.orientation = .portrait }
            assertChatReachesTheTop("chat-open-landscape")
        }
#endif
    }

    /// An older server's agents are listed, and the list says that Chat needs updating.
    func testAnOlderServersListSaysChatNeedsUpdating() throws {
        app.launch()
        let field = app.textFields["Chat server URL"]
        XCTAssertTrue(field.waitForExistence(timeout: 30), "Settings did not open")
        connect(to: lacking, in: field)
        XCTAssertTrue(field.waitForNonExistence(timeout: 30), "Settings did not close once connected")
        showAgentList()
        XCTAssertTrue(agent.waitForExistence(timeout: 30), "The agents are not listed")
#if os(visionOS)
        let warning = app.buttons["Chat needs updating"]
#else
        let warning = app.buttons["Show agent list error"]
#endif
        XCTAssertTrue(warning.waitForExistence(timeout: 20), "Nothing says that Chat needs updating")
        warning.tap()
        let said = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Update Tightbeam Chat on the server")).firstMatch
        XCTAssertTrue(said.waitForExistence(timeout: 10), "It does not say what to do")
    }

    /// Closing Settings once the server has answered still brings its agents.
    func testClosingSettingsWhileTheListLoadsStillListsTheAgents() throws {
        app.launch()
        let field = app.textFields["Chat server URL"]
        XCTAssertTrue(field.waitForExistence(timeout: 30), "Settings did not open")
        connect(to: slow, in: field)
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 7), "Settings can't be closed")
        cancel.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "Settings did not close")
        showAgentList()
        XCTAssertTrue(agent.waitForExistence(timeout: 30), "The agents are not listed")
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

    private var agent: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch
    }

    /// An iPad in portrait opens on the chat area, with the agent list behind Show Sidebar.
    private func showAgentList() {
        let sidebar = app.buttons["Show Sidebar"]
        if !agent.waitForExistence(timeout: 5), sidebar.exists { sidebar.tap() }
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

#if os(iOS)
    /// The conversation scrolls up under the floating top buttons to the top of the screen; no
    /// opaque bar sits above it. The chat page's frame starts at the window's top edge, and the
    /// Reload Chat button lies over the page rather than above it.
    private func assertChatReachesTheTop(_ picture: String) {
        let page = app.webViews.firstMatch, reload = app.buttons["Reload Chat"]
        XCTAssertTrue(page.waitForExistence(timeout: 10), "The chat page is not shown")
        XCTAssertTrue(reload.waitForExistence(timeout: 10), "Reload Chat is not shown")
        // After a rotation the window and page take a moment to settle.
        let window = app.windows.firstMatch
        let atTop = expectation(for: NSPredicate { _, _ in page.frame.minY <= window.frame.minY + 1 }, evaluatedWith: page)
        _ = XCTWaiter.wait(for: [atTop], timeout: 10)
        keepPicture(picture)
        XCTAssertLessThanOrEqual(page.frame.minY, window.frame.minY + 1,
                                 "The chat page starts \(page.frame.minY - window.frame.minY) pt below the top of the window")
        XCTAssertTrue(page.frame.contains(reload.frame), "Reload Chat \(reload.frame) is not over the chat page \(page.frame)")
        XCTAssertTrue(app.staticTexts[UITestChat.replyText].isHittable, "The agent's reply is hidden")
    }
#endif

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

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}
