import XCTest

/// Connecting a new device, on every platform.
@MainActor
final class ConnectingUITests: XCTestCase {
    private static let replyingAgent = "Replying Test Agent"
    /// Two pill colors as Chat returns them, for light and dark appearance.
    private static let amber = UITestDecisionPills.Pill(token: "amber", light: "#B7791F", dark: "#F6C35B")
    private static let red = UITestDecisionPills.Pill(token: "red", light: "#C53030", dark: "#FC8181")

    private var chat: PageServer!
    /// The decision-request pills `chat` shows, and its change stream.
    private let pills = UITestDecisionPills()
    private let changes = ChangeFeed()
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
        pills.show(Self.amber, for: "s_uitest")
        chat = try await start(agentNames: [UITestChat.agentName, Self.replyingAgent], changes: changes) { [pills] routes in
            routes.merge(pills.routes) { _, pill in pill }
        }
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
        // Replies starts from nothing an earlier test read.
        app.launchArguments += ["-repliedLocalReadMarkers", "{}", "-repliedStateSnapshot.v1", ""]
#if os(iOS)
        XCUIDevice.shared.appearance = .light
#endif
    }

    override func tearDown() async throws {
        app?.terminate()
#if os(iOS)
        XCUIDevice.shared.appearance = .light
#endif
        [chat, older, lacking, silent, slow].forEach { $0?.stop() }
    }

    /// The Chat server's address is all a new device needs. One that can't serve Tuner changes
    /// nothing, and Tuner says why. Once connected, a chat showing a decision-request pill is in
    /// Replies once, with a dot the pill's color, open or read, until the request is resolved; then
    /// only an unread reply keeps a chat there.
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

        // A decision request with no new reply puts its chat in Replies once, with the pill's color.
        XCTAssertTrue(waitFor(30) { self.decisionDots(shade(Self.amber)) == 1 },
                      "The chat with a decision-request pill is not in Replies once with the pill's dot")
        XCTAssertTrue(waitFor(10) { self.repliesCount == 1 }, "Replies counts \(String(describing: repliesCount)), not one chat")
        XCTAssertTrue(isInReplies(UITestChat.agentName), "The chat with the request is not in Replies")
#if os(iOS)
        chooseTheme("Dark")
        let darkDotMatched = waitFor(10) {
            self.showAgentList()
            return self.decisionDots(Self.amber.dark) == 1
        }
        if !darkDotMatched {
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "dark-dot-failure-hierarchy"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
            keepPicture("dark-dot-failure")
        }
        XCTAssertTrue(darkDotMatched, "The dot is not the pill's dark color")
        chooseTheme("Light")
        XCTAssertTrue(waitFor(10) {
            self.showAgentList()
            return self.decisionDots(Self.amber.light) == 1
        }, "The dot is not the pill's light color")
        chooseTheme("System")
#endif
        keepPicture("decision-request-in-replies")

        agent.tap()
        XCTAssertTrue(app.staticTexts[UITestChat.replyText].waitForExistence(timeout: 30), "The chat did not open")

        // Open and read, it stays.
        returnToAgentList()
        XCTAssertTrue(waitFor(10) { self.decisionDots(shade(Self.amber)) == 1 && self.repliesCount == 1 },
                      "Opening the chat with the request took it out of Replies")

        // Another chat gets a request and an ordinary reply: one row, with the request's dot.
        XCTAssertTrue(waitFor(10) { self.changes.hasSubscriber }, "Tuner is not following Chat's changes")
        pills.show(Self.red, for: "s_uitest2")
        changes.push("decision_request.changed", refs: ["sessionKey": "s_uitest2"])
        changes.push("message.created",
                     payload: ["seq": 7, "sessionKey": "s_uitest2", "role": "assistant", "turnIncludesHuman": true],
                     refs: ["sessionKey": "s_uitest2"])
        XCTAssertTrue(waitFor(20) { self.decisionDots(shade(Self.red)) == 1 && self.decisionDots(shade(Self.amber)) == 1 },
                      "Each chat with a request is not in Replies once with its own pill's dot")
        XCTAssertTrue(waitFor(10) { self.repliesCount == 2 }, "Replies counts \(String(describing: repliesCount)), not two chats")
        keepPicture("two-decision-requests")

        // Resolved, the request-only chat leaves Replies; the one with an unread reply stays.
        pills.resolveAll()
        changes.push("decision_request.changed")
        XCTAssertTrue(waitFor(20) { self.decisionDots(nil) == 0 }, "A resolved request still shows its dot")
        XCTAssertTrue(waitFor(10) { self.repliesCount == 1 }, "Replies counts \(String(describing: repliesCount)), not the replied chat alone")
        XCTAssertTrue(isInReplies(Self.replyingAgent), "The chat with an unread reply left Replies with its request")
        XCTAssertFalse(isInReplies(UITestChat.agentName), "The chat whose request was resolved is still in Replies")
        keepPicture("decision-requests-resolved")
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

