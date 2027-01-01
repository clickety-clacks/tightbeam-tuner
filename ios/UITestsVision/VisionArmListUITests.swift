import XCTest
import simd

/// Enters Immersive with twelve chats floating and raises a hand, palm to the face, which the app
/// does when launched for this test since the simulator tracks no hands. The app reports how faint
/// it has drawn everything: while the arm list is up the rest of the space is as faint as a fist
/// makes it and nothing else happens, the list itself stays opaque, and going straight from the list
/// to a fist or back never brings the rest back in between. To see the list, its border and the
/// fade, record the simulator with `xcrun simctl io <device> recordVideo` while this test runs; a UI
/// test's own screenshots are blank on visionOS.
@MainActor
final class VisionArmListUITests: ImmersiveControlsTestCase {
    private var server: PageServer!
    private let reports = Reports()

    private static let agents = [
        "Release deliverator", "Executive", "Indicator worker", "Browser windows", "Titles and search", "Sound designer",
        "Turntable physics", "Flame halo", "Docs and README", "Independent reviewer", "Keyboard shortcuts",
    ]

    override func setUp() async throws {
        continueAfterFailure = true
        let reports = reports
        let controls = controls
        server = try await PageServer.start(pages: ["/chat": UITestChat.page], routes: [
            "/controls": { PageServer.Response(body: controls.answer($0.query["state"] ?? "")) },
            "/list": { request in
                reports.add(request.query["state"] ?? "")
                return PageServer.Response(body: "")
            },
        ])
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testEverythingElseIsFaintWhileTheListIsUp() throws {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchEnvironment["TUNER_UITEST_ARM_LIST"] = server.url("/list").absoluteString
        app.launchEnvironment["TUNER_UITEST_ARM_LIST_START_QUERY"] = "quartz"
        app.launchArguments += UITestChat.seededDefaults(
            extraAgentNames: Self.agents,
            agentDetails: (0...Self.agents.count).map { _ in ["harness": "claude", "model": "opus", "effort": "high"] }
        )
        let recents = (2...12).map { "<string>s_uitest\($0)</string>" }.joined()
        app.launchArguments += [
            "-recentAgents.v1", "<?xml version=\"1.0\"?><plist version=\"1.0\"><array>\(recents)</array></plist>",
            "-immersiveChatLayout.v1", "{}", "-immersiveBrowserLayout.v1", "{}",
        ]
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 20))
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20), "The window did not give way to Immersive")

        let search = "Search agents or URL"
        try press("Open Agent Search")
        wait("search to take the keyboard after circle activation") { $0.keyboard == search }
        let activationDeadline = Date().addingTimeInterval(10)
        while !reports.all.contains(where: { $0.step == "before" && $0.grabBar == 1 && $0.grabBarHasCollider }),
              Date() < activationDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertTrue(reports.all.contains { $0.step == "before" && $0.grabBar == 1 && $0.grabBarHasCollider },
                      "Circle activation did not reveal and enable the handle before the gestures")
        typeFirst("q", "Search field before the grab") { self.controls.report?.fields[search] == "q" }
        // Set the exact fixture query after proving that the field receives real keys.
        try perform(controls.next(paste: "quartz"), "The focused search did not accept the fixture query")
        wait("the query before the fist grab") { $0.fields[search] == "quartz" }

        let end = Date().addingTimeInterval(90)
        while !reports.all.contains(where: { $0.step == "after" && $0.held > 3 }), Date() < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        /// What was drawn in `step` once everything had come to rest.
        func settled(_ step: String) -> [ArmListReport] {
            let seen = reports.all.filter { $0.step == step && $0.held > 2 }
            XCTAssertFalse(seen.isEmpty, "No reports: \(step)")
            return seen
        }

        XCTAssertEqual(controls.report?.fields[search], "quartz")
        XCTAssertEqual(controls.report?.keyboard, search)

        let idle = try XCTUnwrap(reports.all.first { $0.step == "before" && $0.isFirstFrameOfStep })
        XCTAssertEqual(idle.grabBar, 0, "The idle handle should be invisible")
        XCTAssertFalse(idle.grabBarHasCollider, "The idle handle should have no drag target")
        for step in ["before", "lowered", "dismissed halfway in", "after"] {
            for report in settled(step) {
                XCTAssertFalse(report.isListShown, step)
                XCTAssertEqual(report.windows, [1, 1], step)
                XCTAssertEqual(report.searchField, 1, step)
                XCTAssertEqual(report.searchInput, 1, step)
                if step != "before" {
                    XCTAssertEqual(report.grabBar, 1, step)
                    XCTAssertTrue(report.grabBarHasCollider, step)
                }
                XCTAssertGreaterThan(report.indicators, 0.99, step)
            }
        }
        // A curl dismisses the list, but the same hand moves and turns while the rows fly back.
        let raised = try XCTUnwrap(settled("raised").last)
        let lowered = reports.all.filter { $0.step == "lowered" }.sorted { $0.held < $1.held }
        let moving = try XCTUnwrap(lowered.last { $0.held < 0.5 && $0.isListEnabled && !$0.isListShown })
        XCTAssertGreaterThan(simd_distance(moving.listPosition, raised.listPosition), 0.07, "The fading list froze in place")
        XCTAssertGreaterThan(simd_distance(moving.listUp, raised.listUp), 0.2, "The fading list stopped turning")

        // The sample is lost halfway through the usual roughly one-second fly-back.
        let untracked = lowered.filter { $0.held > 0.55 && $0.held < 0.95 }
        let firstUntracked = try XCTUnwrap(untracked.first)
        XCTAssertGreaterThan(untracked.count, 1)
        for report in untracked {
            XCTAssertTrue(report.isListEnabled)
            XCTAssertLessThan(simd_distance(report.listPosition, firstUntracked.listPosition), 0.001)
            XCTAssertLessThan(simd_distance(report.listUp, firstUntracked.listUp), 0.001)
        }
        let hidden = try XCTUnwrap(lowered.first { $0.flyBackRemaining == nil })
        XCTAssertGreaterThan(hidden.held, 0.95)
        XCTAssertLessThan(hidden.held, 1.25)
        let samples = reports.all
        let attachmentID = try XCTUnwrap(raised.attachmentID)
        XCTAssertTrue(samples.allSatisfy { $0.attachmentID == attachmentID && $0.isListEnabled && $0.isAttachmentActive })
        for step in ["raised", "raised again", "straight to the list"] {
            let start = try XCTUnwrap(samples.first { $0.step == step && $0.isFirstFrameOfStep }, step)
            XCTAssertLessThan(simd_distance(start.listPosition, try XCTUnwrap(start.targetPosition)), 0.001, step)
        }
        let reopened = try XCTUnwrap(samples.first { $0.step == "raised halfway out" && $0.isFirstFrameOfStep })
        XCTAssertGreaterThan(simd_distance(reopened.listPosition, try XCTUnwrap(reopened.targetPosition)), 0.02)
        print("Recents attachment stayed active across \(samples.count) samples. Fly-back completed at \(hidden.held) s.")

        for step in ["raised", "raised again", "raised halfway out", "straight to the list"] {
            for report in settled(step) {
                XCTAssertTrue(report.isListShown, step)
                for opacity in report.windows + [report.searchField, report.indicators] {
                    XCTAssertEqual(opacity, 0.25, accuracy: 0.001, step)
                }
                XCTAssertEqual(report.searchInput, 0, step)
                XCTAssertEqual(report.grabBar, 0, step)
                XCTAssertFalse(report.grabBarHasCollider, step)
                XCTAssertFalse(report.isGathering, step)
                XCTAssertFalse(report.isRingDrawn, step)
                XCTAssertEqual(report.badges, 0, step)
            }
        }
        for report in settled("straight to a fist") {
            XCTAssertTrue(report.isGathering)
            XCTAssertEqual(report.searchInput, 0)
            XCTAssertEqual(report.grabBar, 0)
            XCTAssertFalse(report.grabBarHasCollider)
            XCTAssertTrue(report.isRingDrawn)
            XCTAssertGreaterThan(report.badges, 0)
            XCTAssertEqual(report.indicators, 1, accuracy: 0.01)
        }
        for report in settled("two fists") {
            XCTAssertTrue(report.isTurntableGrabbed)
            XCTAssertFalse(report.isGathering)
            XCTAssertEqual(report.searchInput, 0)
            XCTAssertEqual(report.grabBar, 0)
            XCTAssertFalse(report.grabBarHasCollider)
            XCTAssertEqual(report.searchField, 1)
            XCTAssertEqual(report.windows, [1, 1])
        }
        for step in ["raised", "lowered", "after"] {
            XCTAssertTrue(reports.all.contains {
                $0.step == step && $0.searchInput > 0 && $0.searchInput < $0.searchField
            }, "No in-between search opacity during \(step)")
        }
        for report in reports.all where ["straight to a fist", "opening", "straight to the list"].contains(report.step) {
            XCTAssertEqual(report.windows[1], 0.25, accuracy: 0.001, "\(report.step), after \(report.held) s")
            XCTAssertEqual(report.searchField, 0.25, accuracy: 0.001, "\(report.step), after \(report.held) s")
        }
        for report in samples where ["straight to a fist", "opening", "straight to the list", "two fists", "lowered briefly", "raised halfway out"].contains(report.step) {
            XCTAssertEqual(report.searchInput, 0, report.step)
            XCTAssertEqual(report.grabBar, 0, report.step)
            XCTAssertFalse(report.grabBarHasCollider, report.step)
        }
        XCTAssertEqual(Set(reports.all.map(\.list)), [1], "The list itself stays opaque")
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testRecentRowOnlyOpensAChatWhenTheListIsShown() throws {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_ARM_LIST"] = server.url("/list").absoluteString
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchArguments += UITestChat.seededDefaults()
        app.launchArguments += [
            "-recentAgents.v1", "<?xml version=\"1.0\"?><plist version=\"1.0\"><array><string>s_uitest</string></array></plist>",
            "-immersiveChatLayout.v1", "{}", "-immersiveBrowserLayout.v1", "{}",
        ]
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 20))
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20))
        let row = "Recents: \(UITestChat.agentName)"

        // This invokes the same row callback as the button. Immersive buttons are not
        // available as native simulator targets, so the test cannot prove gaze hit testing.
        let hidden = Date().addingTimeInterval(30)
        while !reports.all.contains(where: { $0.step == "lowered" && $0.held > 1.2 }), Date() < hidden {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        let sample = try XCTUnwrap(reports.all.last)
        XCTAssertEqual(sample.step, "lowered")
        XCTAssertNil(sample.flyBackRemaining)
        XCTAssertFalse(sample.isListShown)
        try press(row)
        XCTAssertTrue(try XCTUnwrap(controls.report).windowsOpen.isEmpty)

        let shown = Date().addingTimeInterval(15)
        while !reports.all.contains(where: { $0.step == "raised again" && $0.isListShown }), Date() < shown {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertTrue(try XCTUnwrap(reports.all.last).isListShown)
        try press(row)
        wait("the Recents chat to open") { $0.windowsOpen["s_uitest"] != nil }
    }
}

