import XCTest

/// The Immersive Space's layout in the running app: a page's window opens in front, popping in as
/// the window it covers moves aside; two fists turn the turntable; and the page is dragged over a
/// neighbour, which peeks out beside it, rests while the page does, moves on as it does, and springs
/// back when it leaves. The fists then raise and lower everything and flick it outward, and the page is dragged
/// over a neighbour again, far out. The Immersive Space's panels are not exposed to UI tests, so the
/// app plays the hands itself (`UITestLayoutScript`) and reports where it drew the neighbours. A UI
/// test's screenshots are blank on visionOS: to see the layout move, record the simulator with
/// `xcrun simctl io <device> recordVideo` while this test runs.
@MainActor
final class VisionLayoutUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!
    private let reported = XCTestExpectation(description: "The app reports what the neighbour did")
    private let report = Report()

    /// In meters.
    private final class Report: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: String] = [:]

        func set(_ new: [String: String]) { lock.withLock { values = new } }
        subscript(_ name: String) -> Double? { lock.withLock { values[name].flatMap(Double.init) } }
    }

    private static let agents = ["Layout Second Agent", "Layout Third Agent"]

    override func setUp() async throws {
        continueAfterFailure = false
        server = try await PageServer.start(
            pages: [
                "/chat": UITestChat.page,
                "/page": "<!doctype html><html><head><title>Opened Page</title>\(UITestChat.style)</head><body><h1>Opened page</h1></body></html>",
            ],
            routes: ["/layout-report": { [report, reported] request in
                report.set(request.query)
                reported.fulfill()
                return PageServer.Response(body: "")
            }]
        )
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testOpeningTurningAndDraggingInImmersive() async throws {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_LAYOUT_PAGE"] = server.url("/page").absoluteString
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: Self.agents)
        // Not where earlier tests left these agents' windows: they open around the user.
        app.launchArguments += ["-immersiveChatLayout.v1", "{}", "-immersiveBrowserLayout.v1", "{}"]
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 20))
        immersive.tap()

        // The script takes 41 seconds.
        await fulfillment(of: [reported], timeout: 120)
        for drag in ["near", "far"] {
            func value(_ name: String) throws -> Double { try XCTUnwrap(report["\(drag).\(name)"], "\(drag) \(name)") }
            let peeked = try value("peeked"), shown = try value("stripsShown"), movedOn = try value("movedOn")
            let movedAtRest = try value("movedAtRest"), homeMoved = try value("homeMoved"), left = try value("leftFromHome")
            print("The neighbour, \(drag): peeked \(peeked) m out, \(shown) strips in sight, moved \(movedAtRest) m at rest, \(movedOn) m as the page went on, ended \(left) m from home")
            XCTAssertGreaterThan(peeked, 0.05, "V1, V2: the covered neighbour did not peek out, \(drag)")
            XCTAssertGreaterThan(shown, 0.5, "V1: the covered neighbour is all but hidden, \(drag)")
            XCTAssertLessThan(movedAtRest, 0.005, "L2: the neighbour did not rest while the page did, \(drag)")
            XCTAssertGreaterThan(movedOn, 0.05, "V1, V2: the neighbour did not move on with the page, \(drag)")
            XCTAssertLessThan(homeMoved, 0.001, "V3: the neighbour's own place changed, \(drag)")
            XCTAssertLessThan(left, 0.001, "V3: the neighbour did not spring back home, \(drag)")
        }
        let hands = try XCTUnwrap(report["lift.hands"]), windows = try XCTUnwrap(report["lift.windows"])
        print("The fists went \(hands) m up and the windows \(windows) m")
        XCTAssertEqual(windows, hands * 4 / 3, accuracy: 0.005, "T2: the windows do not go a third farther up than the fists")
        XCTAssertEqual(app.state, .runningForeground)
    }
}
