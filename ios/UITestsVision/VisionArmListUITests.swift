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
