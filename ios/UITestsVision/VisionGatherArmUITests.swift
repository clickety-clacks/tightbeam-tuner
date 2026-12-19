import XCTest
import simd

/// Enters Immersive with many windows floating and holds one fist closed with the arm in several
/// poses, which the app does when launched for this test since the simulator tracks no hands. The
/// app draws the arm and reports what it has drawn in 3D, and the test looks at it from the eye:
/// the ring lies flat on the arm, the arm covers nothing, and the indicators stand just above the
/// ring's line, level and facing the eye, on their own sides and clear of each other. To see it,
/// capture the simulator with `xcrun simctl io <device> screenshot` while this test runs; a UI
/// test's own screenshots are blank on visionOS.
@MainActor
final class VisionGatherArmUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!
    private let reports = Reports()

    private static let agents = ["Ring Second", "Ring Third Agent", "Ring Fourth", "Ring Fifth Long Agent", "Ring Sixth", "Ring Seventh Agent",
                                  "Ring Eighth", "Ring Ninth Agent", "Ring Tenth"]

    /// The palm's place from the eye in meters, and the way the forearm points.
    private static let poses = [
        ("level and pointing away", "0.05,-0.15,-0.42,0,0,-1"),
        ("tilted up 45 degrees", "0.05,-0.16,-0.42,0,1,-1"),
        ("level, across the body", "0,-0.18,-0.4,-1,0,-0.3"),
        ("pointing almost at the eye", "0.05,-0.15,-0.42,-0.05,0.17,0.38"),
        ("across the body and up", "0,-0.15,-0.42,-1,1,-0.2"),
        ("upright", "0.08,-0.12,-0.42,0,1,0"),
    ]

    override func setUp() async throws {
        continueAfterFailure = true
        let reports = reports
        server = try await PageServer.start(pages: ["/chat": UITestChat.page], routes: [
            "/arm": { request in
                reports.add(request.query["state"] ?? "")
                return PageServer.Response(body: "")
            },
        ])
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testTheRingLiesOnTheArmWithTheIndicatorsStandingClearOfItsLine() throws {
        try checkDrawn(Self.poses, agents: Self.agents)
    }

    /// More windows out of view, so five or more indicators share a side.
    func testManyIndicatorsOnASideStandCloseRoundTheFist() throws {
        let most = try checkDrawn([Self.poses[1], Self.poses[0]], agents: (2...14).map { "Ring Agent \($0)" })
        XCTAssertGreaterThanOrEqual(most, 5)
    }

    /// Browser windows out of view too, so flags and tabs share each side.
    func testFlagsAndBrowserTabsStandRoundTheFistTogether() throws {
        try checkDrawn([Self.poses[0], Self.poses[4], Self.poses[5]], agents: Array(Self.agents.prefix(6)), pages: 4)
    }

    /// Holds the arm in each of `poses` and checks what is drawn. With `pages`, that many browser
    /// windows float behind the chats. Returns the most indicators there were on a side.
    @discardableResult
    private func checkDrawn(_ poses: [(String, String)], agents: [String], pages: Int = 0) throws -> Int {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchEnvironment["TUNER_UITEST_GATHER_ARM"] = poses.map(\.1).joined(separator: " ")
        app.launchEnvironment["TUNER_UITEST_GATHER_ARM_REPORT"] = server.url("/arm").absoluteString
        if pages > 0 {
            // Two sites, so the tabs differ in width.
            app.launchEnvironment["TUNER_UITEST_FLOAT_PAGES"] = (0..<pages).map {
                "http://\($0 % 2 == 0 ? "localhost" : "127.0.0.1"):\(server.port)/chat"
            }.joined(separator: " ")
        }
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: agents)
        // No window places left by an earlier test, so the same ones are out of view every time.
        app.launchArguments += ["-immersiveChatLayout.v1", "{}", "-immersiveBrowserLayout.v1", "{}"]
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 20))
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20), "The window did not give way to Immersive")

        var most = 0
        for (index, (name, _)) in poses.enumerated() {
            // Each pose is held for 10 seconds; by 6 everything is at rest.
            let end = Date().addingTimeInterval(60)
            func settled() -> [ArmReport] { reports.all.filter { $0.pose == index && $0.held > 6 } }
            while settled().count < 3, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.25)) }
            let seen = settled()
            XCTAssertGreaterThanOrEqual(seen.count, 3, "No reports with the arm \(name)")
            for report in seen {
                check(report, name)
                let shown = report.flags.filter { $0.opacity > 0.5 }
                if pages > 0 {
                    for isRight in [true, false] {
                        let looks = Set(shown.filter { $0.isRight == isRight }.map(\.isTab))
                        XCTAssertEqual(looks, [true, false], "\(name): no mix of flags and tabs on the \(isRight ? "right" : "left")")
                    }
                }
                most = max(most, shown.filter(\.isRight).count, shown.filter { !$0.isRight }.count)
            }
        }
        XCTAssertEqual(app.state, .runningForeground)
        return most
    }

    private func check(_ report: ArmReport, _ pose: String) {
        XCTAssertEqual(report.lineOpacity, 0.25, accuracy: 0.001, pose)
        let eye = point(report.eye), palm = point(report.palm), forearm = simd_normalize(point(report.forearm))
        let ring = report.ring.map(point)
        let center = ring.reduce(.zero, +) / Float(ring.count)
        let normal = simd_normalize(simd_cross(ring[0] - center, ring[ring.count / 4] - center))

        // A real circle, flat along the arm, and round the fist as the eye sees it.
        for place in ring {
            XCTAssertEqual(simd_distance(place, center), simd_distance(ring[0], center), accuracy: 0.0005, pose)
            XCTAssertEqual(simd_dot(place - center, normal), 0, accuracy: 0.0005, pose)
        }
        XCTAssertEqual(simd_dot(normal, forearm), 0, accuracy: 0.02, "\(pose): the ring is not along the forearm")
        XCTAssertGreaterThan(simd_dot(simd_normalize(center - eye), simd_normalize(palm - eye)), 0.9999, pose)
        if abs(forearm.y) < 0.9 {
            let across = simd_normalize(simd_cross(forearm, SIMD3(0, 1, 0)))
            XCTAssertEqual(simd_dot(normal, across), 0, accuracy: 0.12, "\(pose): the ring leans across the arm")
        }

        // What the eye sees: across and up from the way to the palm, level with the floor.
        func seen(_ place: SIMD3<Float>) -> SIMD2<Float> {
            let offset = place - eye, toPalm = palm - eye
            let ahead = simd_normalize(SIMD3(toPalm.x, 0, toPalm.z)), right = simd_cross(ahead, SIMD3(0, 1, 0))
            let x = simd_dot(offset, right), z = simd_dot(offset, ahead)
            return SIMD2(atan2(x, z), atan2(offset.y, hypot(x, z)))
        }
        func isCovered(_ place: SIMD3<Float>) -> Bool {
            let far = simd_distance(place, eye), direction = (place - eye) / far
            return report.arm.contains { ball in
                let toBall = point(ball) - eye, along = simd_dot(direction, toBall)
                let off = simd_length_squared(toBall) - along * along
                guard off < ball[3] * ball[3] else { return false }
                let entry = along - (ball[3] * ball[3] - off).squareRoot()
                return entry > 0 && entry < far
            }
        }
        XCTAssertFalse(ring.contains(where: isCovered), "\(pose): the arm covers the ring")

        let line = ring.map(seen)
        let flags = report.flags.filter { $0.opacity > 0.5 }
        XCTAssertGreaterThanOrEqual(flags.count, 4, pose)
        XCTAssertEqual(Set(flags.map(\.isRight)), [true, false], pose)
        var boxes: [(name: String, low: SIMD2<Float>, high: SIMD2<Float>)] = []
        for flag in flags {
            let name = "\(pose): \(flag.name)"
            let corners = flag.corners.map(point)
            let middle = corners.reduce(.zero, +) / 4
            let right = simd_normalize(corners[1] - corners[0]), up = simd_normalize(corners[3] - corners[0])
            XCTAssertEqual(right.y, 0, accuracy: 0.01, "\(name) is not level")
            XCTAssertGreaterThan(simd_dot(simd_cross(right, up), simd_normalize(eye - middle)), 0.999, "\(name) does not face the eye")
            XCTAssertFalse((corners + [middle]).contains(where: isCovered), "\(name) is covered by the arm")

            let outline = corners.map(seen)
            let low = outline.reduce(outline[0], simd_min), high = outline.reduce(outline[0], simd_max)
            XCTAssertEqual(flag.isRight, (low.x + high.x) / 2 > 0, "\(name) changed sides")
            for (index, from) in line.enumerated() {
                let to = line[(index + 1) % line.count]
                for step in 0..<8 {
                    let place = from + (to - from) * Float(step) / 8
                    guard place.x > low.x, place.x < high.x else { continue }
                    XCTAssertLessThan(place.y, low.y, "The line is not below \(name)")
                }
            }
            boxes.append((flag.name, low, high))
        }
        for (index, one) in boxes.enumerated() {
            for other in boxes[(index + 1)...] {
                let apart = simd_max(one.low, other.low) - simd_min(one.high, other.high)
                XCTAssertGreaterThan(max(apart.x, apart.y), 0, "\(pose): \(one.name) overlaps \(other.name)")
            }
        }
        // Each is as close in as it fits, with room for its flame: the lowest on each side just
        // above the line and each of the others just above the one below it, with its near end
        // against the line, the fist's room or the middle.
        let flame = 0.76 * Float.pi / 180, slack = 0.6 * Float.pi / 180
        let fistRadius = atan(0.05 / simd_distance(palm, eye)) + .pi / 180, fistHeight = seen(palm).y
        for isRight in [true, false] {
            let sign: Float = isRight ? 1 : -1
            let outline = line.map { SIMD2($0.x * sign, $0.y) }
            let side = zip(flags, boxes).filter { $0.0.isRight == isRight }.map(\.1).sorted { $0.low.y < $1.low.y }
            var below: Float?
            for box in side {
                let name = "\(pose): \(box.name)"
                let near = min(box.low.x * sign, box.high.x * sign) - flame
                let bottom = box.low.y - flame
                if let below {
                    XCTAssertEqual(bottom - flame, below, accuracy: slack, "\(name) does not stand on the one below it")
                } else {
                    let end = outline.max { $0.x < $1.x }!
                    let top = outline.filter { $0.x > near - slack }.map(\.y).max() ?? end.y
                    XCTAssertLessThan(bottom, top + slack, "\(name) is far above the line")
                }
                let beside = max(bottom - fistHeight, fistHeight - (box.high.y + flame), 0)
                let reach = max(
                    outline.filter { $0.y > bottom - slack }.map(\.x).max() ?? 0,
                    max(fistRadius * fistRadius - beside * beside, 0).squareRoot(), 0
                )
                XCTAssertLessThan(near, reach + 2 * slack, "\(name) stands off to the side")
                below = box.high.y
            }
        }
    }

    private func point(_ values: [Float]) -> SIMD3<Float> { SIMD3(values[0], values[1], values[2]) }
}

/// What the app told the test it has drawn.
private struct ArmReport: Decodable {
    struct Flag: Decodable {
        let name: String
        let isRight: Bool
        let opacity: Float
        let corners: [[Float]]

        /// A browser window's tab, not a chat's flag.
        var isTab: Bool { name.hasPrefix("browser:") }
    }

    let pose: Int
    let held: Float
    let eye: [Float]
    let palm: [Float]
    let forearm: [Float]
    let arm: [[Float]]
    let ring: [[Float]]
    let lineOpacity: Float
    let flags: [Flag]
}

/// The app's reports. The server's routes run on its own queue.
private final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var reports: [ArmReport] = []

    var all: [ArmReport] { lock.withLock { reports } }

    func add(_ state: String) {
        guard let report = try? JSONDecoder().decode(ArmReport.self, from: Data(state.utf8)) else { return }
        lock.withLock { reports.append(report) }
    }
}