#if os(iOS)
    /// Exercise Tuner's effective appearance through the same control the person uses. Changing
    /// XCUIDevice.appearance during this journey can leave the running app in its light appearance.
    private func chooseTheme(_ name: String) {
        showAgentList()
        app.buttons["Settings"].tap()
        let theme = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Theme'")).firstMatch
        XCTAssertTrue(theme.waitForExistence(timeout: 10))
        if !theme.isHittable { app.swipeUp() }
        theme.tap()
        app.buttons[name].tap()
        XCTAssertTrue(waitFor(10) { theme.label.contains(name) || theme.value as? String == name })
        app.buttons["Cancel"].tap()
        XCTAssertTrue(theme.waitForNonExistence(timeout: 10))
        showAgentList()
    }
#endif

    /// An iPad in portrait opens on the chat area, with the agent list behind Show Sidebar.
    private func showAgentList() {
        let sidebar = app.buttons["Show Sidebar"]
        if (!agent.waitForExistence(timeout: 5) || !agent.isHittable), sidebar.isHittable { sidebar.tap() }
    }

    /// Brings the agent list back beside or over an open chat: an iPhone shows the chat in its
    /// place, and an iPad in portrait closes the list once an agent is chosen.
    private func returnToAgentList() {
        if let replies = sectionHeading("Replies"), replies.isHittable { return }
        let sidebar = app.buttons["Show Sidebar"]
#if os(iOS)
        let back = app.navigationBars.buttons.firstMatch
        if !sidebar.exists, UIDevice.current.userInterfaceIdiom == .phone, back.exists { back.tap() }
#endif
        if sidebar.exists { sidebar.tap() }
        XCTAssertTrue(waitFor(10) { self.sectionHeading("Replies") != nil }, "The agent list did not come back with Replies")
    }

    /// The color Chat's pill shows here: visionOS is always dark, and iPhone and iPad start light.
    private func shade(_ pill: UITestDecisionPills.Pill) -> String {
#if os(visionOS)
        pill.dark
#else
        pill.light
#endif
    }

    /// How many rows show a decision-request dot of the light or dark `color`, or any color. Rows are
    /// told apart by where they are, as a row's dot can also be read within the row's own label.
    private func decisionDots(_ color: String?) -> Int {
        var format = "label CONTAINS 'Decision request'"
        if let color { format += " AND value CONTAINS '\(color)'" }
        let dots = app.descendants(matching: .any).matching(NSPredicate(format: format))
        let heights = dots.allElementsBoundByIndex.filter(\.exists).map(\.frame.midY).sorted()
        return zip(heights, heights.dropFirst()).filter { $1 - $0 > 20 }.count + (heights.isEmpty ? 0 : 1)
    }

    /// The number beside the Replies heading, or zero when there is no Replies section.
    private var repliesCount: Int? {
        guard let heading = sectionHeading("Replies") else { return 0 }
        let digits = heading.label.filter(\.isNumber)
        if !digits.isEmpty { return Int(digits) }
        return app.staticTexts.allElementsBoundByIndex.first {
            abs($0.frame.midY - heading.frame.midY) < 12 && Int($0.label) != nil
        }.flatMap { Int($0.label) }
    }

    /// Whether a row naming `name` stands between the Replies heading and the next section's.
    private func isInReplies(_ name: String) -> Bool {
        guard let top = sectionHeading("Replies")?.frame.maxY else { return false }
        let bottom = ["Recent", "Web Pages", "Agents"].compactMap { sectionHeading($0)?.frame.minY }.filter { $0 > top }.min()
            ?? .greatestFiniteMagnitude
        return app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", name))
            .allElementsBoundByIndex.contains { $0.exists && $0.frame.midY > top && $0.frame.midY < bottom }
    }

    private func sectionHeading(_ title: String) -> XCUIElement? {
        let heading = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", title, title + ",")).firstMatch
        return heading.exists ? heading : nil
    }

    private func waitFor(_ seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        } while Date() < deadline
        return condition()
    }

    private func start(
        agentNames: [String] = [UITestChat.agentName], changes: ChangeFeed? = nil,
        _ change: (inout [String: PageServer.Route]) -> Void
    ) async throws -> PageServer {
        var routes = UITestChat.chatServerRoutes(agentNames: agentNames)
        change(&routes)
        return try await PageServer.start(pages: ["/": UITestChat.page], routes: routes, changes: changes)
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

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}
