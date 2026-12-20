import XCTest
import simd

/// The curve in the Immersive Space: each end of a tangent moves on its own and the curve follows,
/// its middle moves both, two hands move two points at once, tangents are added and removed, the
/// sliders' settings reach it, and it hides and shows from the menu and keeps its shape across
/// launches.
///
/// The simulator tracks no hands and a UI test's own taps do not reach the Immersive Space, so the
/// app stands in for the hands as this test's server tells it (`UITestCurve`), through the code that
/// moves the handles for a tracked hand. That the system sends a real pinch there is for the headset
/// to show. To see it, record the simulator with `xcrun simctl io <device> recordVideo` meanwhile.
@MainActor
final class VisionCurveUITests: ImmersiveControlsTestCase {
    private var server: PageServer!
    private let curve = CurveHands()

    override func setUp() async throws {
        continueAfterFailure = false
        let controls = controls, curve = curve
        server = try await PageServer.start(pages: ["/chat": UITestChat.page], routes: [
            "/controls": { PageServer.Response(body: controls.answer($0.query["state"] ?? "")) },
            "/curve": { PageServer.Response(body: curve.answer($0.query["state"] ?? "")) },
        ])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchEnvironment["TUNER_UITEST_CURVE"] = server.url("/curve").absoluteString
        app.launchArguments += UITestChat.seededDefaults()
        app.launchArguments += ["-immersiveChatLayout.v1", "{}", "-immersiveBrowserLayout.v1", "{}"]
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testTheCurveFollowsItsTangents() throws {
        try enterImmersive()
        let count = try report().tangents.count
        XCTAssertGreaterThanOrEqual(count, 3)

        // One point at a time, each way in space: only that point moves.
        for (part, moved) in [("b", SIMD3<Float>(0.08, 0, 0)), ("a", [0, 0.08, 0]), ("b", [0, 0, 0.1])] {
            let before = try tangent(1)
            try drag([(1, part, moved)]) {
                let now = try self.tangent(1)
                XCTAssertLessThan(simd_distance(now.a, before.a + (part == "a" ? moved : .zero)), 0.002)
                XCTAssertLessThan(simd_distance(now.b, before.b + (part == "b" ? moved : .zero)), 0.002)
            }
        }
        // The middle takes both.
        let whole = try tangent(1)
        try drag([(1, "middle", [0, 0.05, 0])]) {
            let now = try self.tangent(1)
            XCTAssertLessThan(simd_distance(now.a, whole.a + [0, 0.05, 0]), 0.002)
            XCTAssertLessThan(simd_distance(now.b, whole.b + [0, 0.05, 0]), 0.002)
        }
        // Two hands at once.
        let first = try tangent(0), last = try tangent(2)
        try drag([(0, "b", [0, 0.06, 0]), (2, "b", [0, -0.04, 0.05])]) {
            XCTAssertLessThan(simd_distance(try self.tangent(0).b, first.b + [0, 0.06, 0]), 0.002)
            XCTAssertLessThan(simd_distance(try self.tangent(2).b, last.b + [0, -0.04, 0.05]), 0.002)
        }

        try press("Add Tangent")
        waitForCurve("a tangent more") { $0.tangents.count == count + 1 }
        try expectConforming()
        sleep(1) // For captures.
        try press("Remove Tangent")
        waitForCurve("a tangent fewer") { $0.tangents.count == count }
        try expectConforming()

        // The settings the sliders change reach the curve while it is in sight.
        for (index, (key, values)) in [
            ("thickness", [0.001, 0.02, 0.005]), ("glow", [0, 1, 0.4]), ("softness", [0, 1, 0.2]),
        ].enumerated() {
            for value in values {
                curve.set("immersiveCurve.\(key)", to: value)
                waitForCurve("\(key) \(value)") { abs($0.style[index] - Float(value)) < 0.0001 }
                sleep(1) // For captures.
            }
        }

        try press("Menu")
        try press("Hide Curve")
        waitForCurve("the curve to hide") { !$0.isShown }
        sleep(1)
        try press("Menu")
        try press("Show Curve")
        waitForCurve("the curve to show") { $0.isShown }

        let kept = try report().tangents
        app.terminate()
        curve.startOver()
        controls.startOver()
        try enterImmersive()
        // Keep this visit still so the simulator video can show the restored lines after relaunch.
        let afterRelaunch = Date().addingTimeInterval(12)
        RunLoop.current.run(until: afterRelaunch)
        let restored = try report()
        XCTAssertTrue(restored.isShown)
        XCTAssertEqual(restored.tangents, kept, "The shape was not kept")
        XCTAssertEqual(restored.configuredLineCount, kept.count + 1, "Restored curve or tangent mesh is missing")
    }

    /// Moves the real sliders in Settings, outside the Immersive Space, where a test can reach them.
    func testTheSlidersInSettingsChangeTheCurve() throws {
        app.launch()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 60))
        settings.tap()
        // The curve's sliders are on the General tab; Settings opens on the tab used last.
        let general = settingsTab("General", in: app)
        XCTAssertTrue(general.waitForExistence(timeout: 10))
        general.tap()
        let settingsList = app.collectionViews
            .matching(NSPredicate(format: "identifier != 'Sidebar' AND label != 'Sidebar'"))
            .allElementsBoundByIndex.last
        let adjustments: [(String, CGFloat)] = [("Thickness", 0.95), ("Glow", 0.05), ("Softness", 0.95)]
        for (name, position) in adjustments {
            let slider = app.sliders[name]
            for _ in 0..<12 where !(slider.exists && slider.isHittable) {
                settingsList?.swipeUp(velocity: .slow)
            }
            XCTAssertTrue(slider.exists && slider.isHittable, "Could not reach the \(name) slider")
            let knob = slider.descendants(matching: .other).matching(identifier: "AXSliderKnob").firstMatch
            knob.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.2, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: position, dy: 0.5)))
        }
        app.buttons["Cancel"].tap()
        try enterImmersive(launching: false)
        let style = try report().style
        XCTAssertGreaterThan(style[0], 0.015)
        XCTAssertLessThan(style[1], 0.2)
        XCTAssertGreaterThan(style[2], 0.8)
    }

    private func enterImmersive(launching: Bool = true) throws {
        if launching { app.launch() }
        let agent = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch
        XCTAssertTrue(agent.waitForExistence(timeout: 60))
        agent.tap()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 30))
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 30), "The window did not give way to Immersive")
        waitForCurve("the curve to settle in the room") { $0.isShown && $0.settledPose != nil }
        let pose = try report()
        let placement = try XCTUnwrap(pose.placementPose)
        let settled = try XCTUnwrap(pose.settledPose)
        print("CURVE PLACED: \(placement)")
        print("CURVE AFTER TWO SECONDS: \(settled)")
        XCTAssertFalse(settled.handles.isEmpty)
        for handle in settled.handles {
            let forward = -handle[2]
            XCTAssertGreaterThan(forward, 0, "Curve handle is behind the eyes: \(handle)")
            XCTAssertLessThan(abs(handle[0]), forward, "Curve handle is outside the forward horizontal view: \(handle)")
            XCTAssertLessThan(abs(handle[1]), forward * tan(Float.pi / 6),
                              "Curve handle is outside the forward vertical view: \(handle)")
        }
    }

    /// Pinches each handle, moves it and lets go, checking that the curve still conforms.
    private func drag(_ hands: [(tangent: Int, part: String, moved: SIMD3<Float>)], then check: () throws -> Void) throws {
        curve.hold(hands.map { .init(tangent: $0.tangent, part: $0.part, moved: [$0.moved.x, $0.moved.y, $0.moved.z]) })
        waitForCurve("the pinch to land") { $0.held == hands.count }
        let distance = hands.map { simd_length($0.moved) }.max() ?? 0
        RunLoop.current.run(until: Date().addingTimeInterval(Double(distance) / 0.1 + 1.5))
        try check()
        try expectConforming()
        curve.hold([])
        waitForCurve("the hand to let go") { $0.held == 0 }
    }

    /// Each span runs from the middle of one tangent to the next's, with their points as its controls.
    private func expectConforming() throws {
        let report = try report()
        XCTAssertEqual(report.spans.count, max(report.tangents.count - 1, 0))
        for (index, span) in report.spans.enumerated() {
            let from = try tangent(index), to = try tangent(index + 1)
            let expected = [(from.a + from.b) / 2, from.b, to.a, (to.a + to.b) / 2]
            for (point, number) in zip(expected, 0...) {
                XCTAssertLessThan(simd_distance(Self.point(span, number), point), 0.0001)
            }
        }
    }

    private func report() throws -> CurveHands.Report { try XCTUnwrap(curve.report) }

    private func tangent(_ index: Int) throws -> (a: SIMD3<Float>, b: SIMD3<Float>) {
        let values = try report().tangents[index]
        return (Self.point(values, 0), Self.point(values, 1))
    }

    private static func point(_ values: [Float], _ index: Int) -> SIMD3<Float> {
        SIMD3(values[index * 3], values[index * 3 + 1], values[index * 3 + 2])
    }

    private func waitForCurve(_ what: String, until isMet: (CurveHands.Report) -> Bool) {
        let end = Date().addingTimeInterval(30)
        while Date() < end {
            if let report = curve.report, isMet(report) { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTFail("Waited for \(what): \(String(describing: curve.report))")
    }
}

/// The hands the test holds and what the app last reported (`UITestCurve`). The server's routes run
/// on its own queue.
private final class CurveHands: @unchecked Sendable {
    struct Orders: Encodable {
        struct Hand: Encodable {
            var tangent: Int
            var part: String
            var moved: [Float]
        }

        var hands: [Hand] = []
        var settings: [String: Double] = [:]
    }

    struct Report: Decodable {
        var isShown: Bool
        var tangents: [[Float]]
        var spans: [[Float]]
        var style: [Float]
        var held: Int
        var configuredLineCount: Int
        var placementPose: ViewPose?
        var settledPose: ViewPose?
    }

    struct ViewPose: Decodable {
        var headColumns: [[Float]]
        var curveWorldPosition: [Float]
        var handles: [[Float]]
    }

    private let lock = NSLock()
    private var orders = Orders()
    private var latest: Report?

    var report: Report? { lock.withLock { latest } }

    func hold(_ hands: [Orders.Hand]) { lock.withLock { orders.hands = hands } }
    func set(_ key: String, to value: Double) { lock.withLock { orders.settings = [key: value] } }
    func startOver() { lock.withLock { (orders, latest) = (Orders(), nil) } }

    func answer(_ state: String) -> String {
        lock.withLock {
            if let report = try? JSONDecoder().decode(Report.self, from: Data(state.utf8)) { latest = report }
            return (try? JSONEncoder().encode(orders)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
    }
}
