import XCTest
import simd

/// Drags a chat and a web page from the middle of their content while a fist gathers the
/// indicators: the window moves with the hand and is fully visible, the gather stays up, a fist
/// opening mid-drag drops nothing, a pinch that does not move does nothing, and afterwards nothing
/// is left in front of the window to take its taps.
///
/// The simulator tracks no hands and a UI test's own taps do not reach the Immersive Space, so the
/// app stands in for both hands as this test's server tells it (`UITestGatherDrag`): the pinch
/// lands on the nearest thing to pinch on its line from the eye. That the system sends a real pinch
/// to that same thing is for the headset to show. To see the drag, record the simulator with
/// `xcrun simctl io <device> recordVideo` while this test runs.
@MainActor
final class VisionGatherDragUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!
    private let hands = Hands()

    override func setUp() async throws {
        continueAfterFailure = false
        let hands = hands
        server = try await PageServer.start(pages: ["/chat": Self.page, "/page": Self.page], routes: [
            "/event": { request in
                hands.pageSaw(request.query["what"] ?? "")
                return PageServer.Response(body: "")
            },
            "/hands": { request in PageServer.Response(body: hands.answer(request.query["state"] ?? "")) },
        ])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_GATHER_DRAG"] = server.url("/hands").absoluteString
        // Not where earlier tests left these agents' windows: they open around the user.
        app.launchArguments += ["-immersiveChatLayout.v1", "{}", "-immersiveBrowserLayout.v1", "{}"]
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testAChatIsDraggedFromItsMiddleDuringAGather() throws {
        app.launchArguments += UITestChat.seededDefaults()
        app.launch()
        let agent = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch
        XCTAssertTrue(agent.waitForExistence(timeout: 30))
        agent.tap()
        enterImmersive()
        try dragFromTheMiddle()
    }

    func testAWebPageIsDraggedFromItsMiddleDuringAGather() throws {
        app.launchEnvironment["TUNER_UITEST_FLOAT_PAGES"] = server.url("/page").absoluteString
        app.launchArguments += UITestChat.seededDefaults()
        app.launch()
        enterImmersive()
        try dragFromTheMiddle()
    }

    /// A window brought right up behind one of the gathered indicators leaves it its pinch.
    func testAnIndicatorJustInFrontOfAWindowKeepsItsPinch() throws {
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: (2...7).map { "Drag Agent \($0)" })
        app.launch()
        enterImmersive()
        hands.set { $0.fist = true }
        wait("the gather", for: 10) { $0.isGathering && $0.flags.count >= 2 }
        // The ring needs a moment to come to rest.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let report = try XCTUnwrap(hands.report)
        let eye = point(report.eye)
        let window = try XCTUnwrap(report.windows.first { $0.isCovered && !report.flags.map(\.name).contains($0.key) })
        let flag = try XCTUnwrap(report.flags.max { $0.position[0] < $1.position[0] })
        // Two centimeters behind the flag, as the eye sees it.
        let place = point(flag.position), target = place + simd_normalize(place - eye) * 0.02
        hands.set { $0.pinch = .init(window: window.key, at: [0, -0.15], moved: [0, 0, 0]) }
        wait("a pinch on the window", for: 5) { $0.pinched != nil }
        for _ in 0..<4 {
            let now = try XCTUnwrap(hands.report?.window(window.key))
            let left = target - point(now.position)
            hands.set { hands in
                let moved = hands.pinch?.moved ?? [0, 0, 0]
                hands.pinch?.moved = [moved[0] + left.x, moved[1] + left.y, moved[2] + left.z]
            }
            RunLoop.current.run(until: Date().addingTimeInterval(Double(simd_length(left)) / 0.4 + 1))
        }
        hands.set { $0.pinch = nil }
        wait("the window to be let go", for: 5) { $0.windows.allSatisfy { !$0.isDragged } }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let behind = try XCTUnwrap(hands.report?.flags.first { $0.name == flag.name }), next = try XCTUnwrap(behind.nextDistance)
        print("The window's surface is \(next - behind.distance) m behind the indicator")
        XCTAssertGreaterThan(next, behind.distance, "The window took the indicator's pinch")
        XCTAssertLessThan(next - behind.distance, 0.04, "The window is not close behind the indicator")
    }

    private func enterImmersive() {
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 30))
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 30), "The window did not give way to Immersive")
        wait("the floating windows", for: 30) { !$0.windows.isEmpty }
    }

    /// With one window open, straight ahead.
    private func dragFromTheMiddle() throws {
        wait("the page to load", for: 30) { _ in self.hands.events.contains { $0.hasPrefix("loaded") } }
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let key = try XCTUnwrap(hands.report?.windows.first?.key)
        let start = try position(of: key)
        XCTAssertEqual(hands.report?.windows.first?.isCovered, false, "Something is in front of the window before the gather")
        hands.clearEvents()

        // A pinch that does not move, or barely, does nothing.
        hands.set { $0.fist = true }
        wait("the gather", for: 10) { $0.isGathering && $0.windows[0].isCovered && $0.windows[0].opacity < 0.3 }
        for at in [[Float(0), 0], [0.02, -0.15]] {
            hands.set { $0.pinch = .init(window: key, at: at, moved: [0.005, 0, 0]) }
            wait("the pinch to land", for: 5) { $0.pinched != nil }
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            XCTAssertEqual(hands.report?.windows.first?.isDragged, false, "A pinch that did not move picked the window up")
            hands.set { $0.pinch = nil }
            wait("the pinch to end", for: 5) { $0.pinched == nil }
        }
        XCTAssertLessThan(simd_distance(try position(of: key), start), 0.001, "A pinch that did not move moved the window")

        // One that does takes the window along, fully visible, and the gather stays.
        hands.set { $0.pinch = .init(window: key, at: [0.02, -0.15], moved: [0.3, 0.1, 0]) }
        wait("the window to move", for: 10) { simd_distance(self.point($0.windows[0].position), start + [0.3, 0.1, 0]) < 0.05 }
        wait("the dragged window to be fully visible", for: 3) { $0.windows[0].isDragged && $0.windows[0].opacity > 0.99 }
        XCTAssertEqual(hands.report?.isGathering, true, "Dragging the window ended the gather")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let held = try position(of: key)

        // The fist opens first: the window stays in the pinching hand, where it is.
        hands.set { $0.fist = false }
        wait("the gather to end", for: 5) { !$0.isGathering }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(hands.report?.windows.first?.isDragged, true, "Opening the fist dropped the window")
        XCTAssertLessThan(simd_distance(try position(of: key), held), 0.001, "Opening the fist moved the window")
        hands.set { $0.pinch?.moved = [-0.2, 0.1, 0] }
        wait("the window to keep following the hand", for: 10) {
            $0.windows[0].isDragged && simd_distance(self.point($0.windows[0].position), held + [-0.5, 0, 0]) < 0.05
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let last = try position(of: key)
        hands.set { $0.pinch = nil }
        wait("the window to be put down", for: 5) { !$0.windows[0].isDragged && !$0.windows[0].isCovered }
        XCTAssertLessThan(simd_distance(try position(of: key), last), 0.001, "The window jumped as it was put down")

        // Its page saw none of it, and a pinch there now is the page's own.
        XCTAssertEqual(hands.events.filter { !$0.hasPrefix("loaded") }, [])
        hands.set { $0.pinch = .init(window: key, at: [0.02, -0.15], moved: [0.2, 0, 0]) }
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertNil(hands.report?.pinched ?? nil, "Something is left in front of the window after the gather")
        XCTAssertLessThan(simd_distance(try position(of: key), last), 0.001)
        XCTAssertEqual(app.state, .runningForeground)
    }

    private func position(of key: String) throws -> SIMD3<Float> {
        point(try XCTUnwrap(hands.report?.window(key)).position)
    }

    private func point(_ values: [Float]) -> SIMD3<Float> { SIMD3(values[0], values[1], values[2]) }

    private func wait(_ what: String, for timeout: TimeInterval, until done: (DragReport) -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if let report = hands.report, done(report) { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTFail("Waited \(Int(timeout)) s for \(what); last report: \(String(describing: hands.report))")
    }

    /// A page that is one long button, so a press anywhere on it counts, and tells the server of
    /// everything done to it.
    private static let page = """
        <!doctype html><html><head><title>Drag Page</title>\(UITestChat.style)
        <style>body { margin: 0; height: 4000px; } button { display: block; width: 100%; height: 4000px; font: 40px -apple-system; }</style>
        </head><body>
        <button>Pressing this counts</button>
        <script>
        function tell(what) { fetch('/event?what=' + encodeURIComponent(what)); }
        for (const name of ['pointerdown', 'touchstart', 'click', 'selectstart', 'focusin', 'input', 'scroll'])
          addEventListener(name, () => tell(name), true);
        tell('loaded');
        </script></body></html>
        """
}

/// What the app says each time it asks for the hands (`UITestGatherDrag.Report`).
private struct DragReport: Decodable {
    struct Window: Decodable {
        var key: String
        var position: [Float]
        var isDragged: Bool
        var opacity: Float
        var isCovered: Bool
    }

    struct Flag: Decodable {
        var name: String
        var position: [Float]
        var distance: Float
        var nextDistance: Float?
    }

    var eye: [Float]
    var isGathering: Bool
    var windows: [Window]
    var flags: [Flag]
    var pinched: String?

    func window(_ key: String) -> Window? { windows.first { $0.key == key } }
}

/// The hands the test holds, what the app last reported, and what the pages saw. The server's
/// routes run on its own queue.
private final class Hands: @unchecked Sendable {
    struct Held: Encodable {
        struct Pinch: Encodable {
            var window: String
            var at: [Float]
            var moved: [Float]
        }

        var fist = false
        var pinch: Pinch?
    }

    private let lock = NSLock()
    private var held = Held()
    private var last: DragReport?
    private var seen: [String] = []

    var report: DragReport? { lock.withLock { last } }
    var events: [String] { lock.withLock { seen } }

    func set(_ change: (inout Held) -> Void) { lock.withLock { change(&held) } }
    func pageSaw(_ event: String) { lock.withLock { seen.append(event) } }
    func clearEvents() { lock.withLock { seen = [] } }

    func answer(_ state: String) -> String {
        lock.withLock {
            if let report = try? JSONDecoder().decode(DragReport.self, from: Data(state.utf8)) { last = report }
            return (try? JSONEncoder().encode(held)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
    }
}