/// What the app says it has drawn; see `UITestArmList.Report`.
private struct ArmListReport: Decodable {
    var step: String
    var held: Float
    var isFirstFrameOfStep: Bool
    var windows: [Float]
    var searchField: Float
    var searchInput: Float
    var grabBar: Float
    var grabBarHasCollider: Bool
    var isTurntableGrabbed: Bool
    var indicators: Float
    var list: Float
    var isListShown: Bool
    var isListEnabled: Bool
    var attachmentID: String?
    var isAttachmentActive: Bool
    var flyBackRemaining: Float?
    var targetPosition: SIMD3<Float>?
    var listPosition: SIMD3<Float>
    var listUp: SIMD3<Float>
    var isGathering: Bool
    var isRingDrawn: Bool
    var badges: Int
}

private final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var reports: [ArmListReport] = []

    var all: [ArmListReport] { lock.withLock { reports } }

    func add(_ state: String) {
        guard let report = try? JSONDecoder().decode(ArmListReport.self, from: Data(state.utf8)) else { return }
        lock.withLock {
            if ["raised", "straight to a fist", "two fists", "after"].contains(report.step),
               report.held > 2, !reports.contains(where: { $0.step == report.step && $0.held > 2 }) {
                print("FIST_FADE_SHOT \(report.step) input=\(report.searchInput) hud=\(report.searchField) windows=\(report.windows)")
            }
            reports.append(report)
        }
    }
}


