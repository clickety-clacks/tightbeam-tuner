import XCTest
import simd

/// The Immersive Space's layout in the running app: a page's window opens in front, popping in as
/// the window it covers moves aside; two fists turn the turntable; and the page is dragged over a
/// neighbour, which peeks out beside it, rests while the page does, moves on as it does, and springs
/// back when it leaves. The fists then raise and lower everything and flick it outward, and the page is dragged
/// over a neighbour again, far out. Tile Row then spreads the windows around the user, from there and
/// from windows left in several other ways. Two fists page and turn rows of windows. The Immersive Space's panels are not exposed to UI tests, so the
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

    /// Where the app said its windows were, each time it did.
    private final class Places: @unchecked Sendable {
        struct Place {
            var windows: [String: [Double]]
            var drawn: [String: [Double]]
            /// How large each is drawn, as a share of its size.
            var scales: [String: Double]
            /// The eye's place, and the azimuth it faces.
            var eye: [Double]
            /// The window keys of each row, lowest first.
            var rows: [Set<String>]
            /// Whether the turntable still moves by itself or the fists hold it.
            var isMoving: Bool
            /// In seconds, on the app's clock.
            var time: Double
            /// The height of the level rows rest at.
            var level: Double
            /// The middle of the agent bar's field.
            var bar: [Double]
            /// The middle of the bottom edge of the agent bar's field, then that edge's elevation in degrees,
            /// from level and from straight ahead of the head the flags are drawn on.
            var barBottom: [Double]
            /// Each indicator in sight: its center, where its point grows from, the point's tip, and the
            /// lower left and upper right corners of its body, followed by its layout angles in degrees.
            var indicators: [String: [Double]]
            var gaps: [String: [Double]]
            var visibleGap: String?
            var visibleEdge: String?
            var crosshair: [String: [Double]]
            var indicatorOpacity: [String: Double]
            var forward: [Double]
        }

        private let lock = NSLock()
        private var places: [Place] = []

        func reset() { lock.withLock { places = [] } }
        func add(_ query: [String: String]) {
            func read(_ name: String) -> [String: [Double]]? {
                try? JSONDecoder().decode([String: [Double]].self, from: Data((query[name] ?? "").utf8))
            }
            guard let windows = read("windows"), let drawn = read("drawn"), let eye = read("eye")?["eye"] else { return }
            let rows = (query["rows"] ?? "").split(separator: ",").map { Set($0.split(separator: " ").map(String.init)) }
            let time = query["time"].flatMap(Double.init) ?? 0, level = query["level"].flatMap(Double.init) ?? 0
            lock.withLock {
                places.append(Place(
                    windows: windows, drawn: drawn, scales: (read("scales") ?? [:]).compactMapValues(\.first), eye: eye, rows: rows, isMoving: query["moving"] == "true", time: time, level: level,
                    bar: read("bar")?["bar"] ?? [], barBottom: read("barBottom")?["barBottom"] ?? [],
                    indicators: read("indicators") ?? [:],
                    gaps: read("gaps") ?? [:],
                    visibleGap: query["visibleGap"],
                    visibleEdge: query["visibleEdge"],
                    crosshair: read("crosshair") ?? [:],
                    indicatorOpacity: (read("indicatorOpacity") ?? [:]).compactMapValues(\.first),
                    forward: read("forward")?["forward"] ?? []
                ))
                places.sort { $0.time < $1.time }
            }
        }

        /// Every report since the last `reset`.
        var all: [Place] { lock.withLock { places } }

        /// The last report, once nothing moves.
        var resting: Place? {
            let latest = lock.withLock { places }.suffix(2)
            guard latest.count == 2, let last = latest.last, let first = latest.first, !last.windows.isEmpty, !last.isMoving,
                  last.windows == first.windows, last.drawn == first.drawn else { return nil }
            return last
        }
    }

    /// Presses the space's buttons by name, through the app (`UITestControls`).
    private final class Buttons: @unchecked Sendable {
        private struct Step: Encodable {
            var number = 0
            var press: String?
            var fists: Fists?
            var tap: String?
            var look: [Float]?
            var lookOffset: [Float]?
            var safeArea: [Double]?
            var indicatorAppearance: [Double]?
            var lookPitch: Float?
            var place: Placement?
            var forwardHysteresis: Double?
            var dragBar: [Float]?
            var dragBarCircle: Bool?
            var removeDefaults: [String]?
            var paste: String?
        }

        /// A two-fist grab that moves at a steady pace for `seconds`, holds still and lets go
        /// (`UITestLayoutScript.Move`): meters up, and radians round to the left.
        struct Fists: Encodable {
            var lift = 0.0, turn = 0.0, spread = 1.0, seconds: Double, hold = 0.0
        }

        struct Placement: Encodable {
            var window: String
            var x: Float, y: Float, z: Float
        }

        private struct Report: Decodable {
            var done: Int
            var found: Bool
            var buttons: [String]
            var keyboard: String?
            var fields: [String: String]?
            var indicatorDots: [String: String]?
        }

        private let lock = NSLock()
        private var step = Step()
        private var report: Report?

        func reset() { lock.withLock { (step, report) = (Step(), nil) } }
        func shows(_ name: String) -> Bool { lock.withLock { report?.buttons.contains(name) ?? false } }
        var floorResetFailure: String? { lock.withLock { report?.buttons.first { $0.hasPrefix("Floor ring reset failed:") } } }
        func press(_ name: String) { lock.withLock { step = Step(number: step.number + 1, press: name) } }
        func move(_ fists: Fists) { lock.withLock { step = Step(number: step.number + 1, fists: fists) } }
        /// Taps a window's off-screen indicator.
        func tap(_ window: String) { lock.withLock { step = Step(number: step.number + 1, tap: window) } }
        func look(_ degreesLeft: Float, offset: [Float]? = nil) {
            lock.withLock { step = Step(number: step.number + 1, look: [degreesLeft], lookOffset: offset) }
        }
        func pitch(_ degrees: Float) { lock.withLock { step = Step(number: step.number + 1, lookPitch: degrees) } }
        func place(_ placement: Placement) { lock.withLock { step = Step(number: step.number + 1, place: placement) } }
        /// Stores Forward hysteresis in seconds as Settings does, live; zero clears it.
        func setForwardHysteresis(_ seconds: Double) {
            lock.withLock { step = Step(number: step.number + 1, forwardHysteresis: seconds) }
        }
        /// Carries the Agent Bar by `delta` meters, as a hand holding it would.
        func dragBar(_ delta: [Float], circle: Bool = false) {
            lock.withLock { step = Step(number: step.number + 1, dragBar: delta, dragBarCircle: circle) }
        }
        /// Puts `text` in the field that has the keyboard, in place of what it holds.
        func paste(_ text: String) { lock.withLock { step = Step(number: step.number + 1, paste: text) } }
        /// The field that has the keyboard, by its placeholder.
        var keyboard: String? { lock.withLock { report?.keyboard } }
        /// The decision-request dot's color on each off-screen indicator showing one, by window key.
        var indicatorDots: [String: String]? { lock.withLock { report?.indicatorDots } }
        /// What the field with this placeholder holds.
        func field(_ name: String) -> String? { lock.withLock { report?.fields?[name] } }
        func removeDefaults(_ keys: [String]) { lock.withLock { step = Step(number: step.number + 1, removeDefaults: keys) } }
        /// Sets how far out the indicators stand, as Settings does: top, bottom and sides in degrees.
        func setSafeArea(_ angles: [Double]) { lock.withLock { step = Step(number: step.number + 1, safeArea: angles) } }
        func setIndicatorAppearance(horizontal: Double, vertical: Double) {
            lock.withLock { step = Step(number: step.number + 1, indicatorAppearance: [horizontal, vertical]) }
        }
        var isPressed: Bool { lock.withLock { report.map { $0.done == step.number && $0.found } ?? false } }

        func answer(_ state: String) -> String {
            lock.withLock {
                report = try? JSONDecoder().decode(Report.self, from: Data(state.utf8))
                return String(decoding: (try? JSONEncoder().encode(step)) ?? Data(), as: UTF8.self)
            }
        }
    }

    private let buttons = Buttons()
    private let places = Places()
    /// The fixture Chat's decision-request pills, change stream and agents, for a launch that follows it.
    private let pills = UITestDecisionPills()
    private let changes = ChangeFeed()
    private let roster = FixtureRoster()
    private static let amber = UITestDecisionPills.Pill(token: "amber", light: "#B7791F", dark: "#F6C35B")

    private final class FixtureRoster: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        func set(_ names: [String]) { lock.withLock { self.names = names } }
        var body: String {
            let agents = lock.withLock { names }.enumerated().map { index, name in
                ["sessionKey": index == 0 ? "s_uitest" : "s_uitest\(index + 1)", "displayName": name, "archetype": "generic", "host": "one"]
            }
            return String(decoding: try! JSONSerialization.data(withJSONObject: ["agents": agents, "incompleteCount": 0]), as: UTF8.self)
        }
    }
    private static let agents = ["Layout Second Agent", "Layout Third Agent"]

    override func setUp() async throws {
        continueAfterFailure = false
        server = try await PageServer.start(
            pages: [
                "/chat": UITestChat.page,
                "/page": "<!doctype html><html><head><title>Opened Page</title>\(UITestChat.style)</head><body><h1>Opened page</h1></body></html>",
            ],
            routes: pills.routes.merging([
                "/chat-config.json": { _ in PageServer.Response(body: #"{"gateway":"http://127.0.0.1:9","sessionKey":"s_uitest","principalKey":"tester"}"#) },
                "/__chat/api/tuner/roster": { [roster] _ in PageServer.Response(body: roster.body) },
                "/controls": { [buttons] in PageServer.Response(body: buttons.answer($0.query["state"] ?? "")) },
                "/layout-report": { [report, reported] request in
                    report.set(request.query)
                    reported.fulfill()
                    return PageServer.Response(body: "")
                },
                "/windows": { [places] request in
                    places.add(request.query)
                    return PageServer.Response(body: "")
                },
            ]) { _, test in test },
            changes: changes
        )
    }

    /// Preferences a test stored in the app, forgotten when it ends, even after a failure, so they
    /// cannot reach the tests after it.
    private var defaultsToForget: [String] = []

    override func tearDown() async throws {
        if !defaultsToForget.isEmpty, app?.state == .runningForeground {
            buttons.removeDefaults(defaultsToForget)
            let deadline = Date().addingTimeInterval(5)
            while !buttons.isPressed && Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        }
        defaultsToForget = []
        app?.terminate()
        server?.stop()
    }

    /// Not async: a failure in an async test runs the tear-down inside the failed assertion, on the
    /// main actor the test still holds, where this class's async tear-down can never start.
    func testOpeningTurningAndDraggingInImmersive() throws {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_LAYOUT_PAGE"] = server.url("/page").absoluteString
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchEnvironment["TUNER_UITEST_WINDOW_REPORT"] = server.url("/windows").absoluteString
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: Self.agents)
        // Not where earlier tests left these agents' windows: they open around the user.
        app.launchArguments += ["-immersiveChatLayout.v1", "{}", "-immersiveBrowserLayout.v1", "{}"]
        // The chats open at the level before the simulator gives a head pose, 0.25 m lower than it then
        // says the eyes are, and the page opens at eye height. At the usual level, 0.15 m below the eyes,
        // that puts the page exactly a row's spread above the chats, in their row or out of it by a
        // rounding. A level 0.05 m below the eyes puts it 0.3 m above them, well inside their row.
        app.launchArguments += ["-immersiveRows.height", "<plist version=\"1.0\"><real>-0.05</real></plist>", "-immersiveRows.force", "1.5"]
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 20))
        immersive.tap()

        // The script takes 41 seconds.
        wait(for: [reported], timeout: 120)
        for drag in ["near", "far"] {
            func value(_ name: String) throws -> Double { try XCTUnwrap(report["\(drag).\(name)"], "\(drag) \(name)") }
            let peeked = try value("peeked"), shown = try value("stripsShown"), movedOn = try value("movedOn")
            let movedAtRest = try value("movedAtRest"), homeMoved = try value("homeMoved"), left = try value("leftFromStart")
            let startingOffset = try value("drawnFromHomeAtStart")
            print("The neighbour, \(drag): started \(startingOffset) m from home, peeked \(peeked) m out, \(shown) strips in sight, moved \(movedAtRest) m at rest, \(movedOn) m as the page went on, ended \(left) m from its starting place")
            XCTAssertGreaterThan(peeked, 0.05, "V1, V2: the covered neighbour did not peek out, \(drag)")
            XCTAssertGreaterThan(shown, 0.5, "V1: the covered neighbour is all but hidden, \(drag)")
            XCTAssertLessThan(movedAtRest, 0.005, "L2: the neighbour did not rest while the page did, \(drag)")
            XCTAssertGreaterThan(movedOn, 0.05, "V1, V2: the neighbour did not move on with the page, \(drag)")
            XCTAssertLessThan(homeMoved, 0.001, "V3: the neighbour's own place changed, \(drag)")
            XCTAssertLessThan(left, 0.001, "V3: the neighbour did not spring back to where it stood, \(drag)")
        }
        let hands = try XCTUnwrap(report["lift.hands"]), windows = try XCTUnwrap(report["lift.windows"])
        print("The fists went \(hands) m up and the windows \(windows) m")
        XCTAssertEqual(windows, hands * 16 / 9, accuracy: 0.005, "T7: the windows do not go 16/9 as far up as the fists")
        // The turntable has been turned, raised and pushed out to three times as far. Every window kept
        // its height, so the page, a little above the chats, is still in their row.
        try checkTileRow("after the fists", inRow: 4)
        XCTAssertEqual(app.state, .runningForeground)
    }

    // MARK: - Tile Row

    /// A window `distance` meters from the eye, `azimuth` degrees to the right of straight ahead and
    /// `elevation` degrees up, `size` points across.
    private struct Left {
        var azimuth: Double, elevation: Double, distance: Double
        var size: [Double] = [680, 760]

        init(azimuth: Double, elevation: Double, distance: Double, size: [Double] = [680, 760]) {
            (self.azimuth, self.elevation, self.distance, self.size) = (azimuth, elevation, distance, size)
        }

        /// Its middle `up` meters above the eye, `away` meters off over the floor.
        init(_ azimuth: Double, up: Double, away: Double = 1.55, size: [Double] = [680, 760]) {
            self.init(azimuth: azimuth, elevation: atan2(up, away) * 180 / .pi, distance: hypot(up, away), size: size)
        }
    }

    func testCrosshairUsesTheDisplayedSurfacesAndPersists() throws {
        let headLook = ["TUNER_UITEST_HEAD_LOOK": "55"]
        let settings = Self.usualScalingSettings + ["-immersiveHeadStability.deadZone", "6"]
        launchTileRow(chats: [Left(0, up: 0)], around: [0, 1.4, 0, 0], every: 0.2,
                      environment: headLook, scalingSettings: settings)
        XCTAssertTrue(waitFor(timeout: 45) { self.places.resting != nil })
        let first = try XCTUnwrap(places.resting)
        XCTAssertTrue(first.crosshair.isEmpty)

        func press(_ name: String) {
            XCTAssertTrue(waitFor(timeout: 20) { self.buttons.shows(name) }, "Missing \(name)")
            buttons.press(name)
            XCTAssertTrue(waitFor(timeout: 10) { self.buttons.isPressed }, "Could not press \(name)")
        }

        func vector(_ values: [Double]?) throws -> SIMD3<Double> {
            let xyz = try XCTUnwrap(values)
            XCTAssertEqual(xyz.count, 3)
            return SIMD3(xyz[0], xyz[1], xyz[2])
        }

        func check(_ kind: String) throws -> Places.Place {
            XCTAssertTrue(waitFor(timeout: 25) { self.places.all.last?.crosshair[kind] != nil }, "Missing \(kind) crosshair")
            let place = try XCTUnwrap(places.all.last)
            let cursor = place.crosshair
            let eye = try vector(cursor["eye"])
            let direction = simd_normalize(try vector(cursor["ray"]))
            let hit = try vector(cursor[kind])
            let drawn = try vector(cursor["position"])
            XCTAssertLessThan(simd_length(simd_cross(direction, hit - eye)), 0.001)
            XCTAssertLessThan(simd_length(hit - drawn - 0.003 * direction), 0.001)
            XCTAssertEqual(cursor["input"], [0])
            return place
        }

        func capture(_ name: String) {
            print("CROSSHAIR SHOT \(name)")
            RunLoop.current.run(until: Date().addingTimeInterval(6))
        }

        press("Open Agent Search")
        press("Menu")
        press("Crosshair Off")
        let window = try check("window")
        capture("window")

        buttons.look(2, offset: [0.01, 0, 0])
        XCTAssertTrue(waitFor(timeout: 15) {
            guard let last = self.places.all.last else { return false }
            return abs(last.eye[3] - window.eye[3]) > 1.5 * .pi / 180
                && abs(last.eye[0] - window.eye[0]) > 0.008
        })
        let smallTurn = try check("window")
        XCTAssertLessThan(simd_distance(try vector(window.crosshair["eye"]), try vector(smallTurn.crosshair["eye"])), 0.001)
        XCTAssertLessThan(simd_distance(try vector(window.crosshair["ray"]), try vector(smallTurn.crosshair["ray"])), 0.001)
        XCTAssertLessThan(simd_distance(try vector(window.crosshair["position"]), try vector(smallTurn.crosshair["position"])), 0.002)
        capture("stabilized")

        buttons.look(60, offset: [0, 0, 0])
        let empty = try check("empty")
        XCTAssertEqual(simd_distance(try vector(empty.crosshair["eye"]), try vector(empty.crosshair["empty"])),
                       1.55, accuracy: 0.002)
        capture("empty")

        let fixedFootprint = ["-immersiveEdgeScaling.sidewaysEndpoint", "100", "-immersiveEdgeScaling.upDownEndpoint", "100",
                              "-immersiveEdgeScaling.depthEnabled", "NO", "-immersiveHeadStability.deadZone", "0"]
        launchTileRow(chats: [-155, -111, -67, -23, 31, 75, 119, 163].map { Left($0, up: 0) },
                      around: first.eye, every: 0.2, environment: headLook, scalingSettings: fixedFootprint)
        let gap = try check("gap")
        XCTAssertNotNil(gap.visibleGap)
        capture("gap")
        // This is the existing gap action, with the cursor enabled.
        _ = try closeMarkedGap()

        let openRow = [-68, -43, -18, 18, 43, 68].map { Left($0, up: 0) } + [Left(48, up: 0.85)]
        launchTileRow(chats: openRow, around: first.eye, every: 0.2,
                      environment: ["TUNER_UITEST_HEAD_LOOK": "65"], scalingSettings: fixedFootprint)
        XCTAssertTrue(waitFor(timeout: 45) { self.places.resting?.visibleGap != nil })
        buttons.look(86)
        let tile = try check("tile")
        XCTAssertNotNil(tile.visibleEdge)
        capture("tile")

        buttons.look(0)
        press("Open Agent Search")
        press("Menu")
        press("Crosshair On")
        XCTAssertTrue(waitFor(timeout: 15) { self.places.all.last?.crosshair.isEmpty == true })
    }

    func testRowGapCloserMarksTheGapAndMovesOnlyItsRow() throws {
        launchTileRow(chats: [Left(0, up: 0)], around: [0, 1.4, 0, 0])
        XCTAssertTrue(waitFor(timeout: 60) { self.places.resting != nil })
        let eye = try XCTUnwrap(places.resting).eye
        let fixedFootprint = ["-immersiveEdgeScaling.sidewaysEndpoint", "100", "-immersiveEdgeScaling.upDownEndpoint", "100", "-immersiveEdgeScaling.depthEnabled", "NO"]
        let degrees = 180 / Double.pi

        launchTileRow(chats: [-155, -111, -67, -23, 31, 75, 119, 163].map { Left($0, up: 0) },
                      around: eye, environment: ["TUNER_UITEST_HEAD_LOOK": "55"], scalingSettings: fixedFootprint)
        let fullMarker = "s_uitest4 s_uitest5"
        XCTAssertTrue(waitFor(timeout: 60) {
            guard let scene = self.places.resting else { return false }
            return scene.visibleGap == fullMarker && scene.scales.count == 8 && scene.scales.values.allSatisfy { abs($0 - 1) < 0.0001 }
        })
        buttons.look(-31)
        XCTAssertTrue(waitFor(timeout: 15) {
            guard let scene = self.places.resting else { return false }
            return scene.gaps[fullMarker] != nil && scene.visibleGap == nil
        }, "The window along the ray must take priority over the gap")
        buttons.look(-4)
        XCTAssertTrue(waitFor(timeout: 15) { self.places.resting?.visibleGap == fullMarker })
        sleep(3)
        let fullBefore = try XCTUnwrap(places.resting)
        XCTAssertNil(fullBefore.visibleEdge)
        let full = try XCTUnwrap(fullBefore.gaps[fullMarker])
        XCTAssertEqual(Set(fullBefore.gaps.keys), [fullMarker])
        let order = ["s_uitest"] + (2...8).map { "s_uitest\($0)" }
        let pairs = zip(order, Array(order.dropFirst()) + [order[0]])
        let beforeGaps = try pairs.map { try gapPadding($0, $1, in: fullBefore) }
        let fullAfter = try closeMarkedGap()
        XCTAssertNil(fullAfter.visibleGap)
        let afterGaps = try pairs.map { try gapPadding($0, $1, in: fullAfter) }
        let share = (beforeGaps[3] - afterGaps[3]) / 7
        print("GAP CLOSER full row: before \(beforeGaps), after \(afterGaps), equal share \(share)°")
        XCTAssertGreaterThan(share, 0)
        for index in beforeGaps.indices {
            if index == 3 {
                XCTAssertEqual(afterGaps[index], full[1] * degrees, accuracy: 0.2)
            } else {
                XCTAssertEqual(afterGaps[index] - beforeGaps[index], share, accuracy: 0.2)
            }
        }
        for id in order {
            let old = offset(try XCTUnwrap(fullBefore.windows[id]), in: fullBefore)
            let new = offset(try XCTUnwrap(fullAfter.windows[id]), in: fullAfter)
            XCTAssertEqual(old.y, new.y, accuracy: 0.002)
            XCTAssertEqual(hypot(old.x, old.z), hypot(new.x, new.z), accuracy: 0.002)
        }
        sleep(3)

        launchTileRow(chats: [-31, -5, 36].map { Left($0, up: 0) }, around: eye, scalingSettings: fixedFootprint)
        let tripleMarker = "s_uitest2 s_uitest3"
        XCTAssertTrue(waitFor(timeout: 60) { self.places.resting?.gaps[tripleMarker] != nil })
        let triple = try XCTUnwrap(places.resting)
        let reference = try gapPadding("s_uitest", "s_uitest2", in: triple)
        XCTAssertEqual(Set(triple.gaps.keys), [tripleMarker])
        XCTAssertEqual(try XCTUnwrap(triple.gaps[tripleMarker]?[1]) * degrees, reference, accuracy: 0.2)
        let tripleAfter = try closeMarkedGap()
        XCTAssertEqual(try gapPadding("s_uitest2", "s_uitest3", in: tripleAfter), reference, accuracy: 0.2)
        print("GAP CLOSER three windows: reference \(reference)°")

        launchTileRow(chats: [-23, 23].map { Left($0, up: 0) }, around: eye, scalingSettings: fixedFootprint)
        XCTAssertTrue(waitFor(timeout: 60) { self.places.resting?.rows.first?.count == 2 })
        let two = try XCTUnwrap(places.resting)
        XCTAssertTrue(two.gaps.isEmpty)
        print("GAP CLOSER two windows: \(try gapPadding("s_uitest", "s_uitest2", in: two))° and no marker")
        sleep(3)

        // An eligible gap too narrow for the word still has its outline.
        launchTileRow(chats: [-31.5, -11.75, 11.75].map { Left($0, up: 0, size: [550, 760]) },
                      around: eye, scalingSettings: fixedFootprint)
        XCTAssertTrue(waitFor(timeout: 60) { self.places.resting?.visibleGap == tripleMarker })
        print("GAP CLOSER narrow label fixture ready")
        sleep(3)

        _ = try checkPartialRowGap(around: eye, settings: fixedFootprint, label: "fixed footprint")
        let scaling = [
            "-immersiveEdgeScaling.sidewaysEndpoint", "90", "-immersiveEdgeScaling.upDownEndpoint", "75",
        ]
        let neutral = try checkPartialRowGap(around: eye, settings: scaling + ["-immersiveEdgeScaling.depthEnabled", "NO"],
                                            label: "with scaling", shifted: true)
        let focused = try checkPartialRowGap(
            around: eye, settings: scaling + ["-immersiveEdgeScaling.depthEnabled", "YES", "-immersiveEdgeScaling.depthTarget", "140"],
            label: "with scaling and depth", shifted: true, depthTarget: 1.4
        )
        for (id, before) in neutral {
            for (a, b) in zip(before, try XCTUnwrap(focused[id])) {
                XCTAssertEqual(a, b, accuracy: 0.002, "\(id): temporary Depth travel changed the saved anchor")
            }
        }
    }

    func testRowMarkersTileTheirRowAndDistinguishTapHoldAndCancellation() throws {
        launchTileRow(chats: [Left(0, up: 0)], around: [0, 1.4, 0, 0])
        XCTAssertTrue(waitFor(timeout: 60) { self.places.resting != nil })
        let eye = try XCTUnwrap(places.resting).eye
        let layout = [-68, -43, -18, 18, 43, 68].map { Left($0, up: 0) } + [Left(48, up: 0.85)]
        let fixed = ["-immersiveEdgeScaling.sidewaysEndpoint", "100", "-immersiveEdgeScaling.upDownEndpoint", "100",
                     "-immersiveEdgeScaling.depthEnabled", "NO", "-immersiveHeadStability.deadZone", "0"]
        let gap = "s_uitest3 s_uitest4"
        func launch() {
            launchTileRow(chats: layout, around: eye, every: 0.25,
                          environment: ["TUNER_UITEST_HEAD_LOOK": "65"], scalingSettings: fixed)
            XCTAssertTrue(waitFor(timeout: 60) { self.places.resting?.visibleGap == gap })
        }
        func press(_ step: String) {
            buttons.press(step)
            XCTAssertTrue(waitFor(timeout: 15) { self.buttons.isPressed })
        }
        func tiled(from original: Places.Place) throws -> Places.Place {
            XCTAssertTrue(waitFor(timeout: 30) {
                guard let scene = self.places.resting else { return false }
                return scene.windows["s_uitest4"] != original.windows["s_uitest4"]
            })
            let current = try XCTUnwrap(places.resting)
            XCTAssertEqual(current.windows["s_uitest7"], original.windows["s_uitest7"])
            XCTAssertEqual(current.rows, original.rows)
            return current
        }

        launch()
        for (angle, end) in [(86 as Float, "s_uitest"), (-86, "s_uitest6")] {
            buttons.look(angle)
            XCTAssertTrue(waitFor(timeout: 20) { self.places.resting?.visibleEdge == end })
            print("ROW MARKERS edge \(end) visible")
            sleep(2)
        }
        let edgeBefore = try XCTUnwrap(places.resting)
        press("Begin row marker press")
        press("Release row marker press")
        _ = try tiled(from: edgeBefore)

        launch()
        let before = try XCTUnwrap(places.resting)
        press("Begin row marker press")
        press("Grow row marker hold")
        print("ROW MARKERS growing")
        sleep(3)
        press("Release row marker press")
        sleep(2)
        XCTAssertEqual(places.resting?.windows, before.windows)
        XCTAssertEqual(places.resting?.visibleGap, gap)
        print("ROW MARKERS cancelled")
        sleep(2)
        press("Begin row marker press")
        press("Grow row marker hold")
        sleep(2)
        press("Complete row marker hold")
        let afterHold = try tiled(from: before)
        print("ROW MARKERS tiled")
        press("Release row marker press")
        sleep(2)
        XCTAssertEqual(places.resting?.windows, afterHold.windows)

        launch()
        let beforeQuick = try XCTUnwrap(places.resting)
        press("Begin row marker press")
        press("Release row marker press")
        XCTAssertTrue(waitFor(timeout: 15) { self.places.resting?.gaps[gap] == nil && self.places.resting != nil })
        let afterQuick = try XCTUnwrap(places.resting)
        XCTAssertEqual(afterQuick.windows["s_uitest3"], beforeQuick.windows["s_uitest3"])
        XCTAssertEqual(afterQuick.windows["s_uitest7"], beforeQuick.windows["s_uitest7"])
        XCTAssertNotEqual(afterQuick.windows["s_uitest4"], beforeQuick.windows["s_uitest4"])
        print("ROW MARKERS quick close")
    }

    func testEdgeAndHeldGapTileTheAddressedRowAroundGeneralForward() throws {
        launchTileRow(chats: [Left(0, up: 0)], around: [0, 1.4, 0, 0])
        XCTAssertTrue(waitFor(timeout: 30) { self.places.resting != nil })
        let eye = try XCTUnwrap(places.resting).eye
        let layout = [-68, -43, -18, 18, 43, 68].map { Left($0, up: 0) } + [Left(48, up: 0.85)]
        let fixed = ["-immersiveEdgeScaling.sidewaysEndpoint", "100", "-immersiveEdgeScaling.upDownEndpoint", "100",
                     "-immersiveEdgeScaling.depthEnabled", "NO", "-immersiveHeadStability.deadZone", "0",
                     "-immersiveForwardHysteresis", "8"]
        let gap = "s_uitest3 s_uitest4"
        func press(_ step: String) {
            buttons.press(step)
            XCTAssertTrue(waitFor(timeout: 5) { self.buttons.isPressed }, step)
        }
        func angularDistance(_ a: Double, _ b: Double) -> Double { abs(remainder(a - b, 2 * .pi)) }
        for operation in ["edge", "hold"] {
            launchTileRow(chats: layout, around: eye, every: 0.12,
                          environment: ["TUNER_UITEST_HEAD_LOOK": "65"], scalingSettings: fixed)
            XCTAssertTrue(waitFor(timeout: 30) {
                self.places.resting.map { $0.visibleGap == gap && !$0.forward.isEmpty } == true
            })
            if operation == "hold" {
                buttons.look(-44)
                XCTAssertTrue(waitFor(timeout: 15) {
                    guard let p = self.places.all.last, let forward = p.forward.first else { return false }
                    return abs(forward) > 0.6 && angularDistance(forward, p.eye[3]) < 0.06
                })
            }
            let expected = try XCTUnwrap(places.all.last?.forward.first)
            let lookDegreesLeft: Float = operation == "edge" ? -86 : 0
            let targetYaw = -Double(lookDegreesLeft) * .pi / 180
            buttons.look(lookDegreesLeft)
            XCTAssertTrue(waitFor(timeout: 8) {
                guard let p = self.places.all.last,
                      angularDistance(p.eye[3], targetYaw) < 0.035 else { return false }
                return operation == "edge" ? p.visibleEdge == "s_uitest6" : p.visibleGap == gap
            }, "Marker missing after \(operation) glance. Eye \(places.all.last?.eye ?? []), edge \(places.all.last?.visibleEdge ?? "none"), gap \(places.all.last?.visibleGap ?? "none")")
            let before = try XCTUnwrap(places.all.last)
            XCTAssertGreaterThan(angularDistance(expected, before.eye[3]), 0.6)
            XCTAssertLessThan(angularDistance(expected, try XCTUnwrap(before.forward.first)), 0.08)
            press("Begin row marker press")
            press(operation == "edge" ? "Release row marker press" : "Complete row marker hold")
            XCTAssertTrue(waitFor(timeout: 10) {
                self.places.resting.map { $0.windows["s_uitest4"] != before.windows["s_uitest4"] } == true
            })
            let after = try XCTUnwrap(places.resting)
            var center = SIMD2<Double>.zero
            for (id, w) in after.windows where id != "s_uitest7" {
                let r = SIMD2(w[0] - after.eye[0], after.eye[2] - w[2])
                center += simd_normalize(r)
            }
            let yaw = atan2(center.x, center.y)
            XCTAssertLessThan(angularDistance(yaw, expected), 0.08)
            XCTAssertEqual(after.windows["s_uitest7"], before.windows["s_uitest7"])
            XCTAssertEqual(after.rows, before.rows)
            print("FORWARD JOIN \(operation) raw=\(before.eye[3]) expected=\(expected) tiled=\(yaw) rows=\(after.rows)")
        }
    }

    /// `depthTarget` is the distance from the eye the window looked at is drawn, with Depth on.
    private func checkPartialRowGap(
        around eye: [Double], settings: [String], label: String, shifted: Bool = false, depthTarget: Double? = nil
    ) throws -> [String: [Double]] {
        let selected = "s_uitest3 s_uitest4", degrees = 180 / Double.pi
        launchTileRow(chats: [-68, -43, -18, 18, 43, 68].map { Left($0 + (shifted ? 18 : 0), up: 0) } + [Left(48, up: 0.85)],
                      around: eye, scalingSettings: settings)
        XCTAssertTrue(waitFor(timeout: 60) { self.places.resting?.gaps[selected] != nil })
        if label == "fixed footprint" {
            XCTAssertTrue(waitFor(timeout: 15) { self.places.resting?.visibleGap == selected })
            print("GAP CLOSER medium label fixture ready")
        }
        let before = try XCTUnwrap(places.resting)
        XCTAssertEqual(Set(before.gaps.keys), [selected], "The unused sector must have no marker")
        let marker = try XCTUnwrap(before.gaps[selected])
        if shifted {
            let own = offset(try XCTUnwrap(before.windows["s_uitest3"]), in: before)
            let shown = offset(try XCTUnwrap(before.drawn["s_uitest3"]), in: before)
            XCTAssertEqual(simd_length(shown), depthTarget ?? simd_length(own), accuracy: 0.01)
            XCTAssertLessThan(try XCTUnwrap(before.scales["s_uitest6"]), 0.99)
        }
        sleep(3)
        let after = try closeMarkedGap()
        XCTAssertEqual(before.rows, after.rows)
        XCTAssertEqual(before.windows["s_uitest7"], after.windows["s_uitest7"], "The higher row moved")
        for (was, now) in zip(try XCTUnwrap(before.drawn["s_uitest7"]), try XCTUnwrap(after.drawn["s_uitest7"])) {
            XCTAssertEqual(was, now, accuracy: 0.002, "The higher row was drawn in a different place")
        }

        let closed = try gapPadding("s_uitest3", "s_uitest4", in: after, saved: true)
        let shown = try gapPadding("s_uitest3", "s_uitest4", in: after)
        let ordinary = try gapPadding("s_uitest4", "s_uitest5", in: after, saved: true)
        print("GAP CLOSER partial row \(label): displayed before \(marker[0] * degrees)°, target \(marker[1] * degrees)°, saved after \(closed)°, displayed after \(shown)°, neighbouring saved \(ordinary)°")
        XCTAssertEqual(closed, marker[1] * degrees, accuracy: 0.2)
        XCTAssertEqual(ordinary, try gapPadding("s_uitest4", "s_uitest5", in: before, saved: true), accuracy: 0.2)
        sleep(3)
        return after.windows
    }

    private func closeMarkedGap() throws -> Places.Place {
        buttons.press("Close and re-tap first marked gap")
        XCTAssertTrue(waitFor(timeout: 10) { self.buttons.isPressed })
        places.reset()
        XCTAssertTrue(waitFor(timeout: 30) { self.places.resting?.gaps.isEmpty == true })
        return try XCTUnwrap(places.resting)
    }

    private func gapPadding(_ a: String, _ b: String, in place: Places.Place, saved: Bool = false) throws -> Double {
        let edges = try [a, b].map { id -> (azimuth: Double, reach: Double) in
            let drawn = try XCTUnwrap((saved ? place.windows : place.drawn)[id])
            let center = offset(drawn, in: place), range = hypot(center.x, center.z)
            let half = try drawn.suffix(2).map { try $0 * XCTUnwrap(place.scales[id]) / 2720 }
            let near = range - half[1] * abs(sin(atan2(center.y, range)))
            return (atan2(center.x, -center.z), atan2(half[0], near))
        }
        let advance = (edges[1].azimuth - edges[0].azimuth + 2 * .pi).truncatingRemainder(dividingBy: 2 * .pi)
        return (advance - edges[1].reach - edges[0].reach) * 180 / .pi
    }

    func testAgentBarFollowsGeneralForwardAndMenuTileRow() throws {
        func launch() {
            launchTileRow(
                chats: [Left(azimuth: 12, elevation: 0, distance: 1.7), Left(azimuth: -20, elevation: 28, distance: 2)],
                around: [0, 1.4, 0, 0], every: 0.12,
                environment: ["TUNER_UITEST_HEAD_LOOK": "720"],
                // The glance, migration and wrap timings here are measured at a 3.5 s dwell.
                rowSettings: Self.usualRowSettings + ["-immersiveForwardHysteresis", "3.5"]
            )
        }
        launch()
        defaultsToForget = ["immersiveHUDOffset.v1"]

        func angle(_ degrees: Double) -> Double { degrees * .pi / 180 }
        func distance(_ a: Double, _ b: Double) -> Double { abs(remainder(a - b, 2 * .pi)) }
        /// The bar's horizontal distance, height and direction from the eye.
        func bar(_ p: Places.Place) -> (radius: Double, height: Double, azimuth: Double) {
            let x = p.bar[0] - p.eye[0], z = p.bar[2] - p.eye[2]
            return (hypot(x, z), p.bar[1] - p.eye[1], atan2(x, -z))
        }
        func sample(_ label: String, timeout: Double = 10, _ predicate: (Places.Place) -> Bool) throws -> Places.Place {
            XCTAssertTrue(waitFor(timeout: timeout) {
                self.places.all.last.map { !$0.forward.isEmpty && $0.bar.count == 3 && predicate($0) } ?? false
            }, label)
            let p = try XCTUnwrap(places.all.last), b = bar(p)
            print("FORWARD \(label) t=\(p.time) eye=\(p.eye) forward=\(p.forward[0]) bar=\(p.bar) radius=\(b.radius) height=\(b.height) azimuth=\(b.azimuth)")
            return p
        }
        func press(_ label: String) {
            XCTAssertTrue(waitFor(timeout: 10) { self.buttons.shows(label) }, label)
            buttons.press(label)
            XCTAssertTrue(waitFor(timeout: 5) { self.buttons.isPressed }, label)
        }
        /// On Forward, at `radius` and `height`, in every sample from `start` to `end`.
        func checkOnForward(_ label: String, from start: Places.Place, to end: Places.Place, radius: Double, height: Double) {
            let samples = places.all.filter { start.time <= $0.time && $0.time <= end.time && !$0.forward.isEmpty && $0.bar.count == 3 }
            XCTAssertFalse(samples.isEmpty, label)
            for p in samples {
                let b = bar(p)
                XCTAssertEqual(b.radius, radius, accuracy: 0.005, "\(label): radius at \(p.time)")
                XCTAssertEqual(b.height, height, accuracy: 0.005, "\(label): height at \(p.time)")
                XCTAssertLessThan(distance(b.azimuth, p.forward[0]), angle(0.5), "\(label): bar off Forward at \(p.time)")
            }
        }

        /// The first report after `time` that meets `predicate`.
        func first(after time: Double, _ predicate: (Places.Place) -> Bool) throws -> Places.Place {
            try XCTUnwrap(places.all.first { $0.time > time && !$0.forward.isEmpty && $0.bar.count == 3 && predicate($0) })
        }

        // Once the head has been tracked for a moment, so the bar is placed from a real pose.
        let start = try sample("initial", timeout: 25) { $0.drawn.count == 2 && $0.time > 1 }
        let front = start.forward[0], home = bar(start)
        XCTAssertLessThan(distance(home.azimuth, front), angle(0.5))

        // Focusing the agent bar exposes its otherwise collapsed Menu.
        press("Open Agent Search")
        press("Menu")
        buttons.look(58)
        let glance = try sample("brief glance") { distance($0.eye[3], front - angle(58)) < angle(3) }
        XCTAssertEqual(distance(glance.forward[0], front), 0, accuracy: angle(1))
        for (was, now) in zip(start.bar, glance.bar) { XCTAssertEqual(was, now, accuracy: 0.002, "A glance moved the bar") }
        press("Tile Row")
        let tiled = try sample("menu tile while glancing") {
            guard let w = $0.windows["s_uitest"] else { return false }
            return distance(atan2(w[0] - $0.eye[0], $0.eye[2] - w[2]), front) < angle(3)
        }
        XCTAssertGreaterThan(distance(tiled.eye[3], tiled.forward[0]), angle(35))

        let easing = try sample("sustained turn easing") {
            let moved = distance($0.forward[0], front)
            return moved > angle(8) && moved < angle(42)
        }
        let settled = try sample("sustained turn settled") { distance($0.forward[0], $0.eye[3]) < angle(3) }
        XCTAssertGreaterThan(settled.time, easing.time)
        checkOnForward("migration", from: start, to: settled, radius: home.radius, height: home.height)

        // Stepping aside carries the bar along on Forward at the same distance and height.
        buttons.look(58, offset: [0.4, 0, -0.3])
        let stepped = try sample("translated head") {
            abs($0.eye[0] - settled.eye[0] - 0.4) < 0.01 && abs($0.eye[2] - settled.eye[2] + 0.3) < 0.01
        }
        XCTAssertLessThan(distance(stepped.forward[0], settled.forward[0]), angle(1))
        checkOnForward("translation", from: settled, to: stepped, radius: home.radius, height: home.height)

        // Turn nearly round, then carry the bar to a new direction, distance and height by hand.
        buttons.look(170)
        let turned = try sample("look toward wrap") { distance($0.eye[3], front - angle(170)) < angle(3) }
        press("Open Agent Search")
        let aim = turned.eye[3] + angle(25), radius = 1.35, height = -0.25
        let goal = [turned.eye[0] + radius * sin(aim), turned.eye[1] + height, turned.eye[2] - radius * cos(aim)]
        let before = try XCTUnwrap(places.all.last)
        buttons.dragBar((0..<3).map { Float(goal[$0] - before.bar[$0]) })
        XCTAssertTrue(waitFor(timeout: 5) { self.buttons.isPressed }, "drag the bar")
        _ = try sample("bar dropped", timeout: 3) { distance($0.forward[0], aim) < angle(1) }
        // The first report at the dropped direction, not the one the wait happened to see.
        let dropped = try first(after: before.time) { distance($0.forward[0], aim) < angle(1) }
        XCTAssertLessThan(dropped.time - before.time, 2, "Dragging sets Forward without a dwell")
        // Forward can reach the aim before the 0.6 s carry ends, so read the landed bar after it.
        _ = try sample("bar landed", timeout: 3) { $0.time > dropped.time + 0.7 }
        let landed = try first(after: dropped.time + 0.7) { _ in true }
        let moved = bar(landed)
        XCTAssertEqual(moved.radius, radius, accuracy: 0.02)
        XCTAssertEqual(moved.height, height, accuracy: 0.02)
        XCTAssertGreaterThan(distance(dropped.forward[0], dropped.eye[3]), angle(20))

        // Facing away from the dropped bar long enough brings it round at its new distance and height.
        let followed = try sample("follows after the drag") { distance($0.forward[0], $0.eye[3]) < angle(3) }
        let left = try first(after: dropped.time) { distance($0.forward[0], aim) > angle(2) }
        XCTAssertGreaterThan(left.time - dropped.time, 3, "Forward left the dragged bar before the dwell")
        checkOnForward("after the drag", from: landed, to: followed, radius: moved.radius, height: moved.height)

        buttons.look(192)
        _ = try sample("look across wrap") { distance($0.eye[3], front - angle(192)) < angle(2) }
        let wrapped = try sample("wrap follows shortest path") {
            distance($0.forward[0], followed.forward[0]) > angle(10) && distance($0.forward[0], $0.eye[3]) < angle(9)
        }
        for p in places.all where followed.time <= p.time && p.time <= wrapped.time {
            XCTAssertLessThan(distance(p.forward[0], followed.forward[0]), angle(24))
        }
        checkOnForward("across the wrap", from: followed, to: wrapped, radius: moved.radius, height: moved.height)

        // The dropped distance and height come back after a relaunch, straight ahead.
        launch()
        let reopened = try sample("relaunched", timeout: 25) { $0.drawn.count == 2 && $0.time > 1 }
        let kept = bar(reopened)
        XCTAssertEqual(kept.radius, moved.radius, accuracy: 0.005)
        XCTAssertEqual(kept.height, moved.height, accuracy: 0.005)
        XCTAssertLessThan(distance(kept.azimuth, reopened.forward[0]), angle(0.5))
    }

    /// The agent bar's field stays at its default spot until it is dragged. Its bottom edge can be
    /// dragged down to the bottom of the safe area, lower or higher than 27 degrees down, and no lower.
    /// Once dragged it keeps to the safe area as that is set, and after a relaunch.
    func testAgentBarFieldStopsAtTheBottomOfTheSafeArea() throws {
        func launch() {
            launchTileRow(chats: [Left(azimuth: 12, elevation: 0, distance: 1.7)], around: [0, 1.4, 0, 0], every: 0.2)
        }
        launch()
        defaultsToForget = ["immersiveHUDOffset.v1", "safeArea.top", "safeArea.bottom", "safeArea.left", "safeArea.right", "safeArea.sides"]
        let pitch = 22 * Double.pi / 180, half = 44 * 0.75 / 2 / 1360.0
        let natural = atan2(-1.1 * sin(pitch) - half, 1.1 * cos(pitch)) * 180 / .pi
        /// The field's horizontal distance from the eye, and its bottom edge's elevation in degrees.
        func field(_ p: Places.Place) -> (radius: Double, bottom: Double) {
            (hypot(p.barBottom[0] - p.eye[0], p.barBottom[2] - p.eye[2]), p.barBottom[3])
        }
        @discardableResult
        func bottom(_ label: String, at elevation: Double, timeout: Double = 10) throws -> Places.Place {
            XCTAssertTrue(waitFor(timeout: timeout) {
                self.places.all.last.map { $0.barBottom.count == 5 && $0.time > 1 && abs($0.barBottom[3] - elevation) < 0.1 } ?? false
            }, "\(label): \(places.all.last?.barBottom ?? [])")
            let p = try XCTUnwrap(places.all.last)
            print("BARFLOOR \(label) t=\(p.time) eye=\(p.eye) bar=\(p.bar) barBottom=\(p.barBottom) radius=\(field(p).radius)")
            return p
        }
        func setSafeArea(_ area: [Double]) {
            buttons.setSafeArea(area)
            XCTAssertTrue(waitFor(timeout: 10) { self.buttons.isPressed }, "\(area)")
        }
        func press(_ label: String) {
            XCTAssertTrue(waitFor(timeout: 10) { self.buttons.shows(label) }, label)
            buttons.press(label)
            XCTAssertTrue(waitFor(timeout: 5) { self.buttons.isPressed }, label)
        }

        // Never dragged, the field stays at its default spot whatever the safe area, even above its bottom.
        try bottom("default safe area", at: natural, timeout: 25)
        setSafeArea([18, 8, 30])
        try bottom("never dragged, bottom 8", at: natural)
        let still = try XCTUnwrap(places.all.last)
        _ = waitFor(timeout: 1.5) { false }
        XCTAssertFalse(places.all.contains { $0.time > still.time && $0.barBottom.count == 5 && abs($0.barBottom[3] - natural) > 0.1 }, "the default spot moved")
        setSafeArea([18, 30, 30])
        let start = try bottom("bottom 30", at: natural)

        // Dragged far down, it stops with the field's bottom edge on the bottom, below the old 27 degrees.
        press("Open Agent Search")
        let before = try XCTUnwrap(places.all.last)
        buttons.dragBar([0, -0.8, 0])
        XCTAssertTrue(waitFor(timeout: 5) { self.buttons.isPressed }, "drag the bar")
        let low = try bottom("dragged down at 30", at: -30)
        XCTAssertEqual(field(low).radius, field(start).radius, accuracy: 0.01)
        _ = waitFor(timeout: 2) { (self.places.all.last?.time ?? 0) > before.time + 2 }
        try bottom("still at 30 after the drag", at: -30)

        // Raised in Settings, the bottom lifts the field at once; lowered again, it comes back down.
        setSafeArea([18, 12, 30])
        let lifted = try bottom("live bottom 12", at: -12)
        XCTAssertEqual(field(lifted).radius, field(low).radius, accuracy: 0.01)
        setSafeArea([18, 30, 30])
        try bottom("live bottom 30 again", at: -30)

        // Dragged far down with a higher bottom, it stops there.
        setSafeArea([18, 20, 30])
        try bottom("live bottom 20", at: -20)
        press("Open Agent Search")
        buttons.dragBar([0, -0.8, 0])
        XCTAssertTrue(waitFor(timeout: 5) { self.buttons.isPressed }, "drag the bar")
        try bottom("dragged down at 20", at: -20)
        setSafeArea([18, 30, 30])
        try bottom("dropped at 20, then bottom 30", at: -20)

        // Dragged to 30 again and relaunched, it comes back there; with a higher bottom, on that.
        setSafeArea([18, 30, 30])
        press("Open Agent Search")
        buttons.dragBar([0, -0.8, 0])
        XCTAssertTrue(waitFor(timeout: 5) { self.buttons.isPressed }, "drag the bar")
        try bottom("dragged down at 30 again", at: -30)
        _ = waitFor(timeout: 2) { false }
        launch()
        try bottom("relaunched at 30", at: -30, timeout: 25)
        setSafeArea([18, 12, 30])
        try bottom("bottom 12 before relaunch", at: -12)
        launch()
        try bottom("relaunched at 12", at: -12, timeout: 25)
    }

    /// The Safe Area tilts up and down with the head, and the bottom flags with it. Looking down, a hand
    /// can carry the agent bar's field down until its bottom edge is on the bottom of the Safe Area where
    /// the bottom flag stands in view, lower than that many degrees below level, and no lower, pinching
    /// the collapsed circle without opening search first. Dropped there, it stays while the head looks
    /// that far down, comes up with the bottom as the head comes up,
    /// goes back where it was dropped as the head looks down again, and keeps to the bottom as that is
    /// set. Matches listed above it do not take it below the bottom, with the head up, level or down.
    /// After a relaunch it is where it was dropped.
    func testAgentBarFieldReachesTheBottomOfTheSafeAreaWhereTheHeadLooks() throws {
        let address = "example.com"
        func launch() {
            // The second chat is far below, so its flag stands on the bottom of the Safe Area. Its
            // agent's name matches the address typed in the search field.
            launchTileRow(
                chats: [Left(azimuth: 12, elevation: 0, distance: 1.7), Left(azimuth: -25, elevation: -80, distance: 1.7)],
                names: ["", "\(address) worker"],
                around: [0, 1.4, 0, 0], every: 0.2, environment: ["TUNER_UITEST_HEAD_LOOK": "720"]
            )
        }
        launch()
        defaultsToForget = ["immersiveHUDOffset.v1", "safeArea.top", "safeArea.bottom", "safeArea.left", "safeArea.right", "safeArea.sides"]
        let flag = "s_uitest2", safeBottom = 20.0
        /// How far up from straight ahead of a head tilted `pitch` degrees up a point is seen, in degrees.
        func seen(_ point: ArraySlice<Double>, from p: Places.Place, pitch: Double) -> Double {
            let point = Array(point), tilt = pitch * .pi / 180, facing = p.eye[3]
            let away = [point[0] - p.eye[0], point[1] - p.eye[1], point[2] - p.eye[2]]
            let up = [-sin(facing) * sin(tilt), cos(tilt), cos(facing) * sin(tilt)]
            let along = zip(away, up).map(*).reduce(0, +)
            return asin(along / sqrt(away.map { $0 * $0 }.reduce(0, +))) * 180 / .pi
        }
        /// Waits for the field's bottom edge to rest `level` degrees up from level and `view` degrees up
        /// from straight ahead of the head the flags are drawn on, which has to be tilted `pitch`.
        @discardableResult
        func bottom(_ label: String, level: Double, view: Double, pitch: Double, timeout: Double = 10) throws -> Places.Place {
            func rests(_ p: Places.Place) -> Bool {
                p.barBottom.count == 5 && p.time > 1 && abs(p.barBottom[3] - level) < 0.25 && abs(p.barBottom[4] - view) < 0.25
            }
            XCTAssertTrue(waitFor(timeout: timeout) {
                let last = self.places.all.suffix(3)
                return last.count == 3 && last.allSatisfy(rests)
            }, "\(label): \(places.all.last?.barBottom ?? [])")
            let p = try XCTUnwrap(places.all.last)
            // The same edge, from where the test itself has the head.
            XCTAssertEqual(seen(p.barBottom.prefix(3), from: p, pitch: pitch), view, accuracy: 0.25, label)
            print("BARVIEW \(label) t=\(p.time) pitch=\(pitch) eye=\(p.eye) barBottom=\(p.barBottom) flag=\(p.indicators[flag] ?? [])")
            return p
        }
        /// The bottom flag stands on the bottom of the Safe Area, `safeBottom` below straight ahead of the
        /// head, and the field's bottom edge is level with the middle of it in view.
        func checkOnTheFlagsLine(_ label: String, _ p: Places.Place, pitch: Double) throws {
            let place = try XCTUnwrap(p.indicators[flag], "\(label): no bottom flag")
            XCTAssertEqual(try XCTUnwrap(place.last), -safeBottom, accuracy: 0.5, "\(label): the flag is off the bottom")
            XCTAssertEqual(seen(place.prefix(3), from: p, pitch: pitch), seen(p.barBottom.prefix(3), from: p, pitch: pitch),
                           accuracy: 0.5, "\(label): the field's bottom edge is off the line the bottom flag stands on")
        }
        func setSafeArea(_ area: [Double]) {
            buttons.setSafeArea(area)
            XCTAssertTrue(waitFor(timeout: 10) { self.buttons.isPressed }, "\(area)")
        }
        func look(_ pitch: Float) {
            buttons.pitch(pitch)
            XCTAssertTrue(waitFor(timeout: 10) { self.buttons.isPressed }, "pitch \(pitch)")
        }
        /// A hand takes the bar by the collapsed circle or by its expanded handle.
        func carry(_ meters: Float, circle: Bool) throws -> Places.Place {
            if circle {
                XCTAssertTrue(waitFor(timeout: 10) { !self.buttons.shows("Menu") },
                              "the bar should be collapsed before the pinch")
            } else {
                buttons.press("Open Agent Search")
                XCTAssertTrue(waitFor(timeout: 5) { self.buttons.isPressed }, "Open Agent Search")
            }
            let before = try XCTUnwrap(places.all.last)
            buttons.dragBar([0, meters, 0], circle: circle)
            XCTAssertTrue(waitFor(timeout: 5) { self.buttons.isPressed }, "drag the Agent Bar")
            return before
        }
        /// Types the address into the search field and waits for its matches to be listed above it.
        func listMatches(afterLookingUpBy pitch: Double) throws -> Places.Place {
            let search = "Search agents or URL"
            XCTAssertTrue(waitFor(timeout: 10) { self.buttons.shows("Open Agent Search") }, "Open Agent Search")
            // The lower Safe Area follows the indicators' pitch spring. Its edge can already be
            // in view while the bar is still moving up. Wait for the followed and tracked views
            // to agree to a fraction of a millimeter at this distance before testing the tap.
            XCTAssertTrue(waitFor(timeout: 10) {
                let samples = self.places.all.suffix(3)
                return samples.count == 3 && samples.allSatisfy { place in
                    place.bar.count == 3 && place.barBottom.count == 5
                        && abs(seen(place.barBottom.prefix(3), from: place, pitch: pitch) - place.barBottom[4]) < 0.025
                }
            }, "the Safe Area pitch spring did not settle before the tap")
            let tapped = try XCTUnwrap(places.all.last)
            buttons.press("Open Agent Search")
            XCTAssertTrue(waitFor(timeout: 10) { self.buttons.keyboard == search }, "the search field did not take the keyboard")
            let focused = try XCTUnwrap(places.all.last)
            XCTAssertTrue(waitFor(timeout: 5) {
                self.places.all.last.map { $0.time > focused.time && $0.bar.count == 3 } ?? false
            }, "no Agent Bar pose after the search field took the keyboard")
            let opened = try XCTUnwrap(places.all.last)
            print("BARVIEW short tap t=\(tapped.time) to \(opened.time) before=\(tapped.bar) after=\(opened.bar)")
            for i in 0..<3 {
                XCTAssertEqual(opened.bar[i], tapped.bar[i], accuracy: 0.002, "the tap moved the bar")
            }
            // The system's keyboard is slow with the first key in a field, and can lose it.
            var arrived = false
            for _ in 0..<3 where !arrived {
                app.typeKey(XCUIKeyboardKey(rawValue: "e"), modifierFlags: [])
                arrived = waitFor(timeout: 3) { self.buttons.field(search) == "e" }
            }
            XCTAssertTrue(arrived, "typing did not reach the search field")
            buttons.paste(address)
            XCTAssertTrue(waitFor(timeout: 10) {
                self.buttons.isPressed && self.buttons.field(search) == address && self.buttons.shows("Open in Browser")
            }, "no matches for \(address)")
            return try XCTUnwrap(places.all.last)
        }

        XCTAssertTrue(waitFor(timeout: 25) { self.places.all.last.map { $0.barBottom.count == 5 && $0.time > 1 } ?? false }, "the bar")
        setSafeArea([18, safeBottom, 45])

        // With a level head, carried far down it stops that many degrees below level.
        _ = try carry(-3, circle: true)
        let level = try bottom("level head, carried down", level: -safeBottom, view: -safeBottom, pitch: 0)
        XCTAssertNotEqual(buttons.keyboard, "Search agents or URL", "the drag should not focus search")
        try checkOnTheFlagsLine("level head", level, pitch: 0)

        // Looking down takes the bottom of the Safe Area and its flag down in the room. The field, still
        // where it was dropped, is now above the middle of the view.
        look(-25)
        let above = try bottom("looking down, before the carry", level: -safeBottom, view: 25 - safeBottom, pitch: -25)
        XCTAssertEqual(try XCTUnwrap(above.indicators[flag]?.last), -safeBottom, accuracy: 0.5, "the flag stays on the bottom")

        // A hand pinches the collapsed circle and carries it far down from there. It never passes the
        // bottom on the way, and stops on it. This drop is the one the relaunch below brings back.
        let before = try carry(-3, circle: true)
        let low = try bottom("looking down, carried down", level: -25 - safeBottom, view: -safeBottom, pitch: -25)
        XCTAssertNotEqual(buttons.keyboard, "Search agents or URL", "the drag should not focus search")
        try checkOnTheFlagsLine("looking down", low, pitch: -25)
        let carried = places.all.filter { $0.time > before.time && $0.barBottom.count == 5 }
        XCTAssertTrue(carried.contains { $0.barBottom[4] < 25 - safeBottom - 1 && $0.time <= low.time }, "no report of the carry")
        XCTAssertFalse(carried.contains { $0.barBottom[4] < -safeBottom - 0.25 }, "the field passed the bottom: \(carried.map { $0.barBottom[4] })")
        let radius = hypot(low.barBottom[0] - low.eye[0], low.barBottom[2] - low.eye[2])
        XCTAssertEqual(radius, hypot(level.barBottom[0] - level.eye[0], level.barBottom[2] - level.eye[2]), accuracy: 0.01)

        // Let go, it stays there.
        _ = waitFor(timeout: 2) { (self.places.all.last?.time ?? 0) > low.time + 2 }
        try bottom("looking down, after the drop", level: -25 - safeBottom, view: -safeBottom, pitch: -25)

        // The head comes up and the bottom brings the field up with it; looking down again, the field is
        // back where it was dropped; looking further down leaves it there, above the bottom.
        look(0)
        try checkOnTheFlagsLine("level again", try bottom("level again", level: -safeBottom, view: -safeBottom, pitch: 0), pitch: 0)
        look(-25)
        try bottom("looking down again", level: -25 - safeBottom, view: -safeBottom, pitch: -25)
        look(-40)
        try bottom("looking further down", level: -25 - safeBottom, view: 15 - safeBottom, pitch: -40)

        // Raised in Settings, the bottom lifts the field at once, as seen; lowered again, it comes back down.
        look(-25)
        try bottom("looking down once more", level: -25 - safeBottom, view: -safeBottom, pitch: -25)
        setSafeArea([18, 12, 45])
        try bottom("live bottom 12, looking down", level: -37, view: -12, pitch: -25)
        setSafeArea([18, safeBottom, 45])
        try bottom("live bottom back, looking down", level: -25 - safeBottom, view: -safeBottom, pitch: -25)

        // Looking up, the bottom has the field up where a list above it ends higher than the top of a
        // level head's view. The top of the view is up there too: the matches are listed and the field
        // stays on the bottom, not below it, and keeps to the bottom as the head comes level and looks
        // down again with them still listed.
        look(45)
        try bottom("looking up", level: 45 - safeBottom, view: -safeBottom, pitch: 45)
        let listed = try listMatches(afterLookingUpBy: 45)
        _ = waitFor(timeout: 4) { (self.places.all.last?.time ?? 0) > listed.time + 3 }
        try bottom("looking up, matches listed", level: 45 - safeBottom, view: -safeBottom, pitch: 45)
        let sinceListed = places.all.filter { $0.time > listed.time && $0.barBottom.count == 5 }
        XCTAssertFalse(sinceListed.contains { $0.barBottom[4] < -safeBottom - 0.25 }, "the matches took the field below the bottom: \(sinceListed.map { $0.barBottom[4] })")
        look(0)
        try bottom("level, matches listed", level: -safeBottom, view: -safeBottom, pitch: 0)
        look(-25)
        try bottom("looking down, matches listed", level: -25 - safeBottom, view: -safeBottom, pitch: -25)
        XCTAssertTrue(buttons.shows("Open in Browser"), "the matches are no longer listed")

        // After a relaunch the head is level and the field is on the bottom; looking down, it is where
        // it was dropped.
        launch()
        try bottom("relaunched, level", level: -safeBottom, view: -safeBottom, pitch: 0, timeout: 25)
        look(-25)
        let kept = try bottom("relaunched, looking down", level: -25 - safeBottom, view: -safeBottom, pitch: -25)
        try checkOnTheFlagsLine("relaunched, looking down", kept, pitch: -25)
    }

    func testRecentsRecentersTheAgentBarImmediately() throws {
        launchTileRow(
            chats: [Left(azimuth: 12, elevation: 0, distance: 1.7)],
            around: [0, 1.4, 0, 0], every: 0.12,
            environment: [
                "TUNER_UITEST_HEAD_LOOK": "720",
                "TUNER_UITEST_ARM_LIST": server.url("/arm").absoluteString,
            ],
            rowSettings: Self.usualRowSettings + ["-immersiveForwardHysteresis", "30"]
        )

        let label = "Recenter Agent Bar"
        func angleBetween(_ a: Double, _ b: Double) -> Double { abs(remainder(a - b, 2 * .pi)) }
        func barOffset(_ place: Places.Place) -> (yaw: Double, height: Double, radius: Double) {
            let x = place.bar[0] - place.eye[0], z = place.bar[2] - place.eye[2]
            return (atan2(x, -z), place.bar[1] - place.eye[1], hypot(x, z))
        }

        XCTAssertTrue(waitFor(timeout: 20) {
            self.places.all.last.map { $0.bar.count == 3 && $0.forward.count == 1 } ?? false
        }, "the circle was not drawn")
        XCTAssertFalse(buttons.shows(label), "recenter should only be offered with Recents")
        buttons.look(55)
        XCTAssertTrue(waitFor(timeout: 12) {
            self.buttons.shows(label) && (self.places.all.last.map { place in
                angleBetween(place.forward[0], place.eye[3]) > .pi / 4
            } ?? false)
        }, "Recents did not offer recenter while the head faced away from General Forward")
        let before = try XCTUnwrap(places.all.last)

        buttons.press(label)
        XCTAssertTrue(waitFor(timeout: 5) {
            self.buttons.isPressed && (self.places.all.last.map { place in
                place.time > before.time && angleBetween(barOffset(place).yaw, place.eye[3]) < .pi / 180
            } ?? false)
        }, "the circle should turn to the head before Forward's dwell")
        let after = try XCTUnwrap(places.all.last)
        XCTAssertFalse(buttons.keyboard == "Search agents or URL", "recenter should not open search")
        XCTAssertEqual(barOffset(after).height, barOffset(before).height, accuracy: 0.002)
        XCTAssertEqual(barOffset(after).radius, barOffset(before).radius, accuracy: 0.002)
        XCTAssertEqual(after.windows.keys.sorted(), before.windows.keys.sorted())
        for (key, window) in before.windows {
            for (was, now) in zip(window, try XCTUnwrap(after.windows[key])) {
                XCTAssertEqual(now, was, accuracy: 0.002)
            }
        }

        // Recentered, the bar stays facing where the head faced rather than going back.
        _ = waitFor(timeout: 2) { (self.places.all.last?.time ?? 0) > after.time + 1.5 }
        let settled = try XCTUnwrap(places.all.last)
        XCTAssertLessThan(angleBetween(barOffset(settled).yaw, settled.eye[3]), .pi / 90, "the bar went back after the recenter")
    }

    func testForwardHysteresisDwellFollowsTheLiveSetting() throws {
        launchTileRow(
            chats: [Left(azimuth: 12, elevation: 0, distance: 1.7)],
            around: [0, 1.4, 0, 0], every: 0.12,
            environment: ["TUNER_UITEST_HEAD_LOOK": "720"]
        )
        func angle(_ degrees: Double) -> Double { degrees * .pi / 180 }
        func distance(_ a: Double, _ b: Double) -> Double { abs(remainder(a - b, 2 * .pi)) }
        func sample(_ label: String, timeout: Double = 10, _ predicate: (Places.Place) -> Bool) throws -> Places.Place {
            XCTAssertTrue(waitFor(timeout: timeout) {
                self.places.all.last.map { !$0.forward.isEmpty && predicate($0) } ?? false
            }, label)
            let p = try XCTUnwrap(places.all.last)
            print("FORWARD \(label) t=\(p.time) eye=\(p.eye[3]) forward=\(p.forward[0])")
            return p
        }
        func setHysteresis(_ seconds: Double) throws -> Places.Place {
            buttons.setForwardHysteresis(seconds)
            XCTAssertTrue(waitFor(timeout: 5) { self.buttons.isPressed }, "set \(seconds) s")
            return try XCTUnwrap(places.all.last)
        }
        func first(after time: Double, _ predicate: (Places.Place) -> Bool) throws -> Places.Place {
            try XCTUnwrap(places.all.first { $0.time > time && !$0.forward.isEmpty && predicate($0) })
        }
        defaultsToForget = ["immersiveForwardHysteresis"]
        let start = try sample("initial", timeout: 25) { _ in true }
        let front = start.forward[0]

        /// Looks `degrees` left of the start and measures how long Forward holds before following.
        func dwell(_ label: String, look degrees: Double, longest: Double) throws -> (arrived: Places.Place, moved: Places.Place) {
            let asked = try XCTUnwrap(places.all.last), held = asked.forward[0]
            buttons.look(Float(degrees))
            func arrivedAt(_ p: Places.Place) -> Bool { distance(p.eye[3], front - angle(degrees)) < angle(2) }
            func left(_ p: Places.Place) -> Bool { distance(p.forward[0], held) > angle(2) }
            _ = try sample("\(label) look", arrivedAt)
            // The app's clock can run behind the wall clock on a loaded simulator host.
            _ = try sample("\(label) follows", timeout: longest * 1.5 + 10, left)
            // The first reports that met each, not the ones the waits happened to see.
            let arrived = try first(after: asked.time, arrivedAt), moved = try first(after: arrived.time, left)
            for p in places.all where arrived.time <= p.time && p.time < moved.time {
                XCTAssertLessThan(distance(p.forward[0], held), angle(2), "\(label) moved early")
            }
            _ = try sample("\(label) settled") { distance($0.forward[0], $0.eye[3]) < angle(2) }
            print("FORWARD DWELL \(label) waited=\(moved.time - arrived.time)")
            return (arrived, moved)
        }
        func check(_ result: (arrived: Places.Place, moved: Places.Place), seconds: Double, _ label: String) {
            XCTAssertEqual(result.moved.time - result.arrived.time, seconds, accuracy: 0.6, label)
        }

        // The default, then shorter and longer values set live while the space stays open.
        check(try dwell("default", look: 58, longest: 8), seconds: 8, "default 8 s")
        _ = try setHysteresis(2)
        check(try dwell("short", look: 0, longest: 2), seconds: 2, "short 2 s")
        _ = try setHysteresis(30)
        check(try dwell("long", look: 58, longest: 30), seconds: 30, "long 30 s")

        // Shortening it during a long dwell lets the already sustained heading take Forward at once.
        let held = try XCTUnwrap(places.all.last).forward[0]
        buttons.look(0)
        _ = try sample("live change look") { distance($0.eye[3], front) < angle(2) }
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        XCTAssertLessThan(distance(try XCTUnwrap(places.all.last).forward[0], held), angle(2), "30 s held after 4 s")
        // From the last report before the change is sent; the app takes it on its next control poll.
        let changed = try XCTUnwrap(places.all.last)
        _ = try setHysteresis(2)
        _ = try sample("live change follows", timeout: 3) { distance($0.forward[0], held) > angle(2) }
        let followed = try first(after: changed.time) { distance($0.forward[0], held) > angle(2) }
        print("FORWARD DWELL live change followed=\(followed.time - changed.time)")
        XCTAssertLessThan(followed.time - changed.time, 1.5)
    }

    func testTileRowPutsTheWindowsAtEyeLevelNextToEachOtherInFront() throws {
        // Where the eye is in the simulator, to leave the windows around it.
        launchTileRow(chats: [Left(azimuth: 0, elevation: 0, distance: 1.5)], around: [0, 1.4, 0, 0])
        try checkTileRow("one", inRow: 1)
        let eye = try XCTUnwrap(places.resting).eye

        launchTileRow(chats: [
            Left(azimuth: -32, elevation: 6, distance: 1.3), Left(azimuth: -8, elevation: -5, distance: 2),
            Left(azimuth: 27, elevation: 3, distance: 1.6),
        ], around: eye)
        try checkTileRow("three scattered in front", inRow: 3)

        // At the usual distance four fit in front with the full gap; a little nearer they need a smaller one.
        launchTileRow(chats: (0..<4).map { Left(Double($0) * 28 - 45, up: 0) }, around: eye)
        try checkTileRow("four", inRow: 4)
        launchTileRow(chats: (0..<4).map { Left(Double($0) * 28 - 45, up: 0, away: 1.4) }, around: eye)
        try checkTileRow("four nearer", inRow: 4, gap: nil, fillsFront: true)
        launchTileRow(chats: (0..<6).map { Left(Double($0) * 28 - 70, up: 0) }, around: eye)
        try checkTileRow("six", inRow: 6)

        launchTileRow(
            chats: [Left(azimuth: -25, elevation: 2, distance: 1.5, size: [480, 700]), Left(azimuth: 172, elevation: 0, distance: 1.7)],
            pages: [Left(azimuth: 8, elevation: -3, distance: 1.6, size: [1300, 800]), Left(azimuth: 50, elevation: 5, distance: 1.8, size: [900, 600])],
            around: eye
        )
        try checkTileRow("a mix of widths, one behind", inRow: 4, gap: nil, fillsFront: true)
        // They are still there after quitting.
        let tiled = try XCTUnwrap(places.resting).windows
        app.terminate()
        launchTileRow(chats: nil, around: eye)
        XCTAssertTrue(waitFor(timeout: 40) { self.places.resting != nil }, "Tuner did not go back into Immersive")
        let reopened = try XCTUnwrap(places.resting).windows
        XCTAssertEqual(reopened.count, 4)
        // A browser window has a new key each launch, so by place.
        for place in tiled.values {
            XCTAssertTrue(reopened.values.contains { zip($0, place).allSatisfy { abs($0 - $1) < 0.01 } }, "L6: none came back at \(place): \(reopened)")
        }

        // Seven go round the sides.
        launchTileRow(chats: (0..<7).map { Left(azimuth: Double($0) * 40 - 130, elevation: Double($0 % 3) * 6 - 6, distance: 1.5) }, around: eye)
        try checkTileRow("seven", inRow: 7)

        // Six a little above eye level and five below, crowded together in front.
        let crowd = (0..<11).map { index -> Left in
            let isAbove = index < 6
            let azimuth = Double(index % 6) * 14, distance = Double(index % 4) * 0.15
            return Left(azimuth: azimuth - (isAbove ? 40.0 : 35.0), elevation: isAbove ? 5 : -6, distance: 1.4 + distance)
        }
        launchTileRow(chats: crowd, around: eye)
        try checkTileRow("too many for the front and the sides", inRow: 11)

        launchTileRow(chats: [
            Left(azimuth: -20, elevation: 0, distance: 1.6), Left(azimuth: 0, elevation: -4, distance: 1.5), Left(azimuth: 22, elevation: 3, distance: 1.6),
            Left(azimuth: -6, elevation: 26, distance: 1.8), Left(azimuth: 12, elevation: -28, distance: 1.8),
        ], around: eye)
        try checkTileRow("one high and one low", inRow: 3)

        launchTileRow(chats: (0..<20).map { Left(azimuth: Double($0) * 17 - 160, elevation: 0, distance: 1.5) }, around: eye)
        try checkTileRow("too many for the full circle", inRow: 20, gap: nil)
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// As the row sliders start out, whatever an earlier test left them at.
    private static let usualRowSettings = [
        "-immersiveRows.height", "<plist version=\"1.0\"><real>-0.15</real></plist>", "-immersiveRows.force", "1.5",
    ]

    /// These fixtures use the shipped scaling response, including after another test edits them.
    private static let usualScalingSettings = [
        "-immersiveEdgeScaling.sidewaysZone", "10", "-immersiveEdgeScaling.sidewaysRamp", "10",
        "-immersiveEdgeScaling.sidewaysEndpoint", "60", "-immersiveEdgeScaling.upDownZone", "10",
        "-immersiveEdgeScaling.upDownRamp", "10", "-immersiveEdgeScaling.upDownEndpoint", "75",
        "-immersiveEdgeScaling.depthEnabled", "NO",
    ]

    /// Opens Immersive with windows left at these places around `eye` in an earlier visit, or, with
    /// none, as it was when it quit.
    private func launchTileRow(
        chats: [Left]?, names: [String] = [], pages: [Left] = [], around eye: [Double], every interval: Double = 1,
        environment: [String: String] = [:], rowSettings: [String] = usualRowSettings,
        scalingSettings: [String] = usualScalingSettings, followingChat: Bool = false
    ) {
        app?.terminate()
        places.reset()
        buttons.reset()
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_WINDOW_REPORT"] = server.url("/windows").absoluteString
        app.launchEnvironment["TUNER_UITEST_WINDOW_REPORT_EVERY"] = "\(interval)"
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchEnvironment.merge(environment) { $1 }
        app.launchArguments += rowSettings + scalingSettings
        guard let chats else {
            app.launchArguments += UITestChat.seededDefaults(reopening: true)
            app.launch()
            return
        }
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        let addresses = pages.indices.map { server.url("/page").absoluteString + "?\($0)" }
        app.launchEnvironment["TUNER_UITEST_FLOAT_PAGES"] = addresses.joined(separator: " ")
        func layout(_ windows: [(key: String, left: Left)]) -> String {
            "<plist version=\"1.0\"><dict>" + windows.map { key, left in
                let azimuth = eye[3] + left.azimuth * .pi / 180, elevation = left.elevation * .pi / 180
                let place = [
                    eye[0] + left.distance * cos(elevation) * sin(azimuth), eye[1] + left.distance * sin(elevation),
                    eye[2] - left.distance * cos(elevation) * cos(azimuth),
                ]
                return "<key>\(key)</key><array>" + (place + left.size).map { "<real>\($0)</real>" }.joined() + "</array>"
            }.joined() + "</dict></plist>"
        }
        let extraNames = chats.indices.dropFirst().map { $0 < names.count ? names[$0] : "Tile Agent \($0 + 1)" }
        roster.set([UITestChat.agentName] + extraNames)
        // Following the fixture Chat, the app reads its agents, decision requests and changes.
        app.launchArguments += UITestChat.seededDefaults(
            chatServer: followingChat ? server.url("").absoluteString : "https://chat.invalid", extraAgentNames: extraNames
        )
        if followingChat { app.launchArguments += ["-repliedLocalReadMarkers", "{}", "-repliedStateSnapshot.v1", ""] }
        app.launchArguments += [
            "-immersiveChatLayout.v1", layout(chats.enumerated().map { ($0 == 0 ? "s_uitest" : "s_uitest\($0 + 1)", $1) }),
            "-immersiveBrowserLayout.v1", layout(Array(zip(addresses, pages))),
            "-immersiveWindowOverlaps.v1", "{}",
        ]
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 30))
        immersive.tap()
    }

    /// Chooses Tile Row in the space's menu and checks what it did: the windows of the row at
    /// the level, and no others, now stand next to each other at one distance and height, in the order they
    /// were in, centered ahead, and behind only as far as they need.
    private func checkTileRow(_ name: String, inRow count: Int, gap: Double? = 5, fillsFront: Bool = false) throws {
        XCTAssertTrue(waitFor(timeout: 60) { self.places.resting != nil }, "\(name): the windows never came to rest")
        let before = try XCTUnwrap(places.resting, name)
        // The Menu is shown while the Agent Bar is activated.
        for button in ["Open Agent Search", "Menu", "Tile Row"] {
            XCTAssertTrue(waitFor(timeout: 20) { self.buttons.shows(button) }, "\(name): no \(button)")
            buttons.press(button)
            XCTAssertTrue(waitFor(timeout: 10) { self.buttons.isPressed }, "\(name): \(button) did nothing")
        }
        places.reset()
        XCTAssertTrue(waitFor(timeout: 30) { self.places.resting != nil }, "\(name): the windows never came to rest again")
        let after = try XCTUnwrap(places.resting, name)
        let eye = after.eye
        for (stage, place) in [("before", before), ("after", after)] {
            let data = try JSONSerialization.data(withJSONObject: ["name": name, "stage": stage, "eye": place.eye, "windows": place.windows, "drawn": place.drawn], options: .sortedKeys)
            print("TILE ROW " + String(decoding: data, as: UTF8.self))
        }
        func offset(_ place: [Double]) -> SIMD3<Double> { SIMD3(place[0] - eye[0], place[1] - eye[1], place[2] - eye[2]) }
        func aside(_ place: [Double]) -> Double { remainder(atan2(offset(place).x, -offset(place).z) - eye[3], 2 * .pi) }
        func elevation(_ place: [Double]) -> Double { atan2(offset(place).y, hypot(offset(place).x, offset(place).z)) }
        func distance(_ place: [Double]) -> Double { sqrt((offset(place) * offset(place)).sum()) }
        func order(_ places: [String: [Double]], _ keys: Set<String>) -> [String] {
            keys.sorted { aside(places[$0]!) < aside(places[$1]!) }
        }

        let row = Set(before.windows.filter { abs(offset($0.value).y) < 0.3 }.keys)
        XCTAssertEqual(row.count, count, name)
        for (key, place) in before.windows where !row.contains(key) {
            XCTAssertEqual(after.windows[key], place, "\(name): \(key), well above or below, moved")
        }
        let tiled = order(after.windows, row)
        XCTAssertEqual(tiled, order(before.windows, row), "\(name): out of order")
        var edges: [(left: Double, right: Double)] = []
        for key in tiled {
            let place = try XCTUnwrap(after.windows[key]), first = try XCTUnwrap(after.windows[tiled[0]])
            XCTAssertEqual(distance(place), distance(first), accuracy: 0.002, name)
            XCTAssertEqual(place[1], first[1], accuracy: 0.002, name)
            XCTAssertEqual(Array(place.suffix(2)), before.windows[key].map { Array($0.suffix(2)) }, "\(name): \(key) changed size")
            // As large as it is drawn with the head facing the middle of the row.
            let half = try place.suffix(2).map { try $0 / 1360 / 2 * XCTUnwrap(after.scales[key]) }
            let reach = atan2(half[0], hypot(offset(place).x, offset(place).z) - half[1] * abs(sin(elevation(place))))
            edges.append((aside(place) - reach, aside(place) + reach))
            let drawn = try XCTUnwrap(after.drawn[key])
            for (shown, own) in zip(drawn, place) { XCTAssertEqual(shown, own, accuracy: 0.002, "\(name): \(key) is not drawn in its place") }
        }
        let last = edges.count - 1, degrees = 180 / Double.pi
        XCTAssertEqual(edges[0].left, -edges[last].right, accuracy: 0.002, "\(name): not centered ahead")
        let gaps = zip(edges, edges.dropFirst()).map { ($1.left - $0.right) * degrees }
        let reach = (edges[last].right - edges[0].left) * degrees
        print("Tile Row, \(name): \(count) windows \(distance(after.windows[tiled[0]]!)) m away, gaps \(gaps), \(reach) degrees from end to end")
        for shown in gaps { XCTAssertEqual(shown, gap ?? gaps[0], accuracy: 0.1, "\(name): not next to each other") }
        if let gap = gap ?? gaps.first { XCTAssertTrue((2.4...360.2 - reach).contains(gap), "\(name): \(gap) apart") }
        if fillsFront {
            func radius(_ place: [Double]) -> Double { hypot(offset(place).x, offset(place).z) }
            let beforeRadii = row.map { radius(before.windows[$0]!) }.sorted()
            let medianRadius = (beforeRadii[(count - 1) / 2] + beforeRadii[count / 2]) / 2
            XCTAssertEqual(radius(after.windows[tiled[0]]!), medianRadius, accuracy: 0.002, "\(name): changed radius to fit")
            XCTAssertEqual(edges[0].left * degrees, -45, accuracy: 0.1, "\(name): left edge does not fill the front")
            XCTAssertEqual(edges[last].right * degrees, 45, accuracy: 0.1, "\(name): right edge does not fill the front")
            for shown in gaps { XCTAssertLessThan(shown, 5, "\(name): did not squeeze the gap to fit the front") }
        }
    }

    // MARK: - Rows

    /// Windows left in three rows, the middle one at eye height and a little uneven, one of them
    /// behind the user. Two fists page them and turn each on its own, and an indicator brings its row.
    /// The fists' zoom and the Agent Bar together. Three rows the user put at different heights are pulled
    /// in, the user steps back and spins the row in front, steps forward again and pushes the rows out by as
    /// much, then carries the bar to a new direction, distance and height. The rows stay the same rows at the
    /// same heights, the spin turns one whole row, everything else comes back where it was, the bar stays
    /// centered on Forward at its own distance and height through all of it, and moving it moves no window.
    func testWalkSpinZoomAndInverseKeepRowsWholeAndTheAgentBarOnForward() throws {
        launchTileRow(chats: [Left(0, up: 0)], around: [0, 1.4, 0, 0])
        XCTAssertTrue(waitFor(timeout: 60) { self.places.resting != nil }, "the window never came to rest")
        let eye = try XCTUnwrap(places.resting).eye

        // Heights above the eye; the level rows rest at is 0.15 m below it.
        let names = ["Level 1", "Level 2", "Level 3", "Level 4", "Up 1", "Up 2", "Up 3", "Down 1", "Down 2"]
        let keys = names.indices.map { $0 == 0 ? "s_uitest" : "s_uitest\($0 + 1)" }
        let level = Set(keys[0..<4]), up = Set(keys[4..<7]), down = Set(keys[7..<9])
        launchTileRow(chats: [
            Left(-50, up: -0.27, away: 1.3), Left(-18, up: -0.11, away: 1.55), Left(15, up: -0.03, away: 1.8), Left(48, up: -0.19, away: 1.45),
            Left(-32, up: 0.4, away: 1.6), Left(0, up: 0.4, away: 1.4), Left(33, up: 0.4, away: 1.7),
            Left(-22, up: -0.7, away: 1.5), Left(24, up: -0.7, away: 1.75),
        ], names: names, around: eye, every: 0.1, environment: ["TUNER_UITEST_HEAD_LOOK": "720"],
           rowSettings: Self.usualRowSettings + ["-immersiveForwardHysteresis", "3.5"])
        defaultsToForget = ["immersiveHUDOffset.v1"]
        // Reports from before the head is placed put the eyes, and so the bar's height, elsewhere.
        func ready(_ p: Places.Place) -> Bool {
            !p.forward.isEmpty && p.bar.count == 3 && p.windows.count == keys.count && abs(p.eye[1] - eye[1]) < 0.01
        }
        XCTAssertTrue(waitFor(timeout: 60) { self.places.resting.map(ready) ?? false }, "the windows never came to rest")
        let start = try XCTUnwrap(places.resting)
        XCTAssertEqual(start.rows, [down, level, up], "three rows to begin with")

        func angle(_ degrees: Double) -> Double { degrees * .pi / 180 }
        func distance(_ a: Double, _ b: Double) -> Double { abs(remainder(a - b, 2 * .pi)) }
        func bar(_ p: Places.Place) -> (radius: Double, height: Double, azimuth: Double) {
            let x = p.bar[0] - p.eye[0], z = p.bar[2] - p.eye[2]
            return (hypot(x, z), p.bar[1] - p.eye[1], atan2(x, -z))
        }
        func press(_ label: String) {
            XCTAssertTrue(waitFor(timeout: 10) { self.buttons.shows(label) }, label)
            buttons.press(label)
            XCTAssertTrue(waitFor(timeout: 5) { self.buttons.isPressed }, label)
        }
        let home = (radius: bar(start).radius, height: bar(start).height)
        var heightDrift = 0.0, barDrift = 0.0, barAside = 0.0, regrouped: [[Set<String>]] = []
        /// Every report: each window at its own height, the same rows, the bar on Forward where it was.
        func watch(_ name: String, _ trace: [Places.Place], bar expected: (radius: Double, height: Double)) {
            for p in trace where ready(p) {
                for (key, place) in start.windows { heightDrift = max(heightDrift, abs(p.windows[key]![1] - place[1])) }
                if p.rows != start.rows, regrouped.last != p.rows { regrouped.append(p.rows) }
                let b = bar(p)
                barDrift = max(barDrift, abs(b.radius - expected.radius), abs(b.height - expected.height))
                barAside = max(barAside, distance(b.azimuth, p.forward[0]))
            }
            print("ZOOMBAR \(name): height drift \(heightDrift) m, bar off its distance or height by \(barDrift) m, "
                  + "off Forward by \(barAside * 180 / .pi) degrees, other rows \(regrouped.map { $0.map { $0.sorted() } })")
        }
        func step(to offset: [Float], _ name: String) throws -> Places.Place {
            places.reset()
            buttons.look(0, offset: offset)
            XCTAssertTrue(waitFor(timeout: 10) {
                self.places.resting.map { ready($0) && abs($0.eye[2] - start.eye[2] - Double(offset[2])) < 0.01 } ?? false
            }, "\(name): the head did not get there")
            let now = try XCTUnwrap(places.resting)
            watch(name, places.all, bar: home)
            return now
        }

        watch("Pulling in", try move("Pulling in") { buttons.move(.init(spread: 0.5, seconds: 0.6, hold: 1.5)) }, bar: home)
        let back = try step(to: [0, 0, 0.35], "Stepping back")
        let spin = try move("Spinning the row in front") { buttons.move(.init(turn: 0.6, seconds: 0.6, hold: 1.5)) }
        watch("Spinning the row in front", spin, bar: home)
        let spun = try XCTUnwrap(spin.last)
        let turned = Set(keys.filter { key in
            let was = back.windows[key]!, now = spun.windows[key]!
            return hypot(now[0] - was[0], now[2] - was[2]) > 0.005
        })
        _ = try step(to: [0, 0, 0], "Stepping forward")
        let out = try move("Pushing back out") { buttons.move(.init(spread: 2, seconds: 0.6, hold: 1.5)) }
        watch("Pushing back out", out, bar: home)
        let end = try XCTUnwrap(out.last)

        var rowChange = 0.0, otherChange = 0.0
        for a in keys {
            if !turned.contains(a) {
                otherChange = max(otherChange, zip(start.windows[a]!, end.windows[a]!).map { abs($0 - $1) }.max()!)
            }
            for b in keys where a < b && start.rows.contains(where: { $0.contains(a) && $0.contains(b) }) {
                func apart(_ p: Places.Place) -> Double { simd_distance(SIMD3(p.windows[a]![0...2]), SIMD3(p.windows[b]![0...2])) }
                rowChange = max(rowChange, abs(apart(end) - apart(start)))
            }
        }
        print("ZOOMBAR result: turned \(turned.sorted()), within-row change \(rowChange) m, the rest moved \(otherChange) m, "
              + "rows at the end \(end.rows.map { $0.sorted() })")
        XCTAssertEqual(regrouped, [], "The rows changed")
        XCTAssertLessThan(heightDrift, 0.002, "A window went up or down")
        XCTAssertTrue(start.rows.contains(turned), "The spin turned \(turned.sorted()), not one whole row")
        XCTAssertLessThan(rowChange, 0.005, "A row did not come back whole")
        XCTAssertLessThan(otherChange, 0.005, "A window the spin did not turn did not come back")
        XCTAssertLessThan(barDrift, 0.005, "The bar left its distance or height")
        XCTAssertLessThan(barAside, angle(0.5), "The bar left Forward")
        XCTAssertLessThan(distance(end.forward[0], start.forward[0]), angle(1), "The turntable moved Forward")

        // The bar carried by hand to a new direction, distance and height moves no window, and stays centered
        // on Forward there as Forward comes back round to the head.
        press("Open Agent Search")
        let aim = end.forward[0] + angle(20), radius = 1.2, height = -0.2
        let goal = [end.eye[0] + radius * sin(aim), end.eye[1] + height, end.eye[2] - radius * cos(aim)]
        let before = try XCTUnwrap(places.all.last)
        places.reset()
        buttons.dragBar((0..<3).map { Float(goal[$0] - before.bar[$0]) })
        XCTAssertTrue(waitFor(timeout: 5) { self.buttons.isPressed }, "drag the bar")
        XCTAssertTrue(waitFor(timeout: 10) {
            self.places.all.last.map { ready($0) && distance($0.forward[0], $0.eye[3]) < angle(3) && abs(bar($0).radius - radius) < 0.02 } ?? false
        }, "Forward did not come back round with the bar")
        let dropped = places.all.filter(ready)
        watch("Carrying the bar", dropped.filter { abs(bar($0).radius - radius) < 0.02 }, bar: (radius, height))
        XCTAssertLessThan(barDrift, 0.02, "The bar is not where it was put")
        XCTAssertLessThan(barAside, angle(0.5), "The bar left Forward")
        for p in dropped {
            XCTAssertEqual(p.rows, end.rows, "Carrying the bar changed the rows")
            for (key, place) in end.windows {
                for (was, now) in zip(place, p.windows[key]!) { XCTAssertEqual(was, now, accuracy: 0.002, "Carrying the bar moved \(key)") }
            }
        }
    }

    func testTwoFistsPageTheRowsAndTurnEachOnItsOwn() throws {
        // Where the eye is in the simulator, to leave the windows around it.
        launchTileRow(chats: [Left(0, up: 0)], around: [0, 1.4, 0, 0])
        XCTAssertTrue(waitFor(timeout: 60) { self.places.resting != nil }, "the window never came to rest")
        let eye = try XCTUnwrap(places.resting).eye

        let names = ["Middle 1", "Middle 2", "Middle 3", "Top 1", "Top 2", "Low 1", "Low 2"]
        let keys = names.indices.map { $0 == 0 ? "s_uitest" : "s_uitest\($0 + 1)" }
        let middle = Set(keys[0..<3]), top = Set(keys[3..<5]), low = Set(keys[5..<7])
        launchTileRow(chats: [
            Left(0, up: 0.05), Left(38, up: -0.06), Left(175, up: 0.01),
            Left(-20, up: 0.7), Left(22, up: 0.72), Left(-22, up: -0.7), Left(20, up: -0.72),
        ], names: names, around: eye, every: 0.1)
        XCTAssertTrue(waitFor(timeout: 60) { self.places.resting != nil }, "the windows never came to rest")
        let start = try XCTUnwrap(places.resting)
        XCTAssertEqual(start.rows, [low, middle, top], "T4")
        XCTAssertEqual(start.windows["s_uitest"]![1], eye[1] + 0.05, accuracy: 0.002, "nothing moves until the fists do")

        func height(_ row: Set<String>, _ place: Places.Place) -> Double {
            row.reduce(0) { $0 + place.windows[$1]![1] } / Double(row.count)
        }
        /// Makes a move, checks that all the rows rose or sank as one and came to rest with `row` at
        /// the level, and checks how far from there it was before, at most and at the end.
        func page(_ name: String, _ fists: Buttons.Fists, to row: Set<String>) throws {
            let before = try XCTUnwrap(places.resting), trace = try move(name) { buttons.move(fists) }
            let after = try XCTUnwrap(trace.last), rise = height(row, after) - height(row, before)
            let furthest = trace.map { (height(row, $0) - height(row, before)) * (fists.lift < 0 ? -1 : 1) }.max()!
            print("\(name): \(abs(rise)) m, \(furthest) m at most, in \(after.time - trace[0].time) s")
            XCTAssertEqual(height(row, after), after.level, accuracy: 0.002, "\(name), T5: the row is not at the level")
            XCTAssertEqual(after.rows, before.rows, "\(name): the rows changed")
            for (key, place) in before.windows {
                XCTAssertEqual(after.windows[key]![1] - place[1], rise, accuracy: 0.002, "\(name): \(key) did not go along")
            }
            if abs(rise) < 0.01 { XCTAssertGreaterThan(furthest, 0.05, "\(name): it did not go on and fall back") }
        }
        /// Where each row is round the user, in radians to the right.
        func bearing(_ key: String, _ place: Places.Place) -> Double { atan2(place.windows[key]![0] - eye[0], eye[2] - place.windows[key]![2]) }
        func turned(_ row: Set<String>, _ before: Places.Place, _ after: Places.Place) -> [Double] {
            row.map { remainder(bearing($0, before) - bearing($0, after), 2 * .pi) }
        }
        func turn(_ name: String, _ fists: Buttons.Fists, _ row: Set<String>) throws -> Double {
            let before = try XCTUnwrap(places.resting), trace = try move(name) { buttons.move(fists) }
            let after = try XCTUnwrap(trace.last), turns = turned(row, before, after)
            print("\(name): the row turned \(turns) radians")
            for turn in turns { XCTAssertEqual(turn, turns[0], accuracy: 0.002, "\(name): the row did not turn as one") }
            for (key, place) in before.windows where !row.contains(key) {
                for (was, now) in zip(place, after.windows[key]!) { XCTAssertEqual(was, now, accuracy: 0.002, "\(name), T6: \(key) is in another row and moved") }
            }
            return turns[0]
        }

        try page("From eye height to the level", .init(lift: -0.02, seconds: 0.25), to: middle)
        XCTAssertEqual(try XCTUnwrap(places.resting).level, eye[1] - 0.15, accuracy: 0.001, "T9")
        try page("A weak flick", .init(lift: 0.05, seconds: 0.25), to: middle)
        try page("A medium flick", .init(lift: 0.125, seconds: 0.25), to: low)
        try page("A hard flick", .init(lift: -0.225, seconds: 0.25), to: top)
        try page("Past the last row", .init(lift: -0.15, seconds: 0.25), to: top)

        // Each row on its own, and at its own speed.
        XCTAssertEqual(try turn("Turning the top row", .init(turn: 0.6, seconds: 0.8, hold: 1.5), top), 0.6, accuracy: 0.01)
        try page("Down to the middle row", .init(lift: 0.125, seconds: 0.25), to: middle)
        XCTAssertLessThan(try turn("Flicking the middle row round", .init(turn: -0.5, seconds: 0.3), middle), -0.7, "T3: it did not coast on")

        // Pulled in and pushed out: every row comes nearer or goes farther, each window at its own height,
        // and all the rows as they were.
        func away(_ place: [Double]) -> Double { hypot(place[0] - eye[0], place[2] - eye[2]) }
        let far = try XCTUnwrap(places.resting)
        let pulled = try move("Pulling in") { buttons.move(.init(spread: 0.75, seconds: 0.5, hold: 1.5)) }
        let inward = try XCTUnwrap(pulled.last)
        XCTAssertEqual(inward.rows, far.rows, "Pulling in: the rows changed")
        for (key, place) in far.windows {
            XCTAssertEqual(away(inward.windows[key]!), away(place) * 0.75, accuracy: 0.02, "Pulling in: \(key)")
            let heights = pulled.compactMap { $0.windows[key]?[1] }
            let drift = heights.map { abs($0 - place[1]) }.max() ?? 0
            XCTAssertLessThan(drift, 0.002, "Pulling in: \(key) went up or down by \(drift) m")
        }
        // Back out by as much, everything is where it was.
        let back = try move("Pushing back out") { buttons.move(.init(spread: 1 / 0.75, seconds: 0.5, hold: 1.5)) }
        let near = try XCTUnwrap(back.last)
        XCTAssertEqual(near.rows, far.rows, "Pushing back out: the rows changed")
        for (key, place) in far.windows {
            for (was, now) in zip(place, near.windows[key]!) { XCTAssertEqual(was, now, accuracy: 0.005, "Pushing back out: \(key) did not come back") }
        }
        let pushed = try XCTUnwrap(try move("Pushing out") { buttons.move(.init(spread: 1.3, seconds: 0.5, hold: 1.5)) }.last)
        XCTAssertEqual(pushed.rows, near.rows)
        for (key, place) in near.windows {
            XCTAssertEqual(away(pushed.windows[key]!), away(place) * 1.3, accuracy: 0.02, "T2: \(key)")
            XCTAssertEqual(pushed.windows[key]![1], place[1], accuracy: 0.002, "Pushing out: \(key) went up or down")
        }

        // Quitting, and leaving and coming back, leave everything where it is. Quitting first: the places
        // a test launches with would stand in for the saved ones until then.
        func check(_ name: String) throws {
            XCTAssertTrue(waitFor(timeout: 60) { self.places.resting != nil }, "\(name): the windows never came to rest")
            let now = try XCTUnwrap(places.resting)
            XCTAssertEqual(now.rows, pushed.rows, name)
            for (key, place) in pushed.windows {
                for (was, now) in zip(place, now.windows[key] ?? []) { XCTAssertEqual(was, now, accuracy: 0.005, "\(name), L6: \(key) moved") }
            }
        }
        app.terminate()
        launchTileRow(chats: nil, around: eye, every: 0.1)
        try check("After a relaunch")
        // The Menu is shown while the Agent Bar is activated.
        for button in ["Open Agent Search", "Menu", "Exit Immersive"] {
            XCTAssertTrue(waitFor(timeout: 20) { self.buttons.shows(button) }, "no \(button)")
            buttons.press(button)
        }
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 30), "Tuner did not leave Immersive")
        let left = try XCTUnwrap(places.all.last).time
        buttons.reset()
        places.reset()
        immersive.tap()
        // The clock of each visit starts anew.
        XCTAssertTrue(waitFor(timeout: 60) { self.places.all.contains { $0.time < left } }, "Tuner did not go back into Immersive")
        places.reset()
        try check("Coming back")

        // The indicator of a window in another row brings its row, and turns only that one.
        let before = try XCTUnwrap(places.resting), window = keys[3]
        let after = try XCTUnwrap(try move("Tapping an indicator") {
            // Once it is there.
            XCTAssertTrue(waitFor(timeout: 20) {
                self.buttons.tap(window)
                return self.waitFor(timeout: 2) { self.buttons.isPressed }
            }, "no indicator")
        }.last)
        XCTAssertEqual(height(top, after), after.level, accuracy: 0.002, "P8")
        XCTAssertEqual(remainder(bearing(window, after) - eye[3], 2 * .pi), 0, accuracy: 0.005, "P3: not straight ahead")
        for row in [middle, low] { for turn in turned(row, before, after) { XCTAssertEqual(turn, 0, accuracy: 0.002, "another row turned") } }
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// The row sliders in Settings, opened in Immersive: every window goes up and down with the height
    /// slider as it moves, with no two-fist move, and the force slider sets what it takes to switch rows.
    func testTheRowSlidersMoveTheRowsAndSetTheForceToSwitchThem() throws {
        launchTileRow(chats: [Left(0, up: 0)], around: [0, 1.4, 0, 0])
        XCTAssertTrue(waitFor(timeout: 60) { self.places.resting != nil }, "the window never came to rest")
        let eye = try XCTUnwrap(places.resting).eye
        // Left where earlier builds did, with a row at eye height. Nothing overrides the sliders here.
        launchTileRow(chats: [
            Left(-30, up: 0.03), Left(30, up: -0.03), Left(-25, up: 0.75), Left(25, up: 0.75), Left(-25, up: -0.75), Left(25, up: -0.75),
        ], around: eye, every: 0.1, rowSettings: [])
        func press(_ name: String) {
            buttons.press(name)
            XCTAssertTrue(waitFor(timeout: 20) { self.buttons.isPressed }, "no \(name)")
        }
        XCTAssertTrue(waitFor(timeout: 60) { self.places.resting != nil }, "the windows never came to rest")
        // The Menu is shown while the Agent Bar is activated.
        for button in ["Open Agent Search", "Menu", "Settings…", "Gestures tab"] {
            XCTAssertTrue(waitFor(timeout: 20) { self.buttons.shows(button) }, "no \(button)")
            press(button)
        }
        places.reset()
        XCTAssertTrue(waitFor(timeout: 30) { self.places.resting?.windows["settings"] != nil }, "Settings did not open")

        let middle: Set = ["s_uitest", "s_uitest2"]
        func current(_ place: Places.Place) throws -> Set<String> { try XCTUnwrap(place.rows.first { $0.isSuperset(of: middle) }) }
        func height(_ row: Set<String>, _ place: Places.Place) -> Double {
            row.reduce(0) { $0 + place.windows[$1]![1] } / Double(row.count) - place.level
        }
        // To either end and back, the same row at the level each time, the others along with it.
        for (position, level) in [("0%", -0.5), ("100%", 0.1), ("50%", -0.2)] {
            let before = try XCTUnwrap(places.resting), name = "Row height \(position)"
            let after = try XCTUnwrap(try move(name) { press(name) }.last)
            XCTAssertEqual(after.level, eye[1] + level, accuracy: 0.002, name)
            XCTAssertEqual(height(try current(after), after), 0, accuracy: 0.002, "\(name), T9")
            XCTAssertEqual(after.rows, before.rows, "\(name): the rows changed")
            let rise = after.windows["s_uitest"]![1] - before.windows["s_uitest"]![1]
            for (key, place) in before.windows {
                XCTAssertEqual(after.windows[key]![1] - place[1], rise, accuracy: 0.002, "\(name): \(key) did not go along")
            }
            sleep(3) // For captures.
        }
        // The same pull falls back when switching is firm, and switches when it is light.
        for (position, switches) in [("100%", false), ("0%", true)] {
            press("Force to switch rows \(position)")
            let after = try XCTUnwrap(try move("A pull at \(position)") { buttons.move(.init(lift: 0.1, seconds: 0.25)) }.last)
            XCTAssertEqual(abs(height(try current(after), after)) < 0.002, !switches, "\(position), T8")
            XCTAssertTrue(after.rows.contains { abs(height($0, after)) < 0.002 }, "\(position), T5")
        }
        // Both are remembered, and the windows stay as they were.
        let left = try XCTUnwrap(places.resting)
        press("Force to switch rows 50%")
        app.terminate()
        launchTileRow(chats: nil, around: eye, rowSettings: [])
        XCTAssertTrue(waitFor(timeout: 60) { self.places.resting != nil }, "the windows never came to rest")
        let now = try XCTUnwrap(places.resting)
        XCTAssertEqual(now.level, eye[1] - 0.2, accuracy: 0.002)
        for key in ["s_uitest", "s_uitest4", "s_uitest6"] {
            for (was, place) in zip(left.windows[key]!, now.windows[key] ?? []) { XCTAssertEqual(was, place, accuracy: 0.005, "\(key) moved") }
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// One row, two, heights that go up like stairs, and a tall window: which rows they make, and
    /// where two fists leave them.
    func testRowsOfOtherShapes() throws {
        launchTileRow(chats: [Left(0, up: 0)], around: [0, 1.4, 0, 0])
        XCTAssertTrue(waitFor(timeout: 60) { self.places.resting != nil }, "the window never came to rest")
        let eye = try XCTUnwrap(places.resting).eye
        func windows(_ numbers: [Int]) -> Set<String> { Set(numbers.map { $0 == 1 ? "s_uitest" : "s_uitest\($0)" }) }

        for (name, chats, rows, fists, ending) in [
            ("One row", [Left(-25, up: 0.05), Left(12, up: -0.05)], [[1, 2]], Buttons.Fists(lift: 0.3, seconds: 0.6, hold: 1), 0),
            ("Two rows, let go between them", [Left(-22, up: 0), Left(22, up: 0), Left(-22, up: 0.7), Left(22, up: 0.7)],
             [[1, 2], [3, 4]], .init(lift: -0.35, seconds: 0.7, hold: 1), 1),
            ("Stairs", (0..<6).map { Left(Double($0) * 34 - 85, up: Double($0) * 0.18) }, [[1, 2, 3], [4, 5, 6]], .init(lift: -0.4, seconds: 0.25), 1),
            ("A tall window", [Left(0, up: 0.42, size: [680, 1500]), Left(-40, up: 0), Left(40, up: 0), Left(-40, up: 0.95), Left(40, up: 0.95)],
             [[1, 2, 3], [4, 5]], .init(lift: 0.1, seconds: 0.5, hold: 1), 0),
        ] {
            launchTileRow(chats: chats, around: eye, every: 0.1)
            XCTAssertTrue(waitFor(timeout: 60) { self.places.resting != nil }, "\(name): the windows never came to rest")
            let before = try XCTUnwrap(places.resting)
            XCTAssertEqual(before.rows, rows.map(windows), "\(name), T4")
            let after = try XCTUnwrap(try move(name) { buttons.move(fists) }.last)
            let row = after.rows[ending], height = row.reduce(0) { $0 + after.windows[$1]![1] } / Double(row.count)
            XCTAssertEqual(height, after.level, accuracy: 0.002, "\(name), T5")
            // Tile Row tiles the same row, and no other. The Menu is shown while the Agent Bar is activated.
            for button in ["Open Agent Search", "Menu", "Tile Row"] {
                XCTAssertTrue(waitFor(timeout: 20) { self.buttons.shows(button) }, "\(name): no \(button)")
                buttons.press(button)
                XCTAssertTrue(waitFor(timeout: 10) { self.buttons.isPressed }, "\(name): \(button) did nothing")
            }
            places.reset()
            XCTAssertTrue(waitFor(timeout: 30) { self.places.all.count > 20 && self.places.resting != nil }, name)
            let tiled = try XCTUnwrap(places.resting)
            for (key, place) in after.windows {
                if row.contains(key) {
                    XCTAssertEqual(tiled.windows[key]![1], height, accuracy: 0.002, "\(name), N5: \(key) is not in the tiled row")
                } else {
                    XCTAssertEqual(tiled.windows[key], place, "\(name), N5: \(key) is in another row and moved")
                }
            }
        }
    }

    /// Makes the turntable move and returns every report from then until it is at rest, the last at rest.
    private func move(_ name: String, _ start: () -> Void) throws -> [Places.Place] {
        places.reset()
        // To find the moment in a recording.
        print("MOVE \(Date().timeIntervalSince1970) \(name)")
        start()
        XCTAssertTrue(waitFor(timeout: 10) { self.places.all.contains(where: \.isMoving) }, "\(name): nothing moved")
        XCTAssertTrue(waitFor(timeout: 30) { self.places.resting != nil }, "\(name): it never came to rest")
        let trace = places.all
        for place in trace {
            let data = try JSONSerialization.data(withJSONObject: [
                "name": name, "time": place.time, "eye": place.eye, "rows": place.rows.map { $0.sorted() }, "drawn": place.drawn,
            ], options: .sortedKeys)
            print("ROWS " + String(decoding: data, as: UTF8.self))
        }
        return trace
    }

    // MARK: - Off-Screen Indicators

    /// The eight ways a window can be out of view, with one in view, one behind and browser windows
    /// among them.
    private static let allRound = (
        chats: [
            Left(azimuth: 0, elevation: 2, distance: 1.5, size: [480, 560]), Left(azimuth: 48, elevation: 40, distance: 1.6),
            Left(azimuth: 2, elevation: 60, distance: 1.6), Left(azimuth: -85, elevation: 0, distance: 1.5),
            Left(azimuth: -48, elevation: -42, distance: 1.6), Left(azimuth: 2, elevation: -62, distance: 1.6),
            Left(azimuth: 160, elevation: 25, distance: 1.7),
        ],
        pages: [
            Left(azimuth: -48, elevation: 40, distance: 1.6), Left(azimuth: 85, elevation: 0, distance: 1.5),
            Left(azimuth: 48, elevation: -42, distance: 1.6),
        ]
    )

    /// Every window out of view has an indicator at the edge of view in its direction, pointing right
    /// at it, and none covers another or the agent bar. To see them, capture the simulator while this
    /// runs; a UI test's own screenshots are blank on visionOS.
    func testIndicatorsPointTowardTheirWindowsAtAnyAngle() throws {
        launchTileRow(chats: [Left(azimuth: 0, elevation: 0, distance: 1.5)], around: [0, 1.4, 0, 0])
        XCTAssertTrue(waitFor(timeout: 60) { self.places.resting != nil }, "the window never came to rest")
        let eye = try XCTUnwrap(places.resting).eye

        // A chat with a decision request shows the request's dot, in the pill's color, on its
        // indicator, and only that one; resolved, the dot goes.
        pills.show(Self.amber, for: "s_uitest2")
        launchTileRow(chats: Self.allRound.chats, pages: Self.allRound.pages, around: eye, followingChat: true)
        try checkIndicators("all round", count: 9, areInPlace: true)
        XCTAssertTrue(waitFor(timeout: 20) {
            guard let dots = self.buttons.indicatorDots, dots.count == 1, let dot = dots["s_uitest2"] else { return false }
            return [Self.amber.light, Self.amber.dark].contains(dot)
        }, "The indicator of the chat with a decision request has no dot in the pill's color: \(String(describing: buttons.indicatorDots))")
        XCTAssertNotNil(places.all.last?.indicators["s_uitest2"], "The chat with a decision request has no off-screen indicator")
        XCTAssertTrue(waitFor(timeout: 20) { self.changes.hasSubscriber }, "Tuner is not following Chat's changes")
        pills.resolveAll()
        changes.push("decision_request.changed", refs: ["sessionKey": "s_uitest2"])
        XCTAssertTrue(waitFor(timeout: 20) { self.buttons.indicatorDots?.isEmpty == true },
                      "A resolved request's dot is still on its indicator: \(String(describing: buttons.indicatorDots))")

        launchTileRow(
            chats: [Left(azimuth: 0, elevation: 0, distance: 1.5, size: [480, 560])]
                + [-28, -10, 10, 28].flatMap { [Left(azimuth: $0, elevation: 58, distance: 1.7), Left(azimuth: $0, elevation: -58, distance: 1.7)] },
            pages: [Left(azimuth: 0, elevation: 50, distance: 1.9), Left(azimuth: 0, elevation: -50, distance: 1.9)], around: eye
        )
        try checkIndicators("several up and several down", count: 10, areInPlace: false)

        // Gathered, each still points at its window from where it stands round the fist.
        launchTileRow(chats: Self.allRound.chats, pages: Self.allRound.pages, around: eye, environment: ["TUNER_UITEST_FORCE_GATHER": "1"])
        try checkIndicators("gathered", count: 9, areInPlace: false)
    }

    func testIndicatorAppearanceThresholdsChangeLiveWithoutMovingTheSafeArea() throws {
        launchTileRow(chats: [Left(0, up: 0)], around: [0, 1.4, 0, 0])
        XCTAssertTrue(waitFor(timeout: 30) { self.places.resting != nil })
        let eye = try XCTUnwrap(places.resting).eye
        launchTileRow(
            chats: [Left(azimuth: 42, elevation: 0, distance: 1.55)],
            pages: [Left(azimuth: 0, elevation: 27, distance: 1.55)],
            around: eye, every: 0.1
        )
        let chat = "s_uitest"
        XCTAssertTrue(waitFor(timeout: 30) {
            guard let frame = self.places.resting, frame.windows.count == 2 else { return false }
            return frame.indicatorOpacity.values.allSatisfy { $0 <= 0.01 }
        }, "Default thresholds should hide both windows. Last report: \(String(describing: places.all.last))")
        let original = try XCTUnwrap(places.resting)
        let page = try XCTUnwrap(original.windows.keys.first { $0 != chat })

        func opacity(
            at horizontal: Double, _ vertical: Double, chat chatRange: ClosedRange<Double>, page pageRange: ClosedRange<Double>
        ) throws -> Places.Place {
            buttons.setIndicatorAppearance(horizontal: horizontal, vertical: vertical)
            XCTAssertTrue(waitFor(timeout: 8) { self.buttons.isPressed })
            XCTAssertTrue(waitFor(timeout: 8) {
                let frames = self.places.all.suffix(3)
                guard frames.count == 3 else { return false }
                func settled(_ key: String, in range: ClosedRange<Double>) -> Bool {
                    let opacity = frames.map { $0.indicatorOpacity[key] ?? 0 }
                    return opacity.allSatisfy { range.contains($0) } && opacity.max()! - opacity.min()! < 0.02
                }
                return settled(chat, in: chatRange) && settled(page, in: pageRange)
            }, "At \(horizontal)°, \(vertical)°: \(places.all.last?.indicatorOpacity ?? [:])")
            let last = try XCTUnwrap(places.all.last)
            XCTAssertEqual(last.windows, original.windows)
            print("PWI APPEARANCE \(horizontal)°, \(vertical)°: chat \(last.indicatorOpacity[chat] ?? 0), browser \(last.indicatorOpacity[page] ?? 0)")
            return last
        }

        _ = try opacity(at: 38, 30, chat: 0.08...0.85, page: 0...0.01)
        let chatShown = try opacity(at: 25, 30, chat: 0.99...1, page: 0...0.01)
        _ = try opacity(at: 25, 23, chat: 0.99...1, page: 0.08...0.9)
        let both = try opacity(at: 25, 14, chat: 0.99...1, page: 0.99...1)
        let pageShown = try opacity(at: 55, 14, chat: 0...0.01, page: 0.99...1)
        _ = try opacity(at: 55, 40, chat: 0...0.01, page: 0...0.01)

        // The two indicators reach their same safe-area locations when the other threshold changes.
        for (key, first, next) in [(chat, chatShown, both), (page, both, pageShown)] {
            let angles = try XCTUnwrap(first.indicators[key]).suffix(2)
            let laterAngles = try XCTUnwrap(next.indicators[key]).suffix(2)
            for (was, now) in zip(angles, laterAngles) { XCTAssertEqual(was, now, accuracy: 0.2) }
        }

        // Restore preferences for the other layout fixtures in this simulator.
        _ = try opacity(at: 45, 30, chat: 0...0.01, page: 0...0.01)
    }

    /// With nine windows out of view and the safe area set to its default, smallest, largest and
    /// lopsided while the space is open, up and down or left and right, and with both sides saved
    /// together as earlier builds saved them, the indicators go to its edge at once, each clear of the others
    /// and the agent bar and pointing at its window, and the agent bar stays where it is.
    func testIndicatorsFollowTheSafeAreaAsItIsSet() throws {
        launchTileRow(chats: [Left(azimuth: 0, elevation: 0, distance: 1.5)], around: [0, 1.4, 0, 0])
        XCTAssertTrue(waitFor(timeout: 60) { self.places.resting != nil }, "the window never came to rest")
        let eye = try XCTUnwrap(places.resting).eye
        launchTileRow(chats: Self.allRound.chats, pages: Self.allRound.pages, around: eye)
        try checkIndicators("the default safe area", count: 9, areInPlace: false)
        let bar = try XCTUnwrap(places.all.last).bar
        for (name, area) in [
            ("the default safe area", []), ("the smallest safe area", [8, 8, 15]), ("the largest safe area", [30, 30, 45]),
            ("a low safe area", [8, 30, 30]), ("a high safe area", [30, 8, 20]),
            ("a safe area wide to the right", [18, 18, 15, 45]), ("a safe area wide to the left", [12, 24, 40, 20]),
            ("the default safe area again", []),
        ] as [(String, [Double])] {
            buttons.setSafeArea(area)
            XCTAssertTrue(waitFor(timeout: 10) { self.buttons.isPressed }, name)
            places.reset()
            try checkIndicators(name, count: 9, areInPlace: false)
            // Top, bottom, left and right; three saved angles are the top, bottom and both sides.
            let saved = area.isEmpty ? [18, 18, 30] : area
            let place = try XCTUnwrap(places.all.last), limits = saved.count == 3 ? saved + [saved[2]] : saved
            for (key, shown) in place.indicators {
                let center = SIMD2(shown[15], shown[16])
                let past = [center.y - limits[0], -center.y - limits[1], -center.x - limits[2], center.x - limits[3]].max()!
                // Nine do not all fit round the smallest, so there one may stand a line farther out.
                XCTAssertLessThan(past, area == [8, 8, 15] ? 4.2 : 0.2, "\(name): \(key) is outside it")
                // At the edge, or in a corner, which is rounded.
                XCTAssertGreaterThan(past, -2.6, "\(name): \(key) is not at its edge")
            }
            for (was, now) in zip(bar, place.bar) { XCTAssertEqual(was, now, accuracy: 0.001, "\(name): the agent bar moved") }
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// The head turns all the way round, past a chat up and behind and a page down and behind: their
    /// indicators keep pointing to them.
    func testIndicatorsPointToAWindowUpAndBehindAsTheHeadTurns() throws {
        launchTileRow(
            chats: [Left(azimuth: 0, elevation: 0, distance: 1.5, size: [480, 560]), Left(azimuth: 140, elevation: 42, distance: 1.6)],
            pages: [Left(azimuth: 165, elevation: -40, distance: 1.6)], around: [0, 1.4, 0, 0], every: 0.2,
            environment: ["TUNER_UITEST_HEAD_TURN": "30"]
        )
        XCTAssertTrue(waitFor(timeout: 60) { self.places.resting != nil }, "the windows never came to rest")
        XCTAssertTrue(waitFor(timeout: 40) {
            let turned = self.places.all.map { $0.eye[3] }
            return turned.contains { abs($0) > 3 } && (turned.last.map { abs($0) < 0.02 } ?? false)
        }, "the head did not turn round")
        sleep(3)
        var seen = 0
        for place in places.all.drop(while: { abs($0.eye[3]) <= 0.02 }) {
            for (key, shown) in place.indicators {
                seen += 1
                // The indicators swing after the head.
                XCTAssertLessThan(try offAim(shown, window: key, in: place), 20, "\(key) facing \(place.eye[3])")
            }
        }
        XCTAssertGreaterThan(seen, 15)
        XCTAssertEqual(app.state, .runningForeground)
    }

    private func checkIndicators(_ name: String, count: Int, areInPlace: Bool) throws {
        XCTAssertTrue(waitFor(timeout: 60) {
            self.places.resting != nil && self.places.all.suffix(3).allSatisfy { $0.indicators.count == count }
        }, "\(name): \(places.all.last?.indicators.count ?? 0) indicators, not \(count)")
        // Time for them to settle, and for captures.
        sleep(5)
        let place = try XCTUnwrap(places.all.last)
        var taken: [(name: String, low: SIMD2<Double>, high: SIMD2<Double>)] = []
        if let bar = [place.bar].first(where: { $0.count == 3 }), areInPlace || name != "gathered" {
            // Half the size of its field, in meters.
            let center = angles(of: bar, in: place), away = simd_length(offset(bar, in: place)), half = SIMD2(220, 16.5) / 1360 / away
            taken.append(("the agent bar", center - half, center + half))
        }
        for (key, shown) in place.indicators.sorted(by: { $0.key < $1.key }) {
            let center = angles(of: Array(shown[0..<3]), in: place)
            let off = try offAim(shown, window: key, in: place)
            print("INDICATOR \(name): \(key) at \(center * 180 / .pi), \(off) degrees off its window")
            XCTAssertLessThan(off, 4, "\(name): \(key) does not point at its window")
            if areInPlace {
                let way = heading(to: key, side: center.x, in: place)
                let apart = abs(remainder(atan2(center.y, center.x) - atan2(way.y, way.x), 2 * .pi)) * 180 / .pi
                XCTAssertLessThan(apart, 35, "\(name): \(key) is not at the edge of view toward its window")
            }
            let corners = [angles(of: Array(shown[9..<12]), in: place), angles(of: Array(shown[12..<15]), in: place)]
            let low = simd_min(corners[0], corners[1]), high = simd_max(corners[0], corners[1])
            for other in taken {
                let overlap = simd_min(high, other.high) - simd_max(low, other.low)
                XCTAssertFalse(overlap.x > 0 && overlap.y > 0, "\(name): \(key) covers \(other.name)")
            }
            taken.append((key, low, high))
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// From the eye to a point in the space, with the way the eye faces ahead, at -Z.
    private func offset(_ point: [Double], in place: Places.Place) -> SIMD3<Double> {
        let eye = place.eye, from = SIMD3(point[0] - eye[0], point[1] - eye[1], point[2] - eye[2])
        return SIMD3(from.x * cos(eye[3]) + from.z * sin(eye[3]), from.y, from.z * cos(eye[3]) - from.x * sin(eye[3]))
    }

    /// To the right and up, in radians.
    private func angles(of point: [Double], in place: Places.Place) -> SIMD2<Double> {
        let from = offset(point, in: place)
        return SIMD2(atan2(from.x, -from.z), atan2(from.y, hypot(from.x, from.z)))
    }

    /// The way to turn to a window: one behind counts as straight out to the `side` its indicator is on.
    private func heading(to window: String, side: Double, in place: Places.Place) -> SIMD3<Double> {
        let from = offset(place.drawn[window] ?? [0, 0, 0], in: place)
        return simd_normalize(from.z > 0 ? SIMD3(hypot(from.x, from.z) * (side < 0 ? -1 : 1), from.y, 0) : from)
    }

    /// How far, in degrees as seen, an indicator's point is turned from the way to its window.
    private func offAim(_ shown: [Double], window: String, in place: Places.Place) throws -> Double {
        let root = simd_normalize(offset(Array(shown[3..<6]), in: place)), tip = simd_normalize(offset(Array(shown[6..<9]), in: place))
        let end = heading(to: window, side: root.x, in: place)
        func across(_ way: SIMD3<Double>) -> SIMD3<Double> { simd_normalize(way - simd_dot(way, root) * root) }
        return acos(min(max(simd_dot(across(tip), across(end)), -1), 1)) * 180 / .pi
    }

    private func waitFor(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }
}
