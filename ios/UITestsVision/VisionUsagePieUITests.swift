import XCTest

/// The plan usage pie in the running app: each chat window has one at its upper right, showing
/// what is left on the account that chat runs on.
@MainActor
final class VisionUsagePieUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        let later = (Date.now.timeIntervalSince1970 + 86_400) * 1000
        server = try await PageServer.start(pages: [
            "/chat": UITestChat.page,
            "/usage/accounts": """
                {"accounts":[{"id":"a","harness":"claude","host":"one","serving":true},
                             {"id":"b","harness":"codex","host":"one","serving":true}]}
                """,
            "/usage/capacity": """
                {"results":[{"accountId":"a","sample":{"windows":[{"usedPercent":28,"resetsAt":\(later),"model":null}]}},
                            {"accountId":"b","sample":{"windows":[{"usedPercent":20,"resetsAt":\(later),"model":null},
                                                                  {"usedPercent":91,"resetsAt":\(later),"model":null}]}}]}
                """,
        ])
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testEachChatWindowShowsItsAccountsRemainingUsageAtItsUpperRight() throws {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_USAGE"] = server.url("/usage").absoluteString
        app.launchArguments += UITestChat.seededDefaults(
            extraAgentNames: ["Pie Test Agent"],
            agentDetails: [["harness": "claude", "host": "one"], ["harness": "codex", "host": "one"]]
        )
        app.launch()
        let pies = app.descendants(matching: .any).matching(identifier: "chat-usage-pie")
        if !waitFor(timeout: 8, { pies.count == 2 }) {
            for query in ["Copy", "Pie"] {
                let search = app.textFields["Search agents or URL"]
                XCTAssertTrue(search.waitForExistence(timeout: 20))
                search.tap()
                search.typeText(query + "\n")
                sleep(3)
            }
        }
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

    private func waitFor(timeout: TimeInterval = 15, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }
}
