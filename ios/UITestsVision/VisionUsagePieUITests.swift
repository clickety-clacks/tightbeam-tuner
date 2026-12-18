import XCTest

/// The plan usage pie in the running app: the chat in the window has one at its upper right,
/// showing what is left on the account that chat runs on.
@MainActor
final class VisionUsagePieUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// Serves the chat page, two accounts, one for each agent, and `capacity`'s results for them.
    private func serve(capacity results: String) async throws {
        server = try await PageServer.start(pages: [
            "/chat": UITestChat.page,
            "/page": "<!doctype html><html><head>\(UITestChat.style)</head><body><p>A web page</p></body></html>",
            "/usage/accounts": """
                {"accounts":[{"id":"a","harness":"claude","host":"one","serving":true},
                             {"id":"b","harness":"codex","host":"one","serving":true}]}
                """,
            "/usage/capacity": #"{"results":[\#(results)]}"#,
        ])
    }

    /// Milliseconds since 1970, as the CLI writes times.
    private func time(_ secondsFromNow: TimeInterval) -> Double { (Date.now.timeIntervalSince1970 + secondsFromNow) * 1000 }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    /// Pictures of the pie in the window and in Immersive: capture the simulator with
    /// `xcrun simctl io <device> screenshot` while this test runs.
    func testTheWindowShowsTheChosenChatsRemainingUsageBesideReloadChat() async throws {
        let later = time(86_400), now = time(0)
        try await serve(capacity: """
            {"accountId":"a","sample":{"observedAt":\(now),"windows":[{"usedPercent":28,"resetsAt":\(later),"model":null}]}},
            {"accountId":"b","sample":{"observedAt":\(now),"windows":[{"usedPercent":20,"resetsAt":\(later),"model":null},
                                                                     {"usedPercent":91,"resetsAt":\(later),"model":null}]}}
            """)
        launch()
        for (agent, left) in [(Self.agents[0], "72%"), (Self.agents[1], "9%")] {
            try choose(agent)
            XCTAssertTrue(waitFor { pies.count == 1 && pies.firstMatch.value as? String == left }, "\(agent) has no pie at \(left)")
            XCTAssertEqual(pies.firstMatch.label, "Plan usage left")
            // At the upper right of the chat, beside the reload button.
            let pie = pies.firstMatch.frame, reload = app.buttons["Reload Chat"].frame, reply = replies.firstMatch.frame
            let apart = max(pie.minX - reload.maxX, reload.minX - pie.maxX)
            XCTAssertTrue(apart >= 0 && apart < 60 && abs(pie.midY - reload.midY) < 20, "Pie \(pie) is not beside the reload button \(reload)")
            XCTAssertTrue(pie.maxY < reply.minY && pie.minX > reply.midX, "Pie \(pie) is not at the upper right of the chat \(reply)")
        }

        // A web page has none.
        let search = app.searchFields["Search agents or URL"]
        search.tap()
        search.typeText(server.url("/page").absoluteString + "\n")
        XCTAssertTrue(app.staticTexts["A web page"].waitForExistence(timeout: 20))
        XCTAssertEqual(pies.count, 0, "A web page shows a pie")

        // Immersive has it at the right end of the title, which is not exposed to the test.
        try choose(Self.agents[0])
        let immersive = app.buttons["Immersive"]
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20), "The window did not give way to Immersive")
        sleep(10)
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// One account's login has expired; the other's reading gets too old while the app is open and
    /// the gateway has stopped answering.
    func testPieGoesWhenItsReadingGetsTooOldAndNeverShowsForAnExpiredLogin() async throws {
        let later = time(86_400)
        try await serve(capacity: """
            {"accountId":"a","sample":{"observedAt":\(time(150 - 30 * 60)),"windows":[{"usedPercent":28,"resetsAt":\(later),"model":null}]}},
            {"accountId":"b","error":{"code":"CREDENTIAL_EXPIRED"},
             "sample":{"observedAt":\(time(0)),"windows":[{"usedPercent":7,"resetsAt":\(later),"model":null}]}}
            """)
        launch()
        try choose(Self.agents[0])
        XCTAssertTrue(waitFor { pies.count == 1 }, "Expected a pie")
        XCTAssertEqual(pies.firstMatch.value as? String, "72%")
        // The usage has been read by now, so nothing is still to come for the other account.
        try choose(Self.agents[1])
        XCTAssertTrue(waitFor { pies.count == 0 }, "A pie shows for an expired login")
        try choose(Self.agents[0])
        XCTAssertTrue(waitFor { pies.count == 1 }, "Expected the pie again")
        server.stop()
        XCTAssertTrue(waitFor(timeout: 170) { pies.count == 0 }, "The old reading is still shown")
        XCTAssertEqual(replies.count, 1, "The chat stays")
    }

    private static let agents = [UITestChat.agentName, "Pie Test Agent"]
    private var pies: XCUIElementQuery { app.descendants(matching: .any).matching(identifier: "chat-usage-pie") }
    private var replies: XCUIElementQuery { app.staticTexts.matching(identifier: UITestChat.replyText) }

    private func launch() {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_USAGE"] = server.url("/usage").absoluteString
        app.launchArguments += UITestChat.seededDefaults(
            extraAgentNames: [Self.agents[1]],
            agentDetails: [["harness": "claude", "host": "one"], ["harness": "codex", "host": "one"]]
        )
        app.launch()
    }

    /// Chooses `agent` in the list and waits for its chat.
    private func choose(_ agent: String) throws {
        let search = app.searchFields["Search agents or URL"]
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        search.tap()
        search.typeText(agent + "\n")
        XCTAssertTrue(app.buttons["Reload Chat"].waitForExistence(timeout: 20))
        XCTAssertTrue(waitFor { replies.count == 1 }, "\(agent)'s chat did not open")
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
