import XCTest
import simd

/// Windows in the running Immersive Space are drawn smaller the further they are from where the head
/// points: as the head turns past them, as a hand drags one aside and resizes it there, and as two
/// fists move rows of them. Their own sizes and places stay, and the spot the hand took stays under it.
///
/// The space's panels are not exposed to UI tests, so the app plays the head (`UITestHeadTurn`), the
/// pinching hand (`UITestGatherDrag`) and the fists (`UITestLayoutScript`), and reports what it drew.
/// To see it, record the simulator with `xcrun simctl io <device> recordVideo` while this test runs.
@MainActor
final class VisionEdgeScalingUITests: XCTestCase {
    /// One report of where the windows are, by key: each its place, its own size and how large it is drawn.
    private struct Seen: Sendable {
        struct Window: Sendable { var place: SIMD3<Double>, drawnAt: SIMD3<Double>, size: SIMD2<Double>, scale: Double }

        var windows: [String: Window]
        var eye: SIMD3<Double>
        /// The way the eye faces, in radians to the right.
        var facing: Double
        var isMoving: Bool
        var time: Double

        /// How far round and up from the way the eye faces a window is drawn, in degrees.
        func angles(of key: String) -> SIMD2<Double> {
            guard let from = windows[key].map({ $0.drawnAt - eye }) else { return .zero }
            return SIMD2(remainder(atan2(from.x, -from.z) - facing, 2 * .pi), atan2(from.y, hypot(from.x, from.z))) * 180 / .pi
        }
    }

    /// What the app last told of its hands (`UITestGatherDrag.Report`).
    private struct HandReport: Decodable {
        struct Window: Decodable { var key: String, position: [Float], isDragged: Bool, scale: Float, size: [Float] }

        var eye: [Float]
        var windows: [Window]
        var pinched: String?
        var offHand: Float
    }

    private struct Hands: Encodable {
        struct Pinch: Encodable { var window: String, at: [Float], moved: [Float] }

        var left = "none", right = "none"
        var pinch: Pinch?
    }

    private struct Step: Encodable {
        struct Fists: Encodable { var lift = 0.0, turn = 0.0, spread = 1.0, seconds: Double, hold = 0.0 }

        var number = 0
        var fists: Fists?
    }

    /// What the app said and is told; the server's routes run on its own queue.
    private final class Space: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [Seen] = []
        private var hand: HandReport?
        private var worst: Float = 0
        private var held = Hands()
        private var step = Step()

        var seen: [Seen] { lock.withLock { all } }
        var report: HandReport? { lock.withLock { hand } }
        /// The farthest the spot under the hand was from it since the last `reset`, in meters.
        var offHand: Float { lock.withLock { worst } }
        func reset() { lock.withLock { (all, worst) = ([], 0) } }
        func pinch(_ pinch: Hands.Pinch?) { lock.withLock { held.pinch = pinch } }
        func fists(_ fists: Step.Fists) { lock.withLock { step = Step(number: step.number + 1, fists: fists) } }

        func addWindows(_ query: [String: String]) {
            func read(_ name: String) -> [String: [Double]] {
                (try? JSONDecoder().decode([String: [Double]].self, from: Data((query[name] ?? "").utf8))) ?? [:]
            }
            let drawn = read("drawn"), scales = read("scales")
            guard let eye = read("eye")["eye"], !drawn.isEmpty else { return }
            let windows = read("windows").compactMapValues { $0 }.reduce(into: [String: Seen.Window]()) { found, window in
                guard let at = drawn[window.key], let scale = scales[window.key]?.first else { return }
                let place = window.value
                found[window.key] = Seen.Window(
                    place: SIMD3(place[0], place[1], place[2]), drawnAt: SIMD3(at[0], at[1], at[2]), size: SIMD2(place[3], place[4]), scale: scale
                )
            }
            lock.withLock {
                all.append(Seen(
                    windows: windows, eye: SIMD3(eye[0], eye[1], eye[2]), facing: eye[3], isMoving: query["moving"] == "true",
                    time: query["time"].flatMap(Double.init) ?? 0
                ))
                all.sort { $0.time < $1.time }
            }
        }