/// The right arm's list shows Replies above Recent, as the window's sidebar does: a chat with an
/// unread reply, one waiting for its reply, and one with a decision-request pill, whose dot is the
/// pill's color, until the request is resolved. Recenter stays above the list's border however
/// many sections it has, and the left arm's scenes list gets none of it. The app says what the list
/// holds and where it is drawn (`UITestControls`), as Immersive views are not exposed to UI tests.
@MainActor
final class VisionArmRepliesUITests: ImmersiveControlsTestCase {
    private static let replyingAgent = "Replying Test Agent"
    private static let decisionAgent = "Decision Test Agent"
    private static let amber = UITestDecisionPills.Pill(token: "amber", light: "#B7791F", dark: "#F6C35B")

    private var server: PageServer!
    private let pills = UITestDecisionPills()
    private let changes = ChangeFeed()

    /// Stands in for Chat, and says a message it is sent is accepted and delivered, so Tuner waits
    /// for the agent's reply.
    private static let page = UITestChat.page.replacingOccurrences(of: "if (command.type !== 'send') return;", with: """
        if (command.type !== 'send') return;
          for (const event of ['accepted', 'delivered'])
            host.onEvent({ version: 1, lifetimeId: 'uitest', sessionKey: 's_uitest', event,
                           correlationId: command.correlationId, attempt: 1 });
        """)

