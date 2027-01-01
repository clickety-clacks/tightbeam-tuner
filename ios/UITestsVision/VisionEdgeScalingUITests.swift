import XCTest
import simd

/// Windows in the running Immersive Space are drawn smaller the further they are from where the head
/// points: as the head turns past them and along a tiled row, as a hand drags one aside and resizes it
/// there, and as two fists move rows of them. Their own sizes and places stay, and the spot the hand took
/// stays under it. Pulled in by the fists, a row goes round the user, and back out.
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
        var effectEye: SIMD3<Double>?
        var indicatorOpacity: [String: Double]
        /// The way the eye faces, in radians to the right.
        var facing: Double
        var level: Double
        var isMoving: Bool
        var isGrabbed: Bool
        var depthTarget: String?
        var time: Double
        var scalingPreview: [String: [Double]]

        /// How far round and up from the way the eye faces a window's own place is, in degrees.
        func angles(of key: String) -> SIMD2<Double> {
            angles(of: key, by: \.place)
        }

        /// The same for where it is drawn, or another of its places.
        func angles(of key: String, by place: KeyPath<Window, SIMD3<Double>>) -> SIMD2<Double> {
            guard var from = windows[key]?[keyPath: place] else { return .zero }
            from -= eye
            return SIMD2(remainder(atan2(from.x, -from.z) - facing, 2 * .pi), atan2(from.y, hypot(from.x, from.z))) * 180 / .pi
        }
    }

    /// The worst gaps, over every report since launch, between each window's container entity as
    /// RealityKit has it and the pose the app asked of it, and the scene frames that posed them.
    private struct DrawnGap: Sendable {
        var position = 0.0, scale = 0.0, turn = 0.0
        var worst = ""
        var checks = 0
        var frames: ClosedRange<Double>?

        mutating func add(_ gaps: [String: [Double]], frames reported: Double?) {
            for (key, gap) in gaps where gap.count == 3 {
                checks += 1
                if gap[0] > position || gap[1] > scale || gap[2] > turn { worst = "\(key) \(gap)" }
                (position, scale, turn) = (max(position, gap[0]), max(scale, gap[1]), max(turn, gap[2]))
            }
            if let reported { frames = frames.map { min($0.lowerBound, reported)...max($0.upperBound, reported) } ?? reported...reported }
        }
    }

    /// What the app last told of its hands (`UITestGatherDrag.Report`).
    private struct HandReport: Decodable {
        struct Window: Decodable {
            var key: String, position: [Float], anchor: [Float], isDragged: Bool, isCoasting: Bool, scale: Float, size: [Float]
        }

        var eye: [Float]
        var isGathering: Bool
        var windows: [Window]
        var pinched: String?
        var aimed: String?
        var offHand: Float
    }

    private struct Hands: Encodable {
        struct Pinch: Encodable { var window: String, at: [Float], moved: [Float], end: String? = nil }

        var left = "none", right = "none"
        var pinch: Pinch?
    }

    private struct Step: Encodable {
        struct Fists: Encodable { var lift = 0.0, turn = 0.0, spread = 1.0, seconds: Double, hold = 0.0 }

        var number = 0
        var fists: Fists?
        var look: [Float]?
        var headStability: [Double]?
        var lookPitch: Float?
        var lookOffset: [Float]?
        var sceneTracking: Bool?
        var press: String?
    }

    /// What the app said and is told; the server's routes run on its own queue.
    private final class Space: @unchecked Sendable {
        private struct ControlReport: Decodable {
            let done: Int
            let found: Bool
            let buttons: [String]
        }

        private let lock = NSLock()
        private var controls: ControlReport?
        private var all: [Seen] = []
        private var hand: HandReport?
        private var worst: Float = 0
        private var drawnGap = DrawnGap()
        private var held = Hands()
        private var step = Step()

        var seen: [Seen] { lock.withLock { all } }
        /// How far the windows' entities have been from where the app placed them since launch.
        var drawn: DrawnGap { lock.withLock { drawnGap } }
        var report: HandReport? { lock.withLock { hand } }
        /// The farthest the spot under the hand was from it since the last `reset`, in meters.
        var offHand: Float { lock.withLock { worst } }
        func resetInputForLaunch() {
            lock.withLock {
                held = Hands()
                hand = nil
                drawnGap = DrawnGap()
                step = Step(number: step.number + 1)
                controls = nil
            }
        }
        func reset() { lock.withLock { (all, worst) = ([], 0) } }
        func gather() { lock.withLock { held.left = "fist" } }
        func pinch(_ pinch: Hands.Pinch?) { lock.withLock { held.pinch = pinch } }
        func look(_ ways: [Float], pitch: Float? = nil, offset: [Float]? = nil) {
            lock.withLock { step = Step(number: step.number + 1, look: ways, lookPitch: pitch, lookOffset: offset) }
        }
        func trackHead(_ active: Bool) { lock.withLock { step = Step(number: step.number + 1, sceneTracking: active) } }
        func stabilize(zone: Double, ramp: Double) {
            lock.withLock { step = Step(number: step.number + 1, headStability: [zone, ramp]) }
        }
        func fists(_ fists: Step.Fists) { lock.withLock { step = Step(number: step.number + 1, fists: fists) } }
        func press(_ name: String) { lock.withLock { step = Step(number: step.number + 1, press: name) } }
        func shows(_ name: String) -> Bool { lock.withLock { controls?.buttons.contains(name) ?? false } }
        var isPressed: Bool { lock.withLock { controls.map { $0.done == step.number && $0.found } ?? false } }

        func addWindows(_ query: [String: String]) {
            func read(_ name: String) -> [String: [Double]] {
                (try? JSONDecoder().decode([String: [Double]].self, from: Data((query[name] ?? "").utf8))) ?? [:]
            }
            let drawn = read("drawn"), scales = read("scales")
            guard let eye = read("eye")["eye"], !drawn.isEmpty else { return }
            let effectEye = read("effectEye")["eye"].map { SIMD3($0[0], $0[1], $0[2]) }
            let windows = read("windows").compactMapValues { $0 }.reduce(into: [String: Seen.Window]()) { found, window in
                guard let at = drawn[window.key], let scale = scales[window.key]?.first else { return }
                let place = window.value
                found[window.key] = Seen.Window(
                    place: SIMD3(place[0], place[1], place[2]), drawnAt: SIMD3(at[0], at[1], at[2]), size: SIMD2(place[3], place[4]), scale: scale
                )
            }
            let gaps = read("entityGaps"), frames = read("entityFrames")["frames"]?.first
            lock.withLock {
                drawnGap.add(gaps, frames: frames)
                all.append(Seen(
                    windows: windows, eye: SIMD3(eye[0], eye[1], eye[2]), effectEye: effectEye,
                    indicatorOpacity: read("indicatorOpacity").compactMapValues { $0.first }, facing: eye[3],
                    level: query["level"].flatMap(Double.init) ?? eye[1], isMoving: query["moving"] == "true",
                    isGrabbed: query["grabbed"] == "true",
                    depthTarget: query["depthTarget"].flatMap { $0.isEmpty ? nil : $0 },
                    time: query["time"].flatMap(Double.init) ?? 0, scalingPreview: read("scalingPreview")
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

        func answerControls(_ report: String) -> String {
            lock.withLock {
                controls = try? JSONDecoder().decode(ControlReport.self, from: Data(report.utf8))
                return String(decoding: (try? JSONEncoder().encode(step)) ?? Data(), as: UTF8.self)
            }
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
            "/controls": { PageServer.Response(body: space.answerControls($0.query["state"] ?? "")) },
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

    /// Expected sizes for the 10° zones, 10° ramps and default endpoint sizes used in this fixture.
    private static func scale(at degrees: SIMD2<Double>) -> Double {
        func shrink(_ axis: Double, atEnd amount: Double) -> Double {
            let travel = min(max(abs(axis) - 10, 0), 80)
            let distance = travel <= 10 ? travel * travel / 20 : travel - 5
            return amount * distance / 75
        }
        let projection = min(max(cos(degrees.y * .pi / 180) / cos(.pi / 4), 0), 1)
        return (1 - shrink(degrees.x, atEnd: 0.4) * projection) * (1 - shrink(degrees.y, atEnd: 0.25))
    }

    /// Opens Immersive with chats left at these angles, right and up, in degrees, from an eye at `height`,
    /// `distance` away or each at its own of `distances`. Depth is on at `depthTarget` centimeters, or off.
    private func launch(
        _ chats: [SIMD2<Double>], height: Double, distance: Double = 1.55, distances: [Double]? = nil,
        sidewaysEndpoint: String = "60", sidewaysRamp: String = "10", editingCurves: Bool = false, depthTarget: Double? = nil,
        earlierDepth: Double? = nil, environment: [String: String], arguments: [String] = []
    ) {
        app?.terminate()
        space.reset()
        space.resetInputForLaunch()
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_WINDOW_REPORT"] = server.url("/windows").absoluteString
        app.launchEnvironment["TUNER_UITEST_WINDOW_REPORT_EVERY"] = "0.1"
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchEnvironment.merge(environment) { $1 }
        let layout = "<plist version=\"1.0\"><dict>" + chats.enumerated().map { index, degrees in
            let angle = degrees * .pi / 180, distance = distances?[index] ?? distance
            let place = [distance * cos(angle.y) * sin(angle.x), height + distance * sin(angle.y), -distance * cos(angle.y) * cos(angle.x)]
            return "<key>\(key(index))</key><array>" + (place + [Self.ownSize.x, Self.ownSize.y]).map { "<real>\($0)</real>" }.joined() + "</array>"
        }.joined() + "</dict></plist>"
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: chats.indices.dropFirst().map { "Edge Agent \($0 + 1)" })
        app.launchArguments += ["-immersiveChatLayout.v1", layout, "-immersiveBrowserLayout.v1", "{}", "-immersiveWindowOverlaps.v1", "{}"]
        if let earlierDepth {
            app.launchArguments += ["-immersiveEdgeScaling.depthDistance", String(earlierDepth)]
        } else {
            app.launchArguments += ["-immersiveEdgeScaling.depthEnabled", depthTarget == nil ? "NO" : "YES"]
            if let depthTarget { app.launchArguments += ["-immersiveEdgeScaling.depthTarget", String(depthTarget)] }
        }
        // The settings interaction test must be able to write through AppStorage.
        if !editingCurves {
            for (setting, value) in [("sidewaysZone", "10"), ("sidewaysRamp", sidewaysRamp), ("sidewaysEndpoint", sidewaysEndpoint),
                                     ("upDownZone", "10"), ("upDownRamp", "10"), ("upDownEndpoint", "75")] {
                app.launchArguments += ["-immersiveEdgeScaling.\(setting)", value]
            }
        }
        app.launchArguments += ["-immersiveRows.hold", "4"]
        app.launchArguments += arguments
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

    /// Every window the app placed since launch was drawn there: its entity at the place and turn
    /// asked, in every report, and its size within half a 1/4096 step, while the scene kept posing
    /// them. The app's own reports above say where windows should be; this says they are drawn there,
    /// so a window that is left where it was when its pose changes, however little, fails here.
    private func assertWindowsDrawnWherePlaced(_ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let drawn = space.drawn
        print("DRAWN_GAP \(what): \(drawn.checks) window reports, worst \(drawn.position) m, scale \(drawn.scale), "
              + "turn \(drawn.turn) rad (\(drawn.worst)), frames \(String(describing: drawn.frames))")
        XCTAssertGreaterThan(drawn.checks, 20, "\(what): no window entity poses were reported", file: file, line: line)
        XCTAssertGreaterThan(drawn.frames.map { $0.upperBound - $0.lowerBound } ?? 0, 10,
                             "\(what): the scene stopped posing the windows", file: file, line: line)
        XCTAssertLessThan(drawn.position, 0.0001, "\(what): a window was drawn away from its place: \(drawn.worst)", file: file, line: line)
        XCTAssertLessThanOrEqual(drawn.scale, 1.0 / 8192 + 0.000001, "\(what): a window was drawn at a stale size: \(drawn.worst)",
                                 file: file, line: line)
        XCTAssertLessThan(drawn.turn, 0.001, "\(what): a window was drawn turned from its facing: \(drawn.worst)", file: file, line: line)
    }

    func testLiveGraphFollowsYawAndPitchAndMatchesWindowScaling() throws {
        launch([.zero], height: try eyeHeight(), editingCurves: true, environment: ["TUNER_UITEST_HEAD_LOOK": "45"])
        func press(_ label: String) {
            space.press(label)
            wait("\(label) to be pressed", for: 20) { self.space.isPressed }
        }
        // The Menu is shown while the Agent Bar is activated.
        wait("the Agent Bar", for: 30) { self.space.shows("Open Agent Search") }
        press("Open Agent Search")
        press("Menu")
        press("Settings…")
        press("Window Scaling tab")
        wait("the Settings preview to get a tracked head angle", for: 10) {
            self.space.seen.last?.scalingPreview["sideways"] != nil
        }
        let original = try XCTUnwrap(space.seen.last)
        let center = try XCTUnwrap(original.windows["settings"]).place

        func settled(_ axis: String, from initial: Double) throws -> (angle: Double, scale: Double) {
            wait("the \(axis) reading and real window scale to settle after turning", for: 15) {
                guard let frames = self.space.seen.suffix(5).first, let last = self.space.seen.last,
                      let previous = frames.scalingPreview[axis], let live = last.scalingPreview[axis],
                      let window = last.windows["settings"] else { return false }
                return abs(live[0] - initial) > 12 && abs(live[0] - previous[0]) < 0.1
                    && abs(window.scale - live[1]) < 0.005
            }
            let scene = try XCTUnwrap(space.seen.last)
            let point = try XCTUnwrap(scene.scalingPreview[axis])
            let window = try XCTUnwrap(scene.windows["settings"])
            XCTAssertEqual(window.scale, point[1], accuracy: 0.005)
            XCTAssertLessThan(simd_distance(window.place, center), 0.01)
            print("SCALING SAMPLE \(axis): angle \(point[0]), graph \(point[1]), drawn window \(window.scale)")
            return (point[0], point[1])
        }

        space.look([36])
        let sideways = try settled("sideways", from: try XCTUnwrap(original.scalingPreview["sideways"]?.first))
        print("SCALING_CAPTURE sideways")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        press("Set sideways endpoint to 20 percent")
        wait("editing the endpoint to shrink the live Settings window", for: 10) {
            self.space.seen.last?.windows["settings"].map { $0.scale < sideways.scale - 0.02 } ?? false
        }

        press("Choose Up and down")
        space.look([0], pitch: 32)
        let vertical = try settled("upDown", from: try XCTUnwrap(original.scalingPreview["upDown"]?.first))
        print("SCALING_CAPTURE vertical")
        RunLoop.current.run(until: Date().addingTimeInterval(2))

        space.trackHead(false)
        wait("tracking loss to clear the preview", for: 10) { self.space.seen.last?.scalingPreview.isEmpty == true }
        press("Set vertical endpoint to 20 percent")
        XCTAssertEqual(space.seen.last?.scalingPreview.isEmpty, true)
        space.trackHead(true)
        wait("returning tracking to show the edited vertical response", for: 10) {
            guard let point = self.space.seen.last?.scalingPreview["upDown"] else { return false }
            return abs(point[0] - vertical.angle) < 0.1 && point[1] < vertical.scale - 0.02
        }
    }

    func testDepthBringsEachLookedAtWindowToTheSameDistanceAndLeavesANearerOneAlone() throws {
        let target = 0.9
        launch([[0, 4], [55, 4], [-55, 4]], height: try eyeHeight(), distances: [1.55, 2.1, 0.7], depthTarget: target * 100,
               environment: ["TUNER_UITEST_HEAD_LOOK": "55"])
        let front = key(0), side = key(1), near = key(2)
        func distance(_ key: String, in scene: Seen, by place: KeyPath<Seen.Window, SIMD3<Double>> = \.drawnAt) -> Double {
            guard let window = scene.windows[key] else { return .infinity }
            return simd_distance(window[keyPath: place], scene.effectEye ?? scene.eye)
        }
        /// `pulled` is drawn at the target; every other window where it stands.
        func drawn(pulled: String?, in scene: Seen?) -> Bool {
            guard let scene, scene.windows.count == 3 else { return false }
            return scene.windows.allSatisfy { key, window in
                key == pulled ? abs(distance(key, in: scene) - target) < 0.005 : simd_distance(window.drawnAt, window.place) < 0.005
            }
        }
        wait("only the front window to come to 90 cm", for: 20) { drawn(pulled: front, in: self.space.seen.last) }
        let initial = try XCTUnwrap(space.seen.last)
        XCTAssertEqual(initial.depthTarget, front)
        let standing = [front, side, near].map { distance($0, in: initial, by: \.place) }
        XCTAssertGreaterThan(standing[1], standing[0] + 0.4, "The two far windows must stand at different distances")
        XCTAssertLessThan(standing[2], target, "The near window must stand nearer than the target")
        space.look([-55])
        wait("only the farther sideways window to come to the same 90 cm", for: 15) { drawn(pulled: side, in: self.space.seen.last) }
        let atSide = try XCTUnwrap(space.seen.last)
        XCTAssertEqual(atSide.depthTarget, side)
        space.look([55])
        wait("the nearer window to be the target and stay where it is", for: 15) {
            guard let last = self.space.seen.last else { return false }
            return last.depthTarget == near && drawn(pulled: nil, in: last)
        }
        space.reset()
        space.look([-110])
        wait("the windows to return after looking at empty space", for: 15) {
            let seen = self.space.seen
            guard let last = seen.last, abs(last.facing * 180 / .pi - 110) < 1 else { return false }
            return last.depthTarget == nil && drawn(pulled: nil, in: last)
        }
        let samples = space.seen
        XCTAssertTrue(samples.contains { (target + 0.05...standing[1] - 0.05).contains(distance(side, in: $0)) }, "The window snapped back")
        XCTAssertTrue(samples.compactMap { $0.windows[near] }.allSatisfy { simd_distance($0.drawnAt, $0.place) < 0.005 },
                      "The nearer window moved")
        let final = try XCTUnwrap(samples.last)
        for id in [front, side, near] {
            XCTAssertEqual(final.windows[id]?.place, initial.windows[id]?.place)
            XCTAssertEqual(final.windows[id]?.size, Self.ownSize)
        }
        assertWindowsDrawnWherePlaced("Depth bringing windows in and back")
        print("DEPTH_FIXED UI standing \(standing) m; drawn front \(distance(front, in: initial)) m, side \(distance(side, in: atSide)) m, nearer \(distance(near, in: final)) m; target \(target) m; \(samples.count) reports")
    }

    /// Only the earlier relative Depth is saved: Immersive draws at 100 cm before Settings has opened.
    func testAnEarlierDepthDrawsAt100CentimetersWithoutOpeningSettings() throws {
        launch([[0, 4]], height: try eyeHeight(), earlierDepth: 0.25, environment: ["TUNER_UITEST_HEAD_LOOK": "45"])
        let id = key(0)
        wait("the window to be drawn 100 cm from the head", for: 20) {
            self.drawnDistance(id).map { abs($0 - 1) < 0.005 } == true
        }
        print("DEPTH_MIGRATION UI earlier 25 cm pull drawn at \(try XCTUnwrap(drawnDistance(id))) m from 1.55 m")
    }

    func testHeadStabilityHoldsEffectsWhileRawHeadTurnsAndBypassesLive() throws {
        launch([[14, 4], [50, 4]], height: try eyeHeight(), depthTarget: 130,
               environment: ["TUNER_UITEST_HEAD_LOOK": "24"],
               arguments: ["-indicatorAppearance.horizontal", "46", "-indicatorAppearance.vertical", "30"])
        let near = key(0), far = key(1)
        space.stabilize(zone: 8, ramp: 4)
        wait("head stability to be enabled and the farther indicator to appear", for: 15) {
            guard let scene = self.space.seen.last else { return false }
            return self.space.isPressed && scene.indicatorOpacity[far, default: 0] > 0.02
                && self.depthTravel(near).map { abs($0) < 0.005 } == true
        }
        let before = try XCTUnwrap(space.seen.last)
        space.look([-6], pitch: 2)
        wait("the raw head to turn inside the shared dead zone", for: 10) {
            self.space.seen.last.map { abs($0.facing * 180 / .pi - 6) < 0.1 } ?? false
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let held = try XCTUnwrap(space.seen.last)
        XCTAssertEqual(try XCTUnwrap(held.windows[far]?.scale), try XCTUnwrap(before.windows[far]?.scale), accuracy: 0.004)
        XCTAssertEqual(try XCTUnwrap(depthTravel(near)), 0, accuracy: 0.005)
        XCTAssertGreaterThan(held.indicatorOpacity[far, default: 0], 0.02)

        space.stabilize(zone: 0, ramp: 4)
        wait("scaling, Depth and the indicator to follow the raw direction again", for: 12) {
            guard let scene = self.space.seen.last, let window = scene.windows[far],
                  let oldScale = before.windows[far]?.scale else { return false }
            return window.scale > oldScale + 0.02 && scene.indicatorOpacity[far, default: 0] < 0.02
                && self.drawnDistance(near).map { abs($0 - 1.3) < 0.005 } == true
        }
        let bypassed = try XCTUnwrap(space.seen.last)
        for id in [near, far] { XCTAssertEqual(bypassed.windows[id]?.place, before.windows[id]?.place) }
        XCTAssertEqual(bypassed.facing, held.facing, accuracy: 0.001)
    }

    func testMixedHeadBobsLeaveSettledWindowPositionsAndScalesStill() throws {
        launch([[0, 4], [50, 4]], height: try eyeHeight(), depthTarget: 115,
               environment: ["TUNER_UITEST_HEAD_LOOK": "24"])
        let front = key(0), side = key(1)
        space.stabilize(zone: 0, ramp: 4)
        wait("both windows and the raw eye to be available", for: 15) {
            self.space.isPressed && self.drawnDistance(front).map { abs($0 - 1.15) < 0.005 } == true
                && self.space.seen.last?.windows[side].map { $0.scale < 0.9 } == true
        }
        space.reset()
        space.stabilize(zone: 3, ramp: 4)
        wait("a stable baseline from both window springs", for: 15) {
            let recent = self.space.seen.suffix(6)
            guard self.space.isPressed, recent.count == 6, let last = recent.last,
                  let effectEye = last.effectEye, simd_distance(last.eye, effectEye) < 0.001 else { return false }
            return recent.allSatisfy { frame in
                frame.effectEye == effectEye && [front, side].allSatisfy { id in
                    guard let window = frame.windows[id], let current = last.windows[id] else { return false }
                    return simd_distance(window.drawnAt, current.drawnAt) < 0.00005 && abs(window.scale - current.scale) < 0.00005
                }
            }
        }
        let original = try XCTUnwrap(space.seen.last)
        for sign: Float in [1, -1, 1] {
            let offset: [Float] = [sign * 0.011, sign * 0.006, -0.006]
            let moved = SIMD3(Double(offset[0]), Double(offset[1]), Double(offset[2]))
            space.look([sign * 1.25], pitch: sign, offset: offset)
            wait("the raw eye and yaw to reach the bob", for: 10) {
                guard let latest = self.space.seen.last else { return false }
                return simd_distance(latest.eye, original.eye + moved) < 0.001
                    && abs(latest.facing * 180 / .pi + Double(sign) * 1.25) < 0.1
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            let held = try XCTUnwrap(space.seen.last)
            XCTAssertEqual(held.effectEye, original.effectEye)
            for id in [front, side] {
                let old = try XCTUnwrap(original.windows[id]), current = try XCTUnwrap(held.windows[id])
                let movement = simd_distance(old.drawnAt, current.drawnAt)
                print("WINDOW_BOB UI \(id) sign \(sign): world \(movement) m, scale \(abs(old.scale - current.scale))")
                XCTAssertLessThan(movement, 0.0001)
                XCTAssertEqual(old.scale, current.scale, accuracy: 0.0001)
                XCTAssertEqual(old.place, current.place)
            }
        }
        space.stabilize(zone: 0, ramp: 4)
        let start = try XCTUnwrap(original.windows[front])
        wait("an identical translated eye to affect the draw when bypassed", for: 10) {
            self.space.seen.last?.windows[front].map { simd_distance($0.drawnAt, start.drawnAt) > 0.001 } == true
        }
        XCTAssertEqual(space.seen.last?.windows[front]?.place, start.place)
        // The bypassed bob moves the window by only millimetres and its size a little: still drawn.
        assertWindowsDrawnWherePlaced("small head bobs, held and bypassed")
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
        // The immersive scene's initial tracking sample can change the eye height.
        for (before, now) in zip(seen, seen.dropFirst()) where before.time > first.time + 1 {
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
        // The new ramp has a steeper slope. Check full size after the existing spring settles.
        XCTAssertEqual(try XCTUnwrap(last.windows[key(0)]).scale, 1, accuracy: 0.002)
        XCTAssertEqual(seen.map { $0.windows[key(0)]!.scale }.min()!, 0.6, accuracy: 0.01)
        assertWindowsDrawnWherePlaced("the head turning past the windows")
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
        // Carried by the hand, resized by its corner, and the rows turned both ways and lowered by two fists.
        assertWindowsDrawnWherePlaced("a window carried and resized, and the rows turned by two fists")
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Tile Row goes by the sizes the windows have from the middle of the row. Then the head turns along it:
    /// the windows it faces grow, and the others make room and settle back.
    func testTilingARowAndTurningAlongIt() throws {
        let chats = (0..<7).map { SIMD2<Double>(Double($0) * 27 - 81, -5) }
        launch(chats, height: try eyeHeight(), sidewaysEndpoint: "20", sidewaysRamp: "1",
               environment: ["TUNER_UITEST_HEAD_LOOK": "40"])
        wait("the windows", for: 60) { self.space.seen.last?.windows.count == chats.count }
        // The Menu is shown while the Agent Bar is activated.
        for button in ["Open Agent Search", "Menu", "Tile Row"] {
            wait("the \(button) button", for: 20) { self.space.shows(button) }
            space.press(button)
            wait("the \(button) action", for: 10) { self.space.isPressed }
        }
        wait("the row to be tiled", for: 10) { self.space.seen.last.map { self.gaps($0, by: \.drawnAt).allSatisfy { $0 > 2.2 } } ?? false }
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let homes = try XCTUnwrap(space.seen.last).windows.mapValues(\.place)
        space.reset()
        space.look([75, -75, 0])
        wait("the head to turn along the row", for: 60) {
            let facing = self.space.seen.map(\.facing)
            return facing.contains { $0 > 1.2 } && facing.contains { $0 < -1.2 } && abs(facing.last ?? 1) < 0.01
        }
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        let seen = space.seen, narrowest = seen.flatMap { gaps($0, by: \.drawnAt) }.min()!
        let aside = seen.flatMap { report in report.windows.map { simd_distance($1.drawnAt, $1.place) } }.max()!
        print("EDGE tiled: at least \(narrowest) degrees between neighbours as the head turned, and at most \(aside) m aside, over \(seen.count) reports")
        XCTAssertGreaterThan(narrowest, 1.5, "A window grew over its neighbour")
        XCTAssertGreaterThan(aside, 0.02, "Nothing made room")
        for (key, window) in try XCTUnwrap(seen.last).windows {
            XCTAssertLessThan(simd_distance(window.place, homes[key]!), 0.001, "\(key)'s own place changed")
            XCTAssertLessThan(simd_distance(window.drawnAt, window.place), 0.002, "\(key) did not settle back")
        }
        assertWindowsDrawnWherePlaced("a tiled row making room as the head turns along it")
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Six in a row and two above, pulled all the way in by the fists and pushed back out.
    func testPullingTheTurntableInTilesARowRoundTheUser() throws {
        let row = [-62.0, -37, -12, 13, 38, 63].map { SIMD2<Double>($0, -5) }, other = [SIMD2<Double>(-22, 28), [22, 28]]
        launch(row + other, height: try eyeHeight(), environment: [:])
        wait("the windows", for: 60) { self.space.seen.last?.windows.count == 8 }
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        let before = try XCTUnwrap(space.seen.last), keys = row.indices.map(key)
        func away(_ seen: Seen, _ index: Int) -> Double { let at = seen.windows[key(index)]!.drawnAt - seen.eye; return hypot(at.x, at.z) }
        func rest(after what: String) throws -> Seen {
            wait(what, for: 10) { self.space.seen.contains(where: \.isMoving) }
            wait("\(what) to end", for: 40) { self.space.seen.suffix(8).count == 8 && self.space.seen.suffix(8).allSatisfy { !$0.isMoving } }
            return try XCTUnwrap(space.seen.last)
        }

        space.reset()
        space.fists(.init(spread: 0.2, seconds: 5, hold: 1.5))
        let pulled = try rest(after: "the pull"), narrowest = space.seen.flatMap { gaps($0, by: \.drawnAt, of: keys) }.min()!
        let round = keys.map { abs(remainder(pulled.angles(of: $0, by: \.drawnAt).x, 360)) }.max()!
        print("EDGE pulled in: the row \(away(before, 0)) to \(away(pulled, 0)) m, the other \(away(before, 6)) to \(away(pulled, 6)) m; at least \(narrowest) degrees apart, \(round) round")
        XCTAssertGreaterThan(narrowest, 1, "Windows bumped into each other")
        // The row above keeps its height, so it stops as near across as the head allows instead of coming
        // down to the face, and the pull ends a little sooner: the row still goes well on behind.
        XCTAssertGreaterThan(round, 120, "The row did not go on behind")
        XCTAssertGreaterThan(away(pulled, 0), 0.4)
        XCTAssertLessThan(away(pulled, 6), away(pulled, 0) - 0.05, "The other row stopped with the full one")

        space.reset()
        let out = simd_distance(before.windows[key(6)]!.place, before.windows[key(7)]!.place) / simd_distance(pulled.windows[key(6)]!.place, pulled.windows[key(7)]!.place)
        space.fists(.init(spread: out, seconds: 5, hold: 1.5))
        let pushed = try rest(after: "the push")
        for (key, window) in pushed.windows {
            let was = before.windows[key]!
            print("EDGE pushed out: \(key) \(pushed.angles(of: key)), was \(before.angles(of: key)), \(simd_distance(window.drawnAt, window.place)) m aside")
            XCTAssertLessThan(simd_distance(window.drawnAt, window.place), 0.002, "\(key) is still aside")
            XCTAssertEqual(window.size, was.size)
            XCTAssertEqual(pushed.angles(of: key).x, before.angles(of: key).x, accuracy: 0.5, "\(key) did not go back")
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// A window held still over a row gets room in it. Moved on, the room closes; held again and let go, the
    /// row keeps it. The same over a row with no room left round the user, which goes out for it.
    func testHoldingAWindowStillMakesRoomInTheRow() throws {
        let height = try eyeHeight()
        for (name, row) in [("three", [-14.0, 14, 42]), ("full", [-62.0, -37, -12, 13, 38, 63])] {
            let chats = row.map { SIMD2<Double>($0, -5) } + [SIMD2<Double>(0, 32)]
            launch(chats, height: height, environment: ["TUNER_UITEST_GATHER_DRAG": server.url("/hands").absoluteString])
            wait("the windows", for: 60) { self.space.seen.last?.windows.count == chats.count && self.space.report?.windows.count == chats.count }
            RunLoop.current.run(until: Date().addingTimeInterval(4))
            let held = key(chats.count - 1), others = row.indices.map(key)
            if name == "full" {
                space.reset()
                space.fists(.init(spread: 0.12, seconds: 4, hold: 1.5))
                wait("the pull to start", for: 10) { self.space.seen.contains(where: \.isMoving) }
                wait("the pull to settle", for: 40) {
                    let recent = self.space.seen.suffix(8)
                    return recent.count == 8 && recent.allSatisfy { !$0.isMoving }
                }
                RunLoop.current.run(until: Date().addingTimeInterval(3))
            }
            let before = try XCTUnwrap(space.seen.last)
            func latest() throws -> Seen { try XCTUnwrap(space.seen.last) }
            /// How far the others are drawn from where they were before.
            func aside() throws -> Double { try others.map { simd_distance(try latest().windows[$0]!.drawnAt, before.windows[$0]!.drawnAt) }.max()! }
            func distance(_ id: String, in scene: Seen) -> Double {
                simd_distance(scene.windows[id]!.drawnAt, scene.eye)
            }
            let start = before.windows[held]!.drawnAt
            // Aim at the actual gap nearest the head after pulling, in the row's own level.
            let nearby = others.sorted { abs(before.angles(of: $0, by: \.drawnAt).x) < abs(before.angles(of: $1, by: \.drawnAt).x) }.prefix(2)
            let angle = nearby.map { before.angles(of: $0, by: \.drawnAt).x }.reduce(0, +) / 2 * .pi / 180 + before.facing
            let radius = nearby.reduce(0.0) { (sum: Double, id) in
                let offset = before.windows[id]!.drawnAt - before.eye
                return sum + (offset.x * offset.x + offset.z * offset.z).squareRoot()
            } / 2
            let rowHeight = nearby.map { before.windows[$0]!.place.y }.reduce(0, +) / 2
            let over = SIMD3(before.eye.x + radius * sin(angle), rowHeight, before.eye.z - radius * cos(angle))
            let way = SIMD3<Float>(over - start)
            // The synthetic pinch takes panel-local coordinates. RealityKit applies the panel's
            // drawn scale when it converts the ray to world space.
            let bar = [Float(0), -Float(Self.ownSize.y) / 2 / 1360 - 0.012]
            func hand(_ moved: SIMD3<Float>, seconds: Double) {
                space.pinch(.init(window: held, at: bar, moved: [moved.x, moved.y, moved.z]))
                RunLoop.current.run(until: Date().addingTimeInterval(seconds))
            }
            space.pinch(.init(window: held, at: bar, moved: [0, 0, 0]))
            wait("the held window's bar to be pinched", for: 10) {
                self.space.report?.pinched == "chat-grab-handle-\(held)"
                    && self.space.report?.windows.first { $0.key == held }?.isDragged == true
            }
            hand(way, seconds: Double(simd_length(way)) / 0.4 + 2.5)
            let peeking = gaps(try latest(), by: \.drawnAt).min()!
            hand(way, seconds: 4.5)
            let open = try latest(), moved = try aside()
            print("EDGE hold \(name): peeking \(peeking) degrees apart, open \(gaps(open, by: \.drawnAt, of: others + [held]).min()!), the others \(moved) m aside")
            let openGap = gaps(open, by: \.drawnAt, of: others + [held]).min()!
            XCTAssertGreaterThan(openGap, peeking + 0.25, "Holding did not open more room")
            XCTAssertGreaterThan(openGap, 1, "There is no room for it")
            for key in others { XCTAssertLessThan(simd_distance(open.windows[key]!.place, before.windows[key]!.place), 0.001, "\(key)'s own place changed") }

            if name == "full" {
                XCTAssertGreaterThan(others.map { distance($0, in: open) / distance($0, in: before) }.min()!, 1.02,
                                     "The turntable did not go out while the room was open")
                // Lift clear of the close row. A peek can still change its angle without changing its distance.
                let farther = SIMD3<Float>(Float(0.4 * sin(angle)), 0.9, Float(-0.4 * cos(angle)))
                hand(way + farther, seconds: 4.5)
                let closed = try latest()
                for id in others {
                    XCTAssertEqual(distance(id, in: closed), distance(id, in: before), accuracy: 0.025,
                                   "\(id) did not return to its previous distance")
                    XCTAssertLessThan(simd_distance(closed.windows[id]!.place, before.windows[id]!.place), 0.001,
                                      "\(id)'s own place changed when the room closed")
                }
            } else {
                hand(way + [0, 0.5, 0], seconds: 3.5)
                XCTAssertLessThan(try aside(), 0.6 * moved, "The room did not close")
            }
            hand(way, seconds: 0)
            wait("the room to reopen after the held window moved back", for: 20) {
                guard let scene = self.space.seen.last,
                      let current = scene.windows[held], let previous = open.windows[held],
                      simd_distance(current.drawnAt, previous.drawnAt) < 0.03 else { return false }
                return self.gaps(scene, by: \.drawnAt, of: others + [held]).allSatisfy { $0 > 1 }
            }
            space.pinch(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(3))
            let put = try latest()
            XCTAssertGreaterThan(gaps(put, by: \.drawnAt, of: others + [held]).min()!, 1, "The room closed as it was let go")
            if name == "three" {
                for (key, window) in put.windows { XCTAssertLessThan(simd_distance(window.drawnAt, window.place), 0.003, "\(key) is only there for now") }
            }
            let center = SIMD3(before.eye.x, before.level, before.eye.z)
            let out = others.map { simd_distance(put.windows[$0]!.place, center) / simd_distance(before.windows[$0]!.place, center) }
            print("EDGE hold \(name): the row ended \(out.min()!) to \(out.max()!) times as far away")
            if name == "full" { XCTAssertGreaterThan(out.min()!, 1.02, "The turntable did not go out") }
            XCTAssertEqual(app.state, .runningForeground)
        }
    }

    func testDepthStopsForWindowBarAndGatherDragAndCoast() throws {
        let height = try eyeHeight()
        for gather in [false, true] {
            launch([[0, 0]], height: height, depthTarget: 130,
                   environment: ["TUNER_UITEST_GATHER_DRAG": server.url("/hands").absoluteString,
                                 "TUNER_UITEST_HEAD_LOOK": "45"])
            let id = key(0)
            wait("idle Depth to draw the window 130 cm away", for: 15) { self.drawnDistance(id).map { abs($0 - 1.3) < 0.005 } == true }
            if gather {
                space.gather()
                wait("the one-fist gather to keep idle Depth", for: 10) {
                    self.space.report?.isGathering == true && self.space.seen.last?.depthTarget == id
                }
            }
            let bar = Float(Self.ownSize.y / 2 / 1360 + 0.012)
            let grip: [Float] = [0, gather ? -0.08 : -bar]
            // A gather pinch remains a tap until the hand passes its drag threshold.
            let pickup: [Float] = [gather ? 0.055 : 0, 0, 0]
            space.pinch(.init(window: id, at: grip, moved: pickup))
            wait("the held window to return to its anchor", for: 10) {
                let hit = self.space.report?.pinched
                return (gather ? hit?.hasPrefix("gather-grab-") == true : hit == "chat-grab-handle-\(id)")
                    && self.space.report?.windows.first?.isDragged == true
                    && self.space.seen.last?.depthTarget == nil
                    && self.depthTravel(id).map { abs($0) < 0.005 } == true
            }
            let held = try XCTUnwrap(space.seen.last?.windows[id]?.drawnAt)
            let release: [Float] = [pickup[0] + 0.09, 0, 0]
            space.pinch(.init(window: id, at: grip, moved: release, end: "release"))
            wait("motion to coast with no Depth target", for: 10) {
                self.space.report?.windows.first?.isCoasting == true && self.space.seen.last?.depthTarget == nil
                    && self.space.seen.last?.windows[id].map { simd_distance($0.drawnAt, held) > 0.09 } == true
            }
            let coast = try XCTUnwrap(depthTravel(id))
            XCTAssertLessThan(abs(coast), 0.04)
            space.pinch(nil)
            wait("the window coast to finish", for: 15) { self.space.report?.windows.first?.isCoasting == false }
            try lookAtDepthWindow(id)
            wait("ordinary Depth to return after coasting", for: 15) {
                self.space.report?.windows.first?.isCoasting == false && self.space.seen.last?.depthTarget == id
                    && self.drawnDistance(id).map { abs($0 - 1.3) < 0.005 } == true
            }
            print("DEPTH_MOTION UI \(gather ? "gather drag" : "window bar") coast rendered travel \(coast) m, resumed \(try XCTUnwrap(depthTravel(id))) m")
        }
    }

    /// A still release of a window taken while Depth pulled it in leaves it at the height it is drawn.
    /// Depth coming back pulls the panel straight toward the eye, which keeps its elevation as seen
    /// from the eye; only the release itself could change that.
    func testStillReleaseAfterDepthPickupKeepsTheWindowWhereItIsDrawn() throws {
        let height = try eyeHeight()
        for gather in [false, true] {
            launch([[0, 0]], height: height, depthTarget: 115,
                   environment: ["TUNER_UITEST_GATHER_DRAG": server.url("/hands").absoluteString,
                                 "TUNER_UITEST_HEAD_LOOK": "45"])
            let id = key(0)
            wait("idle Depth to draw the window 115 cm away", for: 15) { self.drawnDistance(id).map { abs($0 - 1.15) < 0.005 } == true }
            if gather {
                space.gather()
                wait("the one-fist gather to keep idle Depth", for: 10) {
                    self.space.report?.isGathering == true && self.space.seen.last?.depthTarget == id
                }
            }
            let bar = Float(Self.ownSize.y / 2 / 1360 + 0.012)
            let grip: [Float] = [0, gather ? -0.08 : -bar]
            let pickup: [Float] = [gather ? 0.055 : 0, 0, 0]
            space.pinch(.init(window: id, at: grip, moved: pickup))
            wait("the held window to ease out of Depth", for: 10) {
                self.space.report?.windows.first?.isDragged == true && self.space.seen.last?.depthTarget == nil
                    && self.depthTravel(id).map { abs($0) < 0.005 } == true
            }
            func elevation(_ scene: Seen) -> Double? {
                guard let drawn = scene.windows[id]?.drawnAt else { return nil }
                let offset = drawn - (scene.effectEye ?? scene.eye)
                return atan2(offset.y, hypot(offset.x, offset.z)) * 180 / .pi
            }
            let held = try XCTUnwrap(space.seen.last.flatMap(elevation))
            let heldTime = try XCTUnwrap(space.seen.last).time
            space.pinch(.init(window: id, at: grip, moved: pickup, end: "release"))
            wait("the still release to put the window down without a coast", for: 10) {
                self.space.report?.windows.first.map { !$0.isDragged && !$0.isCoasting } == true
            }
            space.pinch(nil)
            wait("1.5 s of frames after the release", for: 10) {
                (self.space.seen.last?.time ?? 0) > heldTime + 2
            }
            let after = space.seen.filter { $0.time > heldTime }.compactMap(elevation)
            let rise = (after.max() ?? held) - held, fall = (after.min() ?? held) - held
            print(String(format: "PLACE_POP UI %@: drawn elevation %.3f deg held, rose %.3f deg, fell %.3f deg over %d frames",
                         gather ? "gather surface" : "window bar", held, rise, fall, after.count))
            XCTAssertGreaterThan(after.count, 10)
            XCTAssertLessThan(rise, 0.1, "The released window popped up")
            XCTAssertGreaterThan(fall, -0.1, "The released window dropped")
        }
    }

    func testDepthStopsForCarouselGrabAndCoast() throws {
        launch([[0, 0]], height: try eyeHeight(), depthTarget: 130, environment: ["TUNER_UITEST_HEAD_LOOK": "45"])
        let id = key(0)
        wait("idle Depth to draw the window 130 cm away", for: 15) { self.drawnDistance(id).map { abs($0 - 1.3) < 0.005 } == true }
        space.reset()
        space.fists(.init(turn: 0.12, seconds: 0.7))
        wait("the carousel grab", for: 10) {
            self.space.seen.contains { $0.isGrabbed && $0.depthTarget == nil }
        }
        wait("the moving carousel after release", for: 8) {
            self.space.seen.last.map { $0.isMoving && !$0.isGrabbed && $0.depthTarget == nil } == true
        }
        let coast = try XCTUnwrap(depthTravel(id))
        XCTAssertLessThan(abs(coast), 0.04)
        wait("the carousel coast to settle", for: 20) { self.space.seen.last?.isMoving == false }
        try lookAtDepthWindow(id)
        wait("ordinary Depth to return after the carousel settles", for: 20) {
            self.space.seen.last.map { !$0.isMoving && $0.depthTarget == id } == true
                && self.drawnDistance(id).map { abs($0 - 1.3) < 0.005 } == true
        }
        XCTAssertTrue(space.seen.filter { $0.isMoving }.allSatisfy { $0.depthTarget == nil })
        print("DEPTH_MOTION UI carousel coast rendered travel \(coast) m, resumed \(try XCTUnwrap(depthTravel(id))) m")
    }

    private func lookAtDepthWindow(_ id: String) throws {
        let scene = try XCTUnwrap(space.seen.last)
        let offset = try XCTUnwrap(scene.windows[id]).drawnAt - scene.eye
        let yaw = atan2(offset.x, -offset.z) * 180 / .pi
        let pitch = atan2(offset.y, hypot(offset.x, offset.z)) * 180 / .pi
        space.look([Float(-yaw)], pitch: Float(pitch))
    }

    private func drawnDistance(_ id: String) -> Double? {
        guard let scene = space.seen.last, let window = scene.windows[id] else { return nil }
        return simd_distance(window.drawnAt, scene.effectEye ?? scene.eye)
    }

    private func depthTravel(_ id: String) -> Double? {
        guard let scene = space.seen.last, let window = scene.windows[id] else { return nil }
        return simd_distance(window.place, scene.eye) - simd_distance(window.drawnAt, scene.eye)
    }

    /// The room between neighbours of `keys`, or of every window, round to the right from straight behind, in
    /// degrees as seen from the eye, at the sizes they are drawn.
    private func gaps(_ seen: Seen, by place: KeyPath<Seen.Window, SIMD3<Double>>, of keys: [String]? = nil) -> [Double] {
        let spans = (keys ?? Array(seen.windows.keys)).map { key -> (middle: Double, reach: Double) in
            let window = seen.windows[key]!, from = window[keyPath: place] - seen.eye, middle = seen.angles(of: key, by: place).x
            let half = window.size / 1360 / 2 * window.scale, over = hypot(from.x, from.z), tilt = abs(from.y) / simd_length(from)
            let reach = atan2(half.x, over - half.y * tilt) * 180 / .pi
            return (middle, reach)
        }.sorted { $0.middle < $1.middle }
        guard let first = spans.first, let last = spans.last, spans.count > 1 else { return [] }
        return zip(spans, spans.dropFirst()).map { ($1.middle - $1.reach) - ($0.middle + $0.reach) }
            + [(first.middle + 360 - first.reach) - (last.middle + last.reach)]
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
