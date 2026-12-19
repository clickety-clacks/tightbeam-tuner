import XCTest
import simd

/// Enters Immersive with many windows floating and holds one fist closed with the arm in several
/// poses, which the app does when launched for this test since the simulator tracks no hands. The
/// app draws the arm and reports what it has drawn in 3D, and the test looks at it from each eye:
/// the ring lies flat on the arm and runs beneath every indicator, the arm covers nothing, and the
/// indicators are level and face the eye, on their own sides and clear of each other. To see it,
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

    func testTheRingLiesOnTheArmAndRunsBeneathTheIndicators() throws {
        try checkDrawn(Self.poses, agents: Self.agents)
    }

    /// More windows out of view, so eight or more indicators share a side.
    func testManyIndicatorsOnASideGoRoundTheRing() throws {
        let most = try checkDrawn([Self.poses[1], Self.poses[0]], agents: (2...26).map { "Ring Agent \($0)" })
        XCTAssertGreaterThanOrEqual(most, 8)
    }

    /// Browser windows out of view too, with enough chats for flags and tabs to share each side.
    func testFlagsAndBrowserTabsGoRoundTheRingTogether() throws {
        try checkDrawn([Self.poses[0], Self.poses[4], Self.poses[5]], agents: Self.agents, pages: 4)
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
        XCTAssertGreaterThan(simd_dot(simd_normalize(center - eye), simd_normalize(palm - eye)), 0.9999, pose)
        // Flat on the arm, unless the eye would see it nearly edge-on: then it leans a little open.
        let sight = simd_normalize(palm - eye), least = sin(18 * Float.pi / 180)
        XCTAssertGreaterThan(abs(simd_dot(normal, sight)), least - 0.01, "\(pose): the ring is seen edge-on")
        if abs(forearm.y) < 0.9 {
            let across = simd_normalize(simd_cross(forearm, SIMD3(0, 1, 0)))
            if abs(simd_dot(simd_cross(across, forearm), sight)) > least {
                XCTAssertEqual(simd_dot(normal, forearm), 0, accuracy: 0.02, "\(pose): the ring is not along the forearm")
                XCTAssertEqual(simd_dot(normal, across), 0, accuracy: 0.12, "\(pose): the ring leans across the arm")
            }
        } else {
            XCTAssertEqual(simd_dot(normal, forearm), 0, accuracy: 0.02, "\(pose): the ring is not along the forearm")
        }

        // What the eye sees: across and up from the way to the palm, level with the floor.
        func seen(_ place: SIMD3<Float>) -> SIMD2<Float> {
            let offset = place - eye, toPalm = palm - eye
            let ahead = simd_normalize(SIMD3(toPalm.x, 0, toPalm.z)), right = simd_cross(ahead, SIMD3(0, 1, 0))
            let x = simd_dot(offset, right), z = simd_dot(offset, ahead)
            return SIMD2(atan2(x, z), atan2(offset.y, hypot(x, z)))
        }
        /// Whether the arm is between `eye` and `place`.
        func isCovered(_ place: SIMD3<Float>, from eye: SIMD3<Float>) -> Bool {
            let far = simd_distance(place, eye), direction = (place - eye) / far
            return report.arm.contains { ball in
                let toBall = point(ball) - eye, along = simd_dot(direction, toBall)
                let off = simd_length_squared(toBall) - along * along
                guard off < ball[3] * ball[3] else { return false }
                let entry = along - (ball[3] * ball[3] - off).squareRoot()
                return entry > 0 && entry < far
            }
        }
        // The ring's line, with more points than were reported.
        let line = ring.indices.flatMap { index in
            (0..<8).map { ring[index] + (ring[(index + 1) % ring.count] - ring[index]) * Float($0) / 8 }
        }
        let eyes = zip(["left", "right"], report.eyes.map(point)).map { (name: $0, place: $1) }
        XCTAssertEqual(simd_distance(eyes[0].place, eyes[1].place), 0.064, accuracy: 0.001, pose)
        let head = eye
        for eye in eyes {
            XCTAssertFalse(line.contains { isCovered($0, from: eye.place) }, "\(pose): the arm covers the ring from the \(eye.name) eye")
        }

        // Also one faded because its window is partly in view.
        let flags = report.flags.filter { $0.opacity > 0.05 }
        XCTAssertGreaterThanOrEqual(flags.count, 4, pose)
        XCTAssertEqual(Set(flags.map(\.isRight)), [true, false], pose)
        for flag in flags {
            let name = "\(pose): \(flag.name)"
            let corners = flag.corners.map(point)
            let middle = corners.reduce(.zero, +) / 4
            let right = simd_normalize(corners[1] - corners[0]), up = simd_normalize(corners[3] - corners[0])
            XCTAssertEqual(right.y, 0, accuracy: 0.01, "\(name) is not level")
            XCTAssertGreaterThan(simd_dot(simd_cross(right, up), simd_normalize(eye - middle)), 0.999, "\(name) does not face the eye")
            let normal = simd_cross(right, up)
            for eye in eyes {
                XCTAssertFalse((corners + [middle]).contains { isCovered($0, from: eye.place) }, "\(name) is covered by the arm from the \(eye.name) eye")
                // The bits of the line the eye sees where the flag is, and how far behind it they are.
                var isOver = false, isDrawnOver = false
                for (index, place) in line.enumerated() {
                    let reach = simd_dot(middle - eye.place, normal) / simd_dot(place - eye.place, normal)
                    let offset = eye.place + (place - eye.place) * reach - middle
                    guard reach > 0, abs(simd_dot(offset, right)) < simd_distance(corners[0], corners[1]) / 2,
                          abs(simd_dot(offset, up)) < simd_distance(corners[0], corners[3]) / 2 else { continue }
                    isOver = isOver || reach > 1
                    // See-through things are drawn the furthest first, going by the middle of each.
                    let piece = ring[(index + 4) / 8 % ring.count]
                    isDrawnOver = isDrawnOver || simd_distance(piece, head) < simd_distance(middle, head)
                }
                XCTAssertFalse(isOver, "The line is in front of \(name) from the \(eye.name) eye")
                XCTAssertFalse(isDrawnOver, "The line is drawn over \(name) from the \(eye.name) eye")
            }

            let outline = corners.map(seen)
            let low = outline.reduce(outline[0], simd_min), high = outline.reduce(outline[0], simd_max)
            XCTAssertEqual(flag.isRight, (low.x + high.x) / 2 > 0, "\(name) changed sides")
            // Its center is on the ring as seen, and no more than a little in front of it.
            let toward = simd_normalize(middle - eye), center = seen(middle)
            let nearest = line.min { simd_distance(seen($0), center) < simd_distance(seen($1), center) }!
            XCTAssertLessThan(simd_distance(seen(nearest), center), 0.5 * .pi / 180, "\(name) is not on the ring")
            XCTAssertLessThan(simd_dot(nearest - middle, toward), 0.05, "\(name) is far off the ring")
        }
        for eye in eyes {
            for (index, one) in flags.enumerated() {
                for other in flags[(index + 1)...] {
                    XCTAssertTrue(
                        isApart(one.corners.map { point($0) - eye.place }, other.corners.map { point($0) - eye.place }),
                        "\(pose): \(one.name) overlaps \(other.name) from the \(eye.name) eye"
                    )
                }
            }
        }
    }

    /// Whether two flat shapes, their corners in order, do not overlap as seen from the origin: a
    /// plane through it along an edge of one has the other all on its far side.
    private func isApart(_ one: [SIMD3<Float>], _ other: [SIMD3<Float>]) -> Bool {
        [(one, other), (other, one)].contains { shape, rest in
            let middle = shape.reduce(.zero, +)
            return shape.indices.contains { index in
                let side = simd_cross(shape[index], shape[(index + 1) % shape.count])
                let outward = simd_dot(side, middle) > 0 ? -side : side
                return rest.allSatisfy { simd_dot(outward, $0) > -1e-7 }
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
    let eyes: [[Float]]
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