    override func setUp() async throws {
        continueAfterFailure = false
        let controls = controls
        let chat = UITestChat.chatServerRoutes(agentNames: [UITestChat.agentName, Self.replyingAgent, Self.decisionAgent])
            .merging(pills.routes) { _, pill in pill }
        server = try await PageServer.start(pages: ["/chat": Self.page], routes: chat.merging([
            "/controls": { PageServer.Response(body: controls.answer($0.query["state"] ?? "")) },
        ]) { _, test in test }, changes: changes)
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    private func launch(recents: [String]) {
        app?.terminate()
        controls.startOver()
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchArguments += UITestChat.seededDefaults(
            chatServer: server.url("").absoluteString, extraAgentNames: [Self.replyingAgent, Self.decisionAgent]
        )
        let recent = recents.map { "<string>\($0)</string>" }.joined()
        app.launchArguments += [
            "-recentAgents.v1", "<?xml version=\"1.0\"?><plist version=\"1.0\"><array>\(recent)</array></plist>",
            "-immersiveChatLayout.v1", "{}", "-immersiveBrowserLayout.v1", "{}",
            // Replies starts from nothing an earlier test read.
            "-repliedLocalReadMarkers", "{}", "-repliedStateSnapshot.v1", "",
        ]
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 30))
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20))
    }

    private func raiseRightArm(_ what: String) throws {
        try perform(controls.next(arm: "right"), "raise the right arm: \(what)")
        wait("Recenter by the right arm: \(what)") { $0.buttons.contains("Recenter Agent Bar") }
    }

    /// Recenter is above the list's border, clear of it and centered on it.
    private func checkRecenterAboveTheBorder(_ what: String) {
        wait("Recenter above the border: \(what)") { report in
            guard let border = report.armListFrames?["border"], let recenter = report.armListFrames?["recenter"],
                  border.count == 4, recenter.count == 4 else { return false }
            return recenter[3] <= border[1] + 1 && abs((recenter[0] + recenter[2]) - (border[0] + border[2])) / 2 < 2
        }
    }

    private func rows(_ what: String, _ isMet: @escaping ([String]) -> Bool) {
        wait("the arm list: \(what)", timeout: 30) { isMet($0.armList ?? []) }
    }

    private func decisionRow(_ rows: [String]) -> String? {
        let drawn = [Self.amber.light, Self.amber.dark].map { "Replies: \(Self.decisionAgent) [decision \($0)]" }
        let matching = rows.filter { $0.hasPrefix("Replies: \(Self.decisionAgent)") }
        return matching.count == 1 && drawn.contains(matching[0]) ? matching[0] : nil
    }

    func testRepliesAboveRecentByTheRightArm() throws {
        // With neither Replies nor Recent, the list says so and Recenter is above its border.
        launch(recents: [])
        try raiseRightArm("nothing to list")
        rows("nothing to list") { $0 == ["No recent agents"] }
        checkRecenterAboveTheBorder("nothing to list")

        // With Recent alone, no Replies heading, and Recenter above the border.
        let earlier = changes.subscriptions
        launch(recents: ["s_uitest"])
        try raiseRightArm("Recent alone")
        rows("Recent alone") { $0 == ["Recent", "Recents: \(UITestChat.agentName)"] }
        checkRecenterAboveTheBorder("Recent alone")

        // An unread reply and a decision request put their chats in Replies, above Recent; the
        // request's dot is the pill's color.
        wait("Tuner following Chat's changes") { _ in self.changes.subscriptions > earlier && self.changes.hasSubscriber }
        pills.show(Self.amber, for: "s_uitest3")
        changes.push("decision_request.changed", refs: ["sessionKey": "s_uitest3"])
        changes.push("message.created",
                     payload: ["seq": 7, "sessionKey": "s_uitest2", "role": "assistant", "turnIncludesHuman": true],
                     refs: ["sessionKey": "s_uitest2"])
        let replied = "Replies: \(Self.replyingAgent) [reply]"
        rows("Replies above Recent") { rows in
            guard rows.first == "Replies", let recent = rows.firstIndex(of: "Recent"),
                  let reply = rows.firstIndex(of: replied),
                  let decision = self.decisionRow(rows).flatMap(rows.firstIndex(of:)) else { return false }
            return reply < recent && decision < recent && rows[recent...] == ["Recent", "Recents: \(UITestChat.agentName)"]
        }
        checkRecenterAboveTheBorder("Replies and Recent")

        // The left arm's scenes list has neither Replies nor Recenter.
        try perform(controls.next(arm: "left"), "switch to the raised left arm")
        wait("the scenes list by the left arm") { report in
            !report.buttons.contains { $0.hasPrefix("Replies: ") || $0.hasPrefix("Recents: ") }
                && !report.buttons.contains("Recenter Agent Bar")
        }

        // A message sent to the Recent chat puts it in Replies, waiting for its reply.
        try perform(controls.next(arm: ""), "lower both arms")
        try raiseRightArm("before opening the Recent chat")
        try press("Recents: \(UITestChat.agentName)")
        wait("the Recent chat to open") { $0.windowsOpen["s_uitest"] != nil }
        try perform(controls.next(arm: ""), "lower both arms to type")
        try typeIn("Message", "")
        typeFirst("h", "Message") { self.controls.report?.fields["Message"]?.lowercased() == "h" }
        type("ello")
        wait("the message typed") { $0.fields["Message"]?.lowercased() == "hello" }
        app.typeKey(XCUIKeyboardKey(rawValue: "\n"), modifierFlags: [])
        try raiseRightArm("waiting for a reply")
        rows("the Recent chat waiting in Replies") { rows in
            guard let recent = rows.firstIndex(of: "Recent"),
                  let waiting = rows.firstIndex(of: "Replies: \(UITestChat.agentName) [waiting]") else { return false }
            return waiting < recent
        }

        // Resolved, the request leaves Replies; the unread reply stays.
        pills.resolveAll()
        changes.push("decision_request.changed", refs: ["sessionKey": "s_uitest3"])
        rows("the resolved request gone from Replies") { rows in
            rows.first == "Replies" && rows.contains(replied)
                && !rows.contains { $0.hasPrefix("Replies: \(Self.decisionAgent)") }
        }
        checkRecenterAboveTheBorder("after the request is resolved")
    }
}
