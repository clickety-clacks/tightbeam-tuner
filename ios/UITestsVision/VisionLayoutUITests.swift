import XCTest
import simd

/// The Immersive Space's layout in the running app: a page's window opens in front, popping in as
/// the window it covers moves aside; two fists turn the turntable; and the page is dragged over a
/// neighbour, which peeks out beside it, rests while the page does, moves on as it does, and springs
/// back when it leaves. The fists then raise and lower everything and flick it outward, and the page is dragged
/// over a neighbour again, far out. Tile Row then spreads the windows around the user, from there and
/// from windows left in several other ways. The Immersive Space's panels are not exposed to UI tests, so the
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
            /// The eye's place, and the azimuth it faces.
            var eye: [Double]
            /// The middle of the agent bar's field.
            var bar: [Double]
            /// Each indicator in sight: its center, where its point grows from, the point's tip, and the
            /// lower left and upper right corners of its body.
            var indicators: [String: [Double]]
        }

        private let lock = NSLock()
        private var places: [Place] = []

        func reset() { lock.withLock { places = [] } }
        func add(_ query: [String: String]) {
            func read(_ name: String) -> [String: [Double]]? {
                try? JSONDecoder().decode([String: [Double]].self, from: Data((query[name] ?? "").utf8))
            }
            guard let windows = read("windows"), let drawn = read("drawn"), let eye = read("eye")?["eye"] else { return }
            let place = Place(windows: windows, drawn: drawn, eye: eye, bar: read("bar")?["bar"] ?? [], indicators: read("indicators") ?? [:])
            lock.withLock { places.append(place) }
        }

        var all: [Place] { lock.withLock { places } }

        /// The last report, once nothing moves.
        var resting: Place? {
            let latest = lock.withLock { places }.suffix(2)
            guard latest.count == 2, let last = latest.last, let first = latest.first, !last.windows.isEmpty,
                  last.windows == first.windows, last.drawn == first.drawn else { return nil }
            return last
        }
    }

    /// Presses the space's buttons by name, through the app (`UITestControls`).
    private final class Buttons: @unchecked Sendable {
        private struct Step: Encodable {
            var number = 0
            var press: String?
        }

        private struct Report: Decodable {
            var done: Int
            var found: Bool
            var buttons: [String]
        }

        private let lock = NSLock()
        private var step = Step()
        private var report: Report?

        func reset() { lock.withLock { (step, report) = (Step(), nil) } }
        func shows(_ name: String) -> Bool { lock.withLock { report?.buttons.contains(name) ?? false } }
        func press(_ name: String) { lock.withLock { step = Step(number: step.number + 1, press: name) } }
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
    private static let agents = ["Layout Second Agent", "Layout Third Agent"]

    override func setUp() async throws {
        continueAfterFailure = false
        server = try await PageServer.start(
            pages: [
                "/chat": UITestChat.page,
                "/page": "<!doctype html><html><head><title>Opened Page</title>\(UITestChat.style)</head><body><h1>Opened page</h1></body></html>",
            ],
            routes: [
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
            ]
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
        app.launchEnvironment["TUNER_UITEST_WINDOW_REPORT"] = server.url("/windows").absoluteString
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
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
        // The turntable has been turned, raised and pushed out, and the windows are still a row.
        try checkTileRow("after the fists", inRow: 4)
        XCTAssertEqual(app.state, .runningForeground)
    }

    // MARK: - Tile Row

    /// A window `distance` meters from the eye, `azimuth` degrees to the right of straight ahead and
    /// `elevation` degrees up, `size` points across.
    private struct Left {
        var azimuth: Double, elevation: Double, distance: Double
        var size: [Double] = [680, 760]
    }

    func testTileRowSpreadsTheWindowsAtEyeLevelAroundTheUser() throws {
        // Where the eye is in the simulator, to leave the windows around it.
        launchTileRow(chats: [Left(azimuth: 0, elevation: 0, distance: 1.5)], around: [0, 1.4, 0, 0])
        try checkTileRow("one", inRow: 1)
        let eye = try XCTUnwrap(places.resting).eye

        launchTileRow(chats: [
            Left(azimuth: -32, elevation: 8, distance: 1.3), Left(azimuth: -8, elevation: -7, distance: 2),
            Left(azimuth: 27, elevation: 3, distance: 1.6),
        ], around: eye)
        try checkTileRow("three scattered in front", inRow: 3)

        launchTileRow(
            chats: [Left(azimuth: -25, elevation: 2, distance: 1.5, size: [480, 700]), Left(azimuth: 172, elevation: 0, distance: 1.7)],
            pages: [Left(azimuth: 8, elevation: -3, distance: 1.6, size: [1300, 800]), Left(azimuth: 50, elevation: 5, distance: 1.8, size: [900, 600])],
            around: eye
        )
        try checkTileRow("a mix of widths, one behind", inRow: 4)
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

        // Six a little above eye level and five below, crowded together in front.
        let crowd = (0..<11).map { index -> Left in
            let isAbove = index < 6
            let azimuth = Double(index % 6) * 14, distance = Double(index % 4) * 0.15
            return Left(azimuth: azimuth - (isAbove ? 40.0 : 35.0), elevation: isAbove ? 5 : -8, distance: 1.4 + distance)
        }
        launchTileRow(chats: crowd, around: eye)
        try checkTileRow("too many for the semicircle", inRow: 11)

        launchTileRow(chats: [
            Left(azimuth: -20, elevation: 0, distance: 1.6), Left(azimuth: 0, elevation: -4, distance: 1.5), Left(azimuth: 22, elevation: 3, distance: 1.6),
            Left(azimuth: -6, elevation: 26, distance: 1.8), Left(azimuth: 12, elevation: -28, distance: 1.8),
        ], around: eye)
        try checkTileRow("one high and one low", inRow: 3)

        launchTileRow(chats: (0..<20).map { Left(azimuth: Double($0) * 17 - 160, elevation: 0, distance: 1.5) }, around: eye)
        try checkTileRow("too many for the full circle", inRow: 20)
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Opens Immersive with windows left at these places around `eye` in an earlier visit, or, with
    /// none, as it was when it quit.
    private func launchTileRow(
        chats: [Left]?, pages: [Left] = [], around eye: [Double], environment: [String: String] = [:]
    ) {
        app?.terminate()
        places.reset()
        buttons.reset()
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_WINDOW_REPORT"] = server.url("/windows").absoluteString
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchEnvironment.merge(environment) { $1 }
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
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: chats.indices.dropFirst().map { "Tile Agent \($0 + 1)" })
        app.launchArguments += [
            "-immersiveChatLayout.v1", layout(chats.enumerated().map { ($0 == 0 ? "s_uitest" : "s_uitest\($0 + 1)", $1) }),
            "-immersiveBrowserLayout.v1", layout(Array(zip(addresses, pages))),
        ]
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 30))
        immersive.tap()
    }

    /// Chooses Tile Row in the space's menu and checks what it did: the windows within 20° of eye
    /// level, and no others, now stand at one distance and height around the user, in the order they
    /// were in, with even gaps between their edges, centered ahead, and behind only as far as they need.
    private func checkTileRow(_ name: String, inRow count: Int) throws {
        XCTAssertTrue(waitFor(timeout: 60) { self.places.resting != nil }, "\(name): the windows never came to rest")
        let before = try XCTUnwrap(places.resting, name)
        for button in ["Menu", "Tile Row"] {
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

        let row = Set(before.windows.filter { abs(elevation($0.value)) <= 20 * .pi / 180 }.keys)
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
            let half = place.suffix(2).map { $0 / 1360 / 2 }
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
        guard let gap = gaps.first else { return }
        for other in gaps { XCTAssertEqual(other, gap, accuracy: 0.1, "\(name): uneven") }
        XCTAssertGreaterThan(gap, 2.4, "\(name): too close")
        // Half a gap at each end makes it a semicircle, unless it needs more.
        if gap > 2.6 { XCTAssertEqual(reach + gap, 180, accuracy: 0.2, name) }
        XCTAssertLessThan(reach + gap, 360.2, name)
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

        launchTileRow(chats: Self.allRound.chats, pages: Self.allRound.pages, around: eye)
        try checkIndicators("all round", count: 9, areInPlace: true)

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

    /// The head turns all the way round, past a chat up and behind and a page down and behind: their
    /// indicators keep pointing to them.
    func testIndicatorsPointToAWindowUpAndBehindAsTheHeadTurns() throws {
        launchTileRow(
            chats: [Left(azimuth: 0, elevation: 0, distance: 1.5, size: [480, 560]), Left(azimuth: 140, elevation: 42, distance: 1.6)],
            pages: [Left(azimuth: 165, elevation: -40, distance: 1.6)], around: [0, 1.4, 0, 0], environment: ["TUNER_UITEST_HEAD_TURN": "30"]
        )
        XCTAssertTrue(waitFor(timeout: 60) { self.places.resting != nil }, "the windows never came to rest")
        XCTAssertTrue(waitFor(timeout: 40) {
            let turned = self.places.all.map { $0.eye[3] }
            return turned.contains { abs($0) > 3 } && (turned.last.map { abs($0) < 0.02 } ?? false)
        }, "the head did not turn round")
        sleep(3)
        var seen = 0
        for place in places.all {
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
