import XCTest

/// The plan usage pie in the running app: each chat window has one at its upper right, showing
/// what is left on the account that chat runs on.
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

    func testEachChatWindowShowsItsAccountsRemainingUsageAtItsUpperRight() async throws {
        let later = time(86_400), now = time(0)
        try await serve(capacity: """
            {"accountId":"a","sample":{"observedAt":\(now),"windows":[{"usedPercent":28,"resetsAt":\(later),"model":null}]}},
            {"accountId":"b","sample":{"observedAt":\(now),"windows":[{"usedPercent":20,"resetsAt":\(later),"model":null},
                                                                     {"usedPercent":91,"resetsAt":\(later),"model":null}]}}
            """)
        try openTwoChats()
        XCTAssertTrue(waitFor { pies.count == 2 }, "Expected a pie on each of two chat windows, found \(pies.count)")
        XCTAssertEqual(Set(pies.allElementsBoundByIndex.compactMap { $0.value as? String }), ["72%", "9%"])
        XCTAssertEqual(Set(pies.allElementsBoundByIndex.map(\.label)), ["Plan usage left"])

        // At the right end of the row above the window: past the reload button.
        let reloads = app.buttons.matching(NSPredicate(format: "label == 'Reload Chat'")).allElementsBoundByIndex.map(\.frame)
        for pie in pies.allElementsBoundByIndex.map(\.frame) {
            XCTAssertTrue(reloads.contains { $0.maxX <= pie.minX && pie.minX - $0.maxX < 60 && abs($0.midY - pie.midY) < 20 },
                          "Pie \(pie) is not beside a reload button \(reloads)")
        }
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
        try openTwoChats()
        XCTAssertTrue(waitFor { pies.count == 1 }, "Expected one pie, found \(pies.count)")
        XCTAssertEqual(pies.firstMatch.value as? String, "72%")
        server.stop()
        XCTAssertTrue(waitFor(timeout: 170) { pies.count == 0 }, "The old reading is still shown")
        XCTAssertEqual(replies.count, 2, "The chat windows stay")
    }

    private var pies: XCUIElementQuery { app.descendants(matching: .any).matching(identifier: "chat-usage-pie") }
    private var replies: XCUIElementQuery { app.staticTexts.matching(identifier: UITestChat.replyText) }

    private func openTwoChats() throws {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_USAGE"] = server.url("/usage").absoluteString
        app.launchArguments += UITestChat.seededDefaults(
            extraAgentNames: ["Pie Test Agent"],
            agentDetails: [["harness": "claude", "host": "one"], ["harness": "codex", "host": "one"]]
        )
        app.launch()
        if !waitFor(timeout: 8, { replies.count == 2 }) {
            for query in ["Copy", "Pie"] {
                let search = app.textFields["Search agents or URL"]
                XCTAssertTrue(search.waitForExistence(timeout: 20))
                search.tap()
                search.typeText(query + "\n")
                sleep(3)
            }
        }
        XCTAssertTrue(waitFor { replies.count == 2 }, "Expected two chat windows")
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
