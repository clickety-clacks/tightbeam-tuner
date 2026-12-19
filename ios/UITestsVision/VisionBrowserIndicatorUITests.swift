import XCTest

/// Enters Immersive with two browser windows and four chats floating, first with no fist and then
/// holding one low in front of the head with the arm pointing several ways and then off to the
/// left, which the app does when launched for this test since the simulator tracks no hands. The space's panels are not exposed to UI
/// tests, so during the gather the app measures what it has drawn and reports it: every name badge
/// must be clear of the flags round the fist, the fist, the windows and the other badges, and one nothing is in
/// front of must be where it belongs. To see it, with the browser windows' tabs beside the chats' flags, capture
/// the simulator with `xcrun simctl io <device> screenshot` while this test runs; a UI test's
/// own screenshots are blank on visionOS.
@MainActor
final class VisionBrowserIndicatorUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!
    private let requests = Requests()
    private let closedPages = ClosedPages()

    private static let agents = ["Tabs Second Agent", "Tabs Third Agent", "Tabs Fourth Agent"]

    override func setUp() async throws {
        continueAfterFailure = false
        let icon = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).pngData { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            UIColor.white.setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 16, y: 16, width: 32, height: 32))
        }
        let requests = requests
        let closedPages = closedPages
        server = try await PageServer.start(pages: [
            "/chat": UITestChat.page,
            "/site": """
                <!doctype html><html><head><title>Site With Icon</title>\(UITestChat.style)
                <link rel="icon" sizes="64x64" href="/icon.png"></head><body><h1>Site with an icon</h1></body></html>
                """,
            "/front": "<!doctype html><html><head><title>Front Page</title>\(UITestChat.style)</head><body><h1>In front</h1></body></html>",
            // Keeps loading for as long as the test looks.
            "/loading": """
                <!doctype html><html><head><title>Loading Site</title>\(UITestChat.style)</head>
                <body><h1>Still loading</h1><img src="/never.png"></body></html>
                """,
        ], routes: [
            "/icon.png": { _ in requests.addIcon(); return PageServer.Response(png: icon) },
            "/gather": { request in
                requests.addReport(request.query["state"] ?? "")
                return PageServer.Response(body: "")
            },
            "/closed": { request in
                closedPages.report = request.query
                return PageServer.Response(body: "")
            },
            "/never.png": { _ in PageServer.Response(body: "", delay: 600) },
        ])
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testBrowserWindowsBesideChatsInImmersiveAtRest() throws {
        try openImmersive()
        // Time for the windows to be arranged, for captures.
        sleep(12)
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testBadgesStayClearOfTheRingWithAChatInFront() throws {
        try openImmersive(holding: Self.poses)
        try checkBadges(front: "Tabs Fourth Agent")
    }

    func testBadgesStayClearOfTheRingWithABrowserWindowInFront() throws {
        try openImmersive(holding: Self.poses, browserInFront: true)
        try checkBadges(front: "127.0.0.1")
    }

    /// The palm's place from the eye in meters and the way the forearm points: low in front of the
    /// middle window, then in front of the one on the left.
    private static let poses = [
        ("ahead", "0.06,-0.12,-0.42,0,0,-1"),
        ("across the body", "0.06,-0.12,-0.42,-1,0,-0.3"),
        ("across the body and up", "0.06,-0.12,-0.42,-1,1,-0.2"),
        ("upright", "0.06,-0.12,-0.42,0,1,0"),
        ("upright on the left", "-0.24,-0.1,-0.42,0,1,0"),
    ]

    private func checkBadges(front: String) throws {
        // Each pose is held for 10 seconds; by 6 everything is at rest.
        for (pose, (name, _)) in Self.poses.enumerated() {
            XCTAssertTrue(
                waitFor(timeout: 60) { requests.reports.filter { $0.pose == pose && $0.held > 6 }.count >= 3 },
                "No reports with the arm \(name): \(String(describing: requests.reports.last))"
            )
            for report in requests.reports where report.pose == pose && report.held > 6 {
                XCTAssertEqual(report.badges.count, 3, "\(name): \(report)")
                XCTAssertGreaterThanOrEqual(report.flags, 3, "\(name): \(report)")
                // The line may cross a badge whose window has no place clear of it.
                for badge in report.badges { XCTAssertLessThan(badge.covered, 0.0001, "\(name): \(badge) in \(report)") }
                for badge in report.badges where badge.wouldBe == 0 {
                    XCTAssertLessThan(badge.moved, 0.005, "\(name): \(badge) moved with nothing in its way in \(report)")
                }
                let moved = report.badges.filter { $0.moved > 0.005 }.map(\.name)
                if pose < Self.poses.count - 1 {
                    XCTAssertTrue(moved.contains(front), "\(name): the badge of the window behind the fist moves: \(report)")
                } else {
                    XCTAssertFalse(moved.isEmpty, "\(name): the badge on the left moves: \(report)")
                    XCTAssertFalse(moved.contains(front), "\(name): nothing is in front of it now: \(report)")
                }
            }
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// A closed page goes away though its tab has been shown, whether the tab had faded, as its
    /// window was brought in front, or was still showing. The app closes both pages itself, once
    /// it has drawn both tabs, since the space's panels are not exposed to UI tests, and reports how
    /// many web views are left. A closed page also comes off its panel before the panel goes, since
    /// one that is still loading would otherwise stop the app as it zooms to fit.
    func testClosedPagesGoAwayAfterTheirTabsHaveShown() throws {
        try openImmersive(closingPages: true)
        XCTAssertTrue(waitFor(timeout: 60) { closedPages.report != nil }, "The tabs did not show, or the pages were not closed")
        XCTAssertEqual(closedPages.report?["closed"], "2")
        XCTAssertEqual(closedPages.report?["left"], "0", "Closed pages are still there")
        XCTAssertEqual(closedPages.report?["adrift"], "0", "Pages stayed on panels that had left the space")
    }

    private func openImmersive(holding poses: [(String, String)] = [], browserInFront: Bool = false, closingPages: Bool = false) throws {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        if !poses.isEmpty {
            app.launchEnvironment["TUNER_UITEST_GATHER_ARM"] = poses.map(\.1).joined(separator: " ")
            app.launchEnvironment["TUNER_UITEST_GATHER_REPORT"] = server.url("/gather").absoluteString
        }
        if closingPages { app.launchEnvironment["TUNER_UITEST_CLOSE_PAGES"] = server.url("/closed").absoluteString }
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchEnvironment["TUNER_UITEST_FLOAT_PAGES"] =
            "http://localhost:\(server.port)/loading \(server.url("/site").absoluteString)"
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: Self.agents)
        // No window places left by an earlier test, so the same ones are in front every time.
        app.launchArguments += ["-immersiveChatLayout.v1", "{}", "-immersiveBrowserLayout.v1", "{}"]
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 20))
        if browserInFront {
            // The page shown in the window goes in front: its badge shows the site's name.
            let search = app.searchFields["Search agents or URL"]
            XCTAssertTrue(search.waitForExistence(timeout: 20))
            search.tap()
            search.typeText(server.url("/front").absoluteString + "\n")
            XCTAssertTrue(app.staticTexts["In front"].waitForExistence(timeout: 20))
        }
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20), "The window did not give way to Immersive")
        XCTAssertTrue(waitFor { requests.icons > 0 }, "The site's icon was not fetched")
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

/// What the app told the test during a gather.
private struct GatherReport: Decodable {
    struct Badge: Decodable {
        let name: String
        let covered: Float
        let crossed: Float
        let wouldBe: Float
        let moved: Float
    }

    let pose: Int
    let held: Float
    let flags: Int
    let badges: [Badge]
}

/// What the test's server was asked for. Its routes run on its own queue.
private final class Requests: @unchecked Sendable {
    private let lock = NSLock()
    private var iconRequests = 0
    private var gatherReports: [GatherReport] = []

    var icons: Int { lock.withLock { iconRequests } }
    var reports: [GatherReport] { lock.withLock { gatherReports } }

    func addIcon() { lock.withLock { iconRequests += 1 } }

    func addReport(_ state: String) {
        guard let report = try? JSONDecoder().decode(GatherReport.self, from: Data(state.utf8)) else { return }
        lock.withLock { gatherReports.append(report) }
    }
}

/// What the app said after closing its pages.
private final class ClosedPages: @unchecked Sendable {
    private let lock = NSLock()
    private var query: [String: String]?
    var report: [String: String]? {
        get { lock.withLock { query } }
        set { lock.withLock { query = newValue } }
    }
}