        func answerHands(_ state: String) -> String {
            lock.withLock {
                hand = try? JSONDecoder().decode(HandReport.self, from: Data(state.utf8))
                worst = max(worst, hand?.offHand ?? 0)
                return String(decoding: (try? JSONEncoder().encode(held)) ?? Data(), as: UTF8.self)
            }
        }

        func answerControls() -> String {
            lock.withLock { String(decoding: (try? JSONEncoder().encode(step)) ?? Data(), as: UTF8.self) }
        }
    }

    private var server: PageServer!
    private var app: XCUIApplication!
    private let space = Space()
    private static let ownSize = SIMD2<Double>(680, 760)

    override func setUp() async throws {
        continueAfterFailure = false
        let space = space
        server = try await PageServer.start(pages: ["/chat": Self.page], routes: [
            "/windows": { space.addWindows($0.query); return PageServer.Response(body: "") },
            "/hands": { PageServer.Response(body: space.answerHands($0.query["state"] ?? "")) },
            "/controls": { _ in PageServer.Response(body: space.answerControls()) },
        ])
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    /// Small print, to see in a recording whether it stays sharp.
    private static let page = "<!doctype html><html><head>\(UITestChat.style)</head><body>"
        + (1...14).map { "<p style='font-size:\($0 % 3 == 0 ? 22 : 17)px'>\($0). The quick brown fox jumps over the lazy dog, 0123456789.</p>" }.joined()
        + "</body></html>"

    /// What a window this far off is drawn at, as Settings starts out: full size within 10 degrees, 60% at
    /// 90 to the side and 75% at 45 up or down, by the square of how far it is in between.
    private static func scale(at degrees: SIMD2<Double>) -> Double {
        func out(_ angle: Double, _ edge: Double) -> Double { min(max((abs(angle) - 10) / (edge - 10), 0), 1) }
        return (1 - 0.4 * pow(out(degrees.x, 90), 2)) * (1 - 0.25 * pow(out(degrees.y, 45), 2))
    }

    /// Opens Immersive with chats left at these angles, right and up, in degrees, from an eye at `height`.
    private func launch(_ chats: [SIMD2<Double>], height: Double, environment: [String: String]) {
        app?.terminate()
        space.reset()
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_WINDOW_REPORT"] = server.url("/windows").absoluteString
        app.launchEnvironment["TUNER_UITEST_WINDOW_REPORT_EVERY"] = "0.1"
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchEnvironment.merge(environment) { $1 }
        let layout = "<plist version=\"1.0\"><dict>" + chats.enumerated().map { index, degrees in
            let angle = degrees * .pi / 180
            let place = [1.55 * cos(angle.y) * sin(angle.x), height + 1.55 * sin(angle.y), -1.55 * cos(angle.y) * cos(angle.x)]
            return "<key>\(key(index))</key><array>" + (place + [Self.ownSize.x, Self.ownSize.y]).map { "<real>\($0)</real>" }.joined() + "</array>"
        }.joined() + "</dict></plist>"
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: chats.indices.dropFirst().map { "Edge Agent \($0 + 1)" })
        app.launchArguments += ["-immersiveChatLayout.v1", layout, "-immersiveBrowserLayout.v1", "{}"]
        // As Settings starts out, whatever another test set.
        for (setting, value) in [("sidewaysAmount", "0.4"), ("sidewaysCurve", "0.5"), ("upDownAmount", "0.25"), ("upDownCurve", "0.5")] {
            app.launchArguments += ["-immersiveEdgeScaling.\(setting)", value]
        }
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 30))
        immersive.tap()
    }

    private func key(_ index: Int) -> String { index == 0 ? "s_uitest" : "s_uitest\(index + 1)" }

    /// The height of the simulator's eye, which the windows are left around.
    private func eyeHeight() throws -> Double {
        launch([.zero], height: 1.4, environment: [:])
        wait("a window", for: 60) { !self.space.seen.isEmpty }
        return try XCTUnwrap(space.seen.last).eye.y
    }

    func testWindowsScaleAsTheHeadTurnsPastThem() throws {
        let chats = [SIMD2<Double>(0, 0), [-40, 0], [-80, 0], [40, 0], [-20, 34], [150, 0]]
        launch(chats, height: try eyeHeight(), environment: ["TUNER_UITEST_HEAD_TURN": "30"])
        wait("the head to turn round", for: 90) {
            let facing = self.space.seen.map(\.facing)
            return facing.contains { abs($0) > 3 } && (facing.last.map { abs($0) < 0.02 } ?? false)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let seen = space.seen, first = try XCTUnwrap(seen.first), last = try XCTUnwrap(seen.last)
        var count = 0, steepest = 0.0
        for (before, now) in zip(seen, seen.dropFirst()) {
            for (key, window) in now.windows {
                count += 1
                XCTAssertEqual(window.size, Self.ownSize, "\(key)'s own size changed")
                XCTAssertLessThan(simd_distance(window.place, first.windows[key]!.place), 0.001, "\(key)'s own place changed")
                // The scale is a moment behind the head, which turns at 30 degrees a second.
                let angles = now.angles(of: key), near = [-12.0, -6, 0, 6, 12].map { Self.scale(at: angles + [$0, 0]) }
                XCTAssertGreaterThan(window.scale, near.min()! - 0.02, "\(key) at \(angles)")
                XCTAssertLessThan(window.scale, near.max()! + 0.02, "\(key) at \(angles)")
                steepest = max(steepest, abs(window.scale - before.windows[key]!.scale) / max(now.time - before.time, 0.05))
            }
        }
        for key in last.windows.keys {
            let scales = seen.map { $0.windows[key]!.scale }
            print("EDGE \(key): from \(scales.min()!) to \(scales.max()!)")
            XCTAssertEqual(last.windows[key]!.scale, Self.scale(at: last.angles(of: key)), accuracy: 0.01, key)
        }
        print("EDGE \(count) windows seen over \(seen.count) reports; the fastest change was \(steepest) of a window's size a second")
        XCTAssertGreaterThan(count, 300)
        XCTAssertEqual(seen.map { $0.windows[key(0)]!.scale }.max()!, 1, accuracy: 1e-4)
        XCTAssertEqual(seen.map { $0.windows[key(0)]!.scale }.min()!, 0.6, accuracy: 0.01)
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testDraggingResizingAndMovingRows() throws {
        let chats = [SIMD2<Double>(0, 0), [-38, 0], [38, 0], [-20, 36], [22, 36]]
        launch(chats, height: try eyeHeight(), environment: ["TUNER_UITEST_GATHER_DRAG": server.url("/hands").absoluteString])
        wait("the windows", for: 60) { self.space.report?.windows.count == chats.count }
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        let key = key(0)
        func window() throws -> HandReport.Window { try XCTUnwrap(space.report?.windows.first { $0.key == key }) }
        func place(_ window: HandReport.Window) -> SIMD3<Float> { SIMD3(window.position[0], window.position[1], window.position[2]) }
        XCTAssertEqual(try window().scale, 1, accuracy: 1e-3)

        // By its bar, out to the right, up, and then nearer, and held still there.
        let start = place(try window()), bar = [Float(0), -Float(Self.ownSize.y) / 2 / 1360 - 0.012]
        space.reset()
        var moved = SIMD3<Float>.zero
        for (way, smallest) in [(SIMD3<Float>(1.35, 0, 1.1), Float(0.75)), ([0, 0.6, 0], 0.6), ([-0.3, 0, 0], 0.6)] {
            moved += way
            space.pinch(.init(window: key, at: bar, moved: [moved.x, moved.y, moved.z]))
            wait("the window to be dragged", for: 10) { (try? window().isDragged) == true }
            RunLoop.current.run(until: Date().addingTimeInterval(Double(simd_length(way)) / 0.4 + 2))
            let now = try window()
            print("EDGE dragged \(moved): drawn at \(now.scale), at \(now.position), the spot \(space.offHand) m off the hand at worst")
            XCTAssertLessThan(now.scale, smallest + 0.25)
        }
        XCTAssertEqual(space.report?.pinched, "chat-grab-handle-\(key)")
        XCTAssertLessThan(space.offHand, 0.001, "The spot slid from under the hand")
        let held = try window()
        XCTAssertGreaterThan(simd_distance(place(held), start), 1)
        XCTAssertLessThan(held.scale, 0.8, "It did not shrink as it was dragged aside")
        space.pinch(nil)
        wait("it to be let go", for: 5) { (try? window().isDragged) == false }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let put = try window()
        XCTAssertLessThan(simd_distance(place(put), place(held)), 0.002, "It jumped as it was let go")
        XCTAssertEqual(put.size, [Float(Self.ownSize.x), Float(Self.ownSize.y)], "Dragging changed its own size")

        // By its corner there, 8 cm out and 5 cm down as it is drawn.
        let report = try XCTUnwrap(space.report), eye = SIMD3(report.eye[0], report.eye[1], report.eye[2])
        let front = simd_normalize(eye - place(put)), right = simd_normalize(simd_cross([0, 1, 0], front)), up = simd_cross(front, right)
        let out = right * 0.08 - up * 0.05
        space.reset()
        // On the middle of the resize curve, which is round the middle of the window's rounded corner.
        let round: Float = 28.0 / 1360, curve = (round + 0.012) / Float(2).squareRoot()
        space.pinch(.init(
            window: key, at: [Float(Self.ownSize.x) / 2 / 1360 - round + curve, -Float(Self.ownSize.y) / 2 / 1360 + round - curve], moved: [out.x, out.y, out.z]
        ))
        wait("the corner to be taken", for: 5) { self.space.report?.pinched == "chat-resize-trailing-\(key)" }
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        let resized = try window()
        print("EDGE resized at \(resized.scale) to \(resized.size), the corner \(space.offHand) m off the hand at worst")
        XCTAssertLessThan(space.offHand, 0.001, "The corner slid from under the hand")
        XCTAssertEqual(resized.size[0], Float(Self.ownSize.x) + 2 * 0.08 * 1360 / resized.scale, accuracy: 3)
        XCTAssertEqual(resized.size[1], Float(Self.ownSize.y) + 2 * 0.05 * 1360 / resized.scale, accuracy: 3)
        space.pinch(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        // The rows turn and go up and down, each window drawn as it should be once they rest.
        for fists in [Step.Fists(turn: 0.9, seconds: 1.5, hold: 0.5), .init(lift: -0.4, seconds: 1, hold: 0.5), .init(turn: -0.9, seconds: 1.5, hold: 0.5)] {
            space.reset()
            space.fists(fists)
            wait("the rows to move", for: 10) { self.space.seen.contains(where: \.isMoving) }
            wait("the rows to rest", for: 30) { self.space.seen.last?.isMoving == false && self.space.seen.suffix(5).allSatisfy { !$0.isMoving } }
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            let rest = try XCTUnwrap(space.seen.last)
            for (key, window) in rest.windows {
                print("EDGE rows \(key) at \(rest.angles(of: key)): \(window.scale)")
                XCTAssertEqual(window.scale, Self.scale(at: rest.angles(of: key)), accuracy: 0.01, key)
            }
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    private func wait(_ what: String, for timeout: TimeInterval, until isMet: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if isMet() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertTrue(isMet(), "Waited \(Int(timeout)) s for \(what); last: \(String(describing: space.report)), \(String(describing: space.seen.last))")
    }
}
