import XCTest

/// With a hardware keyboard, Command-plus, Command-minus and Command-0 zoom the chat page as they
/// zoom a page in Safari, with the message field focused, and the size is kept across launches.
@MainActor
final class ChatZoomKeyUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        server = try await PageServer.start(pages: ["/chat": UITestChat.page])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchArguments += UITestChat.seededDefaults()
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testCommandPlusMinusAndZeroZoomTheChatAndTheSizeIsKept() throws {
        app.launch()
        var reply = openChat()
        let field = app.textViews["Message"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        // Start from actual size, whatever an earlier run left.
        command("0")
        // Zooming the page moves the reply away from the page's corner in proportion; the reported
        // height of web text does not change.
        let start = reply.frame.minY
        func scale() -> CGFloat { reply.frame.minY / start }

        // Command-= is Command-plus without Shift, as in Safari; Command-+ (with Shift) works too.
        command("=")
        XCTAssertTrue(waitFor { abs(scale() - 1.15) < 0.03 }, "Command-=: \(scale())")
        command("+")
        XCTAssertTrue(waitFor { abs(scale() - 1.25) < 0.03 }, "Command-+: \(scale())")
        attach("zoomed-in")

        command("-")
        command("-")
        command("-")
        XCTAssertTrue(waitFor { abs(scale() - 0.85) < 0.03 }, "Command-minus: \(scale())")
        attach("zoomed-out")
        command("0")
        XCTAssertTrue(waitFor { abs(scale() - 1) < 0.03 }, "Command-0: \(scale())")
        // The shortcuts typed nothing into the field.
        XCTAssertEqual(field.value as? String ?? "", "")

        // The size is kept across launches.
        command("=")
        XCTAssertTrue(waitFor { abs(scale() - 1.15) < 0.03 })
        app.terminate()
        app.launch()
        reply = openChat()
        XCTAssertTrue(waitFor { abs(scale() - 1.15) < 0.03 }, "After relaunch: \(scale())")
        attach("zoom-kept-after-relaunch")
        command("0")
    }

    private func openChat() -> XCUIElement {
        // An iPad in portrait opens on the chat area, with the agent list behind Show Sidebar.
        let sidebar = app.buttons["Show Sidebar"]
        if sidebar.waitForExistence(timeout: 10) { sidebar.tap() }
        let agent = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch
        XCTAssertTrue(agent.waitForExistence(timeout: 20))
        agent.tap()
        let reply = app.staticTexts[UITestChat.replyText]
        XCTAssertTrue(reply.waitForExistence(timeout: 20))
        return reply
    }

    private func command(_ key: String) {
        app.typeKey(key, modifierFlags: .command)
    }

    private func waitFor(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }

    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
