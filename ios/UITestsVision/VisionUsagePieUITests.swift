import XCTest

/// The plan usage pie in the running app: the chat in the window has one at its upper right,
/// showing what is left on the account that chat runs on.
@MainActor
final class VisionUsagePieUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!

    private let capacity = Capacity()

    /// Serves the chat page, a web page, provider accounts, and what each test gives
    /// `capacity` for them. The tests are not async: a failed check in one would leave `tearDown`
    /// waiting for the main actor for good.
    override func setUp() async throws {
        continueAfterFailure = false
        let capacity = capacity
        server = try await PageServer.start(pages: [
            "/chat": UITestChat.page,
            "/page": "<!doctype html><html><head>\(UITestChat.style)</head><body><p>A web page</p></body></html>",
        ], routes: [
            "/__chat/api/tuner/plan-usage": { _ in
                PageServer.Response(body: #"{"accounts":{"accounts":[{"id":"a","harness":"claude","host":"one","serving":true},{"id":"b","harness":"codex","host":"one","serving":true},{"id":"grouped","harness":"antigravity","host":"one","serving":true}]},"capacity":{"results":[\#(capacity.results)]}}"#)
            },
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
    func testTheWindowShowsTheChosenChatsRemainingUsageBesideReloadChat() throws {
        let later = time(86_400), now = time(0)
        capacity.results = """
            {"accountId":"a","sample":{"observedAt":\(now),"windows":[{"usedPercent":28,"resetsAt":\(later),"model":null}]}},
            {"accountId":"b","sample":{"observedAt":\(now),"windows":[{"usedPercent":20,"resetsAt":\(later),"model":null},
                                                                     {"usedPercent":91,"resetsAt":\(later),"model":null}]}}
            """
        launch()
        for (agent, left) in [(Self.agents[0], "72%"), (Self.agents[1], "9%")] {
            try choose(agent)
            XCTAssertTrue(waitFor { shown == [left] }, "\(agent) has no pie at \(left), but \(shown): \(app.debugDescription)")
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
    func testPieGoesWhenItsReadingGetsTooOldAndNeverShowsForAnExpiredLogin() throws {
        let later = time(86_400)
        capacity.results = """
            {"accountId":"a","sample":{"observedAt":\(time(150 - 30 * 60)),"windows":[{"usedPercent":28,"resetsAt":\(later),"model":null}]}},
            {"accountId":"b","error":{"code":"CREDENTIAL_EXPIRED"},
             "sample":{"observedAt":\(time(0)),"windows":[{"usedPercent":7,"resetsAt":\(later),"model":null}]}}
            """
        launch()
        try choose(Self.agents[0])
        XCTAssertTrue(waitFor { shown == ["72%"] }, "Expected a pie, found \(shown)")
        // The usage has been read by now, so nothing is still to come for the other account.
        try choose(Self.agents[1])
        XCTAssertTrue(waitFor { pies.count == 0 }, "A pie shows for an expired login")
        try choose(Self.agents[0])
        XCTAssertTrue(waitFor { shown == ["72%"] }, "Expected the pie again, found \(shown)")
        server.stop()
        XCTAssertTrue(waitFor(timeout: 170) { pies.count == 0 }, "The old reading is still shown")
        XCTAssertEqual(replies.count, 1, "The chat stays")
    }

    func testAntigravityChatsShowTheServingAccountsApplicableGroup() throws {
        capacity.results = """
            {"accountId":"grouped","sample":{"observedAt":\(time(0)),"windows":[
              {"usedPercent":20,"model":"Gemini Models","resetsAt":\(time(604_800))},
              {"usedPercent":28,"model":"Gemini Models","resetsAt":\(time(18_000))},
              {"usedPercent":85,"model":"Claude and GPT models","resetsAt":\(time(604_800))},
              {"usedPercent":40,"model":"Claude and GPT models","resetsAt":\(time(18_000))}
            ]}},
            {"accountId":"b","sample":{"observedAt":\(time(0)),"windows":[
              {"usedPercent":40,"model":null},
              {"usedPercent":99,"model":"Claude and GPT models"}
            ]}}
            """
        let agents = [
            (UITestChat.agentName, "antigravity", "gemini-flash", "72%"),
            ("Sonnet Quota", "antigravity", "claude-sonnet", "15%"),
            ("GPT Quota", "antigravity", "gpt-5", "15%"),
            ("Codex Quota", "codex", "gpt-5", "60%"),
        ]
        launch(extraAgents: agents.dropFirst().map { $0.0 },
               details: agents.map { ["harness": $0.1, "host": "one", "model": $0.2] })
        for (agent, _, _, left) in agents {
            try choose(agent)
            XCTAssertTrue(waitFor { shown == [left] }, "\(agent) expected \(left), saw \(shown)")
        }
    }

    private static let agents = [UITestChat.agentName, "Pie Test Agent"]
    /// The window's toolbar can expose the pie more than once, and without its identifier.
    private var pies: XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Plan usage left'"))
    }
    private var shown: Set<String> { Set(pies.allElementsBoundByIndex.compactMap { $0.value as? String }) }
    private var replies: XCUIElementQuery { app.staticTexts.matching(identifier: UITestChat.replyText) }

    private func launch(extraAgents: [String]? = nil, details: [[String: String]]? = nil) {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchArguments += UITestChat.seededDefaults(
            chatServer: server.url("").absoluteString, extraAgentNames: extraAgents ?? [Self.agents[1]],
            agentDetails: details ?? [["harness": "claude", "host": "one"], ["harness": "codex", "host": "one"]]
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

/// The results the stand-in gateway gives for `capacity`. The server's routes run on its own queue.
private final class Capacity: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ""

    var results: String {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
