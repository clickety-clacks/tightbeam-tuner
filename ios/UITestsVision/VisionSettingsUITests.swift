import XCTest

/// Settings on Vision Pro: one Settings, over the window outside the Immersive Space and floating
/// in front among the chats inside it, opened there from the menu beside the search field. Typing
/// reaches Settings and, once it closes, the chat that had the keyboard, on a second visit too.
///
/// The Immersive Space's panels are not exposed to UI tests, so the app runs their controls' actions
/// by name as this test's server tells it (`UITestControls`); the keys typed are real. The simulator
/// drops the Command key, so Command-comma is for the headset. To see the panels, record the
/// simulator with `xcrun simctl io <device> recordVideo` while this test runs.
@MainActor
final class VisionSettingsUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!
    private let controls = Controls()

    private final class Controls: @unchecked Sendable {
        struct Step: Codable {
            var number = 0
            var press: String?
            var type: String?
        }

        struct Report: Codable {
            var done: Int
            var found: Bool
            var windowsOpen: [String: [Float]]
            var buttons: [String]
            var keyboard: String?
            var fields: [String: String]
        }

        private let lock = NSLock()
        private var step = Step()
        private var latest: Report?

        var report: Report? { lock.withLock { latest } }

        func next(press: String? = nil, type: String? = nil) -> Int {
            lock.withLock {
                step = Step(number: step.number + 1, press: press, type: type)
                return step.number
            }
        }

        /// Forgets the last visit's report, and leaves the next visit nothing to do yet.
        func startOver() {
            lock.withLock {
                step = Step(number: step.number + 1)
                latest = nil
            }
        }

        func answer(_ state: String) -> String {
            lock.withLock {
                latest = try? JSONDecoder().decode(Report.self, from: Data(state.utf8))
                return String(decoding: (try? JSONEncoder().encode(step)) ?? Data(), as: UTF8.self)
            }
        }
    }

    private static let settings = "settings"
    private static let message = "Message"
    private static let host = "SSH host"
    private static let search = "Search agents or URL"
    /// Typed in the search field, this leaves Immersive.
    private static let leaving = "leave"

    override func setUp() async throws {
        continueAfterFailure = false
        let controls = controls
        server = try await PageServer.start(pages: ["/chat": UITestChat.page], routes: [
            "/controls": { PageServer.Response(body: controls.answer($0.query["state"] ?? "")) },
        ])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_IMMERSIVE_TYPING"] = Self.leaving
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchArguments += UITestChat.seededDefaults()
        app.launchArguments += ["-immersiveChatLayout.v1", "{}", "-immersiveBrowserLayout.v1", "{}"]
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testSettingsOpensInFrontInImmersiveAndGivesTheKeyboardBack() throws {
        app.launch()
        let agent = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch
        XCTAssertTrue(agent.waitForExistence(timeout: 30))
        agent.tap()

        // The same Settings outside.
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["Sound"].waitForExistence(timeout: 10))
        app.buttons["Cancel"].tap()

        for visit in 1...2 {
            let immersive = app.buttons["Immersive"]
            XCTAssertTrue(immersive.waitForExistence(timeout: 20))
            immersive.tap()
            XCTAssertTrue(immersive.waitForNonExistence(timeout: 20), "The window did not give way to Immersive")

            // The window outside can take a moment to go, and has the same chat's message field.
            wait("the chat to open in Immersive") { !$0.windowsOpen.isEmpty }
            sleep(3)
            try typeIn(Self.message, "a", ifFirst: visit == 1)
            // On a new visit the field starts with its cursor before the text the last one left.
            let before = "a" + String(repeating: "ab", count: visit - 1)
            wait("typing to reach the chat on visit \(visit)") { $0.fields[Self.message]?.lowercased() == before }
            try press("Menu")
            wait("the menu") { $0.buttons.contains("Exit Immersive") && $0.buttons.contains("Settings…") }
            sleep(2) // For captures.
            try press("Settings…")
            wait("Settings to open in front, facing the user") { report in
                guard let place = report.windowsOpen[Self.settings] else { return false }
                // Straight ahead at the distance every new window opens at, its face to the head.
                return abs(place[0]) < 0.05 && abs(place[2] + 1.55) < 0.1 && place[5] > 0.95
            }
            wait("the menu to close") { !$0.buttons.contains("Exit Immersive") }
            sleep(3) // For captures.

            try typeIn(Self.host, "x")
            wait("the key to arrive in Settings") { $0.fields[Self.host]?.contains("x") == true }
            try press("Close Settings")
            wait("Settings to close and the chat to have the keyboard again") {
                $0.windowsOpen[Self.settings] == nil && !$0.windowsOpen.isEmpty && $0.keyboard == Self.message
            }
            type("b")
            let typed = String(repeating: "ab", count: visit)
            wait("typing to reach the chat after Settings closed") { $0.fields[Self.message]?.lowercased() == typed }

            if visit == 1 {
                // Typing is how this visit ends: in the simulator, after one that ends with a
                // button, with or without Settings opened in it, keys reach no field on the next.
                try typeIn(Self.search, Self.leaving + "\n")
                XCTAssertTrue(immersive.waitForExistence(timeout: 20), "Typing did not leave Immersive")
                controls.startOver()
                continue
            }
            try press("Menu")
            wait("the menu") { $0.buttons.contains("Exit Immersive") }
            // Nothing is left in Immersive to say it was done; the window coming back does.
            _ = controls.next(press: "Exit Immersive")
            XCTAssertTrue(immersive.waitForExistence(timeout: 20), "Exit Immersive did not leave")
        }
    }

    private func type(_ text: String) {
        for key in text { app.typeKey(XCUIKeyboardKey(rawValue: String(key)), modifierFlags: []) }
    }

    private func typeIn(_ field: String, _ text: String, ifFirst: Bool = false) throws {
        // A window that has just opened may not have made its fields yet.
        for _ in 0..<10 where controls.report?.keyboard != field {
            let number = controls.next(type: field)
            wait("step \(number)") { $0.done == number }
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        wait("\(field) to have the keyboard") { $0.keyboard == field }
        // The first key typed into an Immersive field after a launch can be lost, in any app.
        if ifFirst { app.typeKey(.delete, modifierFlags: []) }
        type(text)
    }

    private func press(_ label: String) throws {
        wait("the button \(label)") { $0.buttons.contains(label) }
        try perform(controls.next(press: label), "\(label) could not be pressed")
    }

    private func perform(_ number: Int, _ message: String) throws {
        wait("step \(number)") { $0.done == number }
        XCTAssertTrue(try XCTUnwrap(controls.report).found, message)
    }

    private func wait(_ what: String, timeout: TimeInterval = 20, until isMet: (Controls.Report) -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if let report = controls.report, isMet(report) { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTFail("Waited for \(what): \(String(describing: controls.report))")
    }
}
