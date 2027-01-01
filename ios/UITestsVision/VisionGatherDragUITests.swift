import XCTest
import simd

/// Drags a chat and a web page from the middle of their content while a fist gathers the
/// indicators: the window moves with the hand and is fully visible, the gather stays up, a fist
/// opening mid-drag drops nothing, a short pinch focuses a window, and afterwards nothing is
/// left in front of the window to take its taps. Also how long a gather hides the user's hands.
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
        server = try await PageServer.start(pages: [
            "/chat": Self.page, "/page": Self.page, "/resizable": Self.resizablePage, "/continued": Self.resizablePage,
        ], routes: [
            "/go": { _ in PageServer.Response(body: hands.destination) },
            "/event": { request in
                hands.pageSaw(request.query["what"] ?? "")
                return PageServer.Response(body: "")
            },
            "/hands": { request in PageServer.Response(body: hands.answer(request.query["state"] ?? "")) },
            "/controls": { request in PageServer.Response(body: hands.answerControls(request.query["state"] ?? "")) },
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

    func testWindowChromeTargetsAndResizeHoverInImmersive() throws {
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchArguments += UITestChat.seededDefaults()
        app.launch()
        enterImmersive()
        let key = "s_uitest"
        let leading = "chat-resize-leading-\(key)"
        let trailing = "chat-resize-trailing-\(key)"
        let bar = "chat-grab-handle-\(key)"

        func press(_ label: String) {
            XCTAssertTrue(waitUntil(10) { hands.buttons.contains(label) }, label)
            hands.press(label)
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        }

        func shot(_ name: String) {
            print("W8_SHOT \(name)")
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        }

        func aim(_ x: Float, _ y: Float, expecting name: String?) {
            hands.set { $0.pinch = .init(window: key, at: [x, y], moved: [0, 0, 0]) }
            wait("the injected pinch at \(x), \(y) to aim at \(name ?? "no collider")", for: 5) {
                $0.pinchDown && $0.aimed == name
            }
        }

        func release() {
            hands.set { $0.pinch = nil }
            wait("the injected pinch to end", for: 5) { !$0.pinchDown && $0.pinched == nil }
        }

        press("Hide \(leading)")
        press("Hide \(trailing)")
        shot("idle")
        press("Reveal \(leading)")
        shot("revealed")
        press("Hide \(leading)")
        shot("faded")

        let before = try XCTUnwrap(hands.report?.window(key))
        let halfWidth = before.size[0] / 2720
        let halfHeight = before.size[1] / 2720
        aim(-halfWidth + 0.018, -halfHeight + 0.018, expecting: nil)
        release()
        aim(0, -halfHeight - 0.043, expecting: bar)
        release()
        aim(-halfWidth - 0.014, -halfHeight + 0.008, expecting: leading)
        hands.set { $0.pinch?.moved = [-0.07, -0.04, 0] }
        wait("the leading corner to resize the window while hover stays inactive", for: 8) {
            $0.pinched == leading && ($0.window(key)?.size[0] ?? 0) > before.size[0] + 12
        }
        shot("resizing")
        release()
        shot("released")

        let resized = try XCTUnwrap(hands.report?.window(key))
        aim(resized.size[0] / 2720 + 0.014, -resized.size[1] / 2720 + 0.008, expecting: trailing)
        release()
        wait("the chat page to load", for: 10) { _ in self.hands.events.contains("loaded") }
        hands.clearEvents()
        press("Reload Chat")
        wait("Reload Chat to reload the page", for: 10) { _ in self.hands.events.contains("loaded") }
        // The Menu is shown while the Agent Bar is activated.
        press("Open Agent Search")
        press("Menu")
        XCTAssertTrue(waitUntil(10) { hands.buttons.contains("Exit Immersive") }, "The right-hand Menu did not open")
        press("Close Chat")
        wait("the close action to close the chat", for: 10) { $0.window(key) == nil }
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

    func testBrowserResizesFromBothCornersAndKeepsItsViewportOnReturn() throws {
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchEnvironment["TUNER_UITEST_FLOAT_PAGES"] = server.url("/resizable").absoluteString
        app.launchEnvironment["TUNER_UITEST_WINDOW_MOMENTUM_STORE"] = "BrowserResizeTests.\(UUID())"
        // The isolated layout store starts empty. Launch arguments that force an empty layout
        // would also override the placement this test saves for the second launch.
        app.launchArguments = UITestChat.seededDefaults()
        app.launch()
        enterImmersive()

        let opened = try XCTUnwrap(hands.report?.windows.first { $0.key.hasPrefix("browser:") })
        let key = opened.key
        func window() throws -> DragReport.Window { try XCTUnwrap(hands.report?.window(key)) }
        func viewport(after event: String) -> [Float]? {
            hands.events.last { $0.hasPrefix(event + ":") }?
                .split(separator: ":").dropFirst().compactMap { Float($0) }
        }
        func waitForViewport(_ event: String, near size: [Float]) {
            XCTAssertTrue(waitUntil(10) {
                viewport(after: event).map { measured in
                    measured.count == 2 && zip(measured, size).allSatisfy { abs($0 - $1) < 4 }
                } == true
            }, "Expected WebKit viewport near \(size); got \(String(describing: viewport(after: event)))")
        }
        func release() {
            hands.set { $0.pinch = nil }
            wait("the hand to release the window", for: 5) { !$0.pinchDown && $0.pinched == nil }
        }

        XCTAssertTrue(waitUntil(15) { viewport(after: "loaded") != nil })
        let originalViewport = try XCTUnwrap(viewport(after: "loaded"))
        XCTAssertEqual(originalViewport.count, 2)
        let cornerDrags: [(String, Float, Float)] = [("leading", -1, 1), ("trailing", 1, -0.65)]
        for (corner, outward, travel) in cornerDrags {
            let before = try window()
            let target = "chat-resize-\(corner)-\(key)"
            XCTAssertTrue(waitUntil(10) { hands.buttons.contains("Reveal \(target)") && hands.buttons.contains("Hide \(target)") })
            hands.press("Hide \(target)")
            let x = outward * (before.size[0] / 2720 + 0.014)
            let y = -before.size[1] / 2720 + 0.008
            // Begin on the corner collider, then move in the panel plane.
            hands.set { $0.pinch = .init(window: key, at: [x, y], moved: [0, 0, 0]) }
            wait("the \(corner) resize handle to be picked up", for: 5) { $0.pinched == target }
            let eye = point(try XCTUnwrap(hands.report?.eye))
            let normal = simd_normalize(eye - point(before.position))
            let right = simd_normalize(simd_cross([0, 1, 0], normal))
            let up = simd_cross(normal, right)
            let movement = travel * (outward * 0.05 * right - 0.035 * up)
            hands.set { $0.pinch?.moved = [movement.x, movement.y, movement.z] }
            wait("the \(corner) corner to reach the hand", for: 8) { report in
                guard let panel = report.window(key), let moved = report.pinchTravel else { return false }
                return simd_distance(self.point(moved), movement) < 0.001
                    && (panel.size[0] - before.size[0]) / travel > 40
                    && (panel.size[1] - before.size[1]) / travel > 40
            }
            let resized = try window().size
            let expectedViewport = zip(originalViewport, zip(resized, opened.size)).map { $0 + $1.0 - $1.1 }
            waitForViewport("viewport", near: expectedViewport)
            release()
        }

        let resized = try window()
        let bar = [Float(0), -resized.size[1] / 2720 - 0.012]
        hands.set { $0.pinch = .init(window: key, at: bar, moved: [0.12, 0.04, 0]) }
        wait("the browser bar to move the resized window", for: 8) {
            guard let panel = $0.window(key) else { return false }
            return $0.pinched == "chat-grab-handle-\(key)" && panel.isDragged
                && simd_distance(self.point(panel.position), self.point(resized.position)) > 0.09
        }
        release()
        let placed = try window()
        XCTAssertEqual(placed.size, resized.size)
        let expectedViewport = zip(originalViewport, zip(placed.size, opened.size)).map { $0 + $1.0 - $1.1 }
        XCTAssertTrue(waitUntil(10) { hands.buttons.contains("Reload Page") })
        hands.clearEvents()
        hands.press("Reload Page")
        waitForViewport("loaded", near: expectedViewport)

        app.terminate()
        hands.startOver()
        hands.clearReports()
        hands.clearEvents()
        app.launch()
        enterImmersive()
        let reopened = try XCTUnwrap(hands.report?.windows.first { $0.key.hasPrefix("browser:") })
        XCTAssertNotEqual(reopened.key, key)
        XCTAssertEqual(reopened.size, placed.size)
        XCTAssertLessThan(simd_distance(point(reopened.anchor), point(placed.anchor)), 0.005)
        waitForViewport("loaded", near: expectedViewport)

        // A GET form navigates in place, so the next page uses the restored viewport.
        hands.destination = "/continued"
        waitForViewport("continued", near: expectedViewport)
        let browsers = try XCTUnwrap(hands.report).windows.filter { $0.key.hasPrefix("browser:") }
        XCTAssertEqual(browsers.map(\.key), [reopened.key])
        XCTAssertEqual(try XCTUnwrap(browsers.first).size, placed.size)
    }

    func testATapCentersAWindowInTheCurrentRow() throws {
        try gatherWithWindowsInThreeRows()
        let key = "s_uitest2"
        let before = try position(of: key)
        let above = try position(of: "s_uitest3"), below = try position(of: "s_uitest4")
        try tapGatherSurface(of: key)
        wait("the same-row window to move straight ahead", for: 8) { self.isAhead(key, in: $0) }
        XCTAssertEqual(try position(of: key).y, before.y, accuracy: 0.015)
        XCTAssertLessThan(simd_distance(try position(of: "s_uitest3"), above), 0.015)
        XCTAssertLessThan(simd_distance(try position(of: "s_uitest4"), below), 0.015)
        XCTAssertFalse(hands.reports.contains { $0.window(key)?.isCoasting == true })
    }

    func testGatherAndIndicatorTapsCenterTheVisibleRowWithDepth() throws {
        let key = "s_uitest", neighbor = "s_uitest2"
        let target: Float = 1.15
        for (entry, angles) in [("gather", [15.0, 36.0]), ("indicator", [-60.0, -81.0])] {
            app.terminate()
            hands.set { $0.left = .none; $0.pinch = nil; $0.carry = nil }
            hands.clearReports()
            let places = zip([key, neighbor], angles).map { id, degrees in
                let angle = degrees * .pi / 180
                let values: [Double] = [1.55 * sin(angle), 1.45, -1.55 * cos(angle), 680, 760]
                return "<key>\(id)</key><array>" + values.map { "<real>\($0)</real>" }.joined() + "</array>"
            }.joined()
            app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
            app.launchArguments = UITestChat.seededDefaults(extraAgentNames: ["Neighbor"]) + [
                "-immersiveChatLayout.v1", "<plist version=\"1.0\"><dict>\(places)</dict></plist>",
                "-immersiveEdgeScaling.depthEnabled", "YES", "-immersiveEdgeScaling.depthTarget", String(target * 100),
            ]
            app.launch()
            enterImmersive()
            wait("the \(entry) row in its seed position", for: 15) {
                $0.windows.count == 2 && $0.window(key).map { abs($0.anchor[0]) > 0.3 } == true
            }
            hands.set { $0.left = .fist }
            wait("the one-fist gather", for: 10) { $0.isGathering }
            if entry == "gather" {
                try tapGatherSurface(of: key)
            } else {
                wait("the target peripheral indicator", for: 10) { $0.flags.contains { $0.name == key } }
                hands.set { $0.carry = .init(indicator: key, moved: [0, 0, 0], phase: .tapped, hand: "right") }
                wait("the indicator tap to focus", for: 5) { $0.isFocusing }
            }

            wait("the \(entry) tap to center and pull the drawn window", for: 12) {
                guard !$0.isFocusing, let panel = $0.window(key), !panel.isCarried else { return false }
                let eye = self.point($0.eye), drawn = self.point(panel.position) - eye
                return drawn.z < 0 && abs(drawn.x) < 0.005 && abs(simd_length(drawn) - target) < 0.005
            }
            let report = try XCTUnwrap(hands.report)
            print("DEPTH_CENTER UI \(entry): drawn center from eye \(try position(of: key) - point(report.eye))")
        }
    }

    func testGatherAndIndicatorFocusKeepGeneralForwardDuringAGlance() throws {
        let key = "s_uitest"
        for (entry, degrees) in [("gather", 22.0), ("indicator", -66.0)] {
            app.terminate()
            hands.set { $0.left = .none; $0.pinch = nil; $0.carry = nil }
            hands.clearReports()
            let azimuth = degrees * .pi / 180
            let values: [Double] = [1.55 * sin(azimuth), 1.4, -1.55 * cos(azimuth), 680, 760]
            let placement = values.map { "<real>\($0)</real>" }.joined()
            app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
            app.launchEnvironment["TUNER_UITEST_HEAD_LOOK"] = "720"
            app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
            app.launchArguments = UITestChat.seededDefaults() + [
                "-immersiveChatLayout.v1", "<plist version=\"1.0\"><dict><key>\(key)</key><array>\(placement)</array></dict></plist>",
                "-immersiveEdgeScaling.depthEnabled", "NO",
            ]
            app.launch()
            enterImmersive()
            wait("the saved window", for: 15) { $0.window(key) != nil }
            let facing = try XCTUnwrap(hands.report).headForward
            let heading = simd_normalize(SIMD2(facing[0], facing[2]))
            hands.set { $0.left = .fist }
            wait("the one-fist gather", for: 10) { $0.isGathering }
            if entry == "indicator" {
                wait("the peripheral flag", for: 10) { $0.flags.contains { $0.name == key } }
            }
            hands.look(-44)
            wait("the brief glance before \(entry)", for: 4) {
                simd_dot(simd_normalize(SIMD2($0.headForward[0], $0.headForward[2])), heading) < 0.79
            }
            if entry == "gather" {
                try tapGatherSurface(of: key)
            } else {
                hands.set { $0.carry = .init(indicator: key, moved: [0, 0, 0], phase: .tapped, hand: "right") }
                wait("the indicator tap to focus", for: 5) { $0.isFocusing }
            }
            hands.look(0)
            wait("the \(entry) window to center on the original heading", for: 12) {
                guard !$0.isFocusing, let window = $0.window(key), !window.isCarried else { return false }
                let offset = self.point(window.anchor) - self.point($0.eye)
                return simd_dot(simd_normalize(SIMD2(offset.x, offset.z)), heading) > 0.999
            }
            let final = try XCTUnwrap(hands.report)
            print("FORWARD FOCUS \(entry) heading=\(heading) anchor=\(try XCTUnwrap(final.window(key)).anchor) eye=\(final.eye)")
        }
    }

    func testATapSwitchesToAHigherRow() throws {
        try checkTapSwitchesRow("s_uitest3", above: true)
    }

    func testATapSwitchesToALowerRow() throws {
        try checkTapSwitchesRow("s_uitest4", above: false)
    }

    func testAnInterruptedGatherTapDoesNotFocus() throws {
        try gatherWithWindowsInThreeRows()
        let key = "s_uitest2", start = try position(of: key)
        pinchGatherSurface(of: key)
        hands.set { $0.pinch?.cancelled = true }
        wait("cancellation to clear the pinch", for: 5) { $0.pinched == nil }
        assertWindow(key, staysAt: start)
        hands.set { $0.pinch = nil }
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))

        pinchGatherSurface(of: key, releaseAfterTargetDisappears: true)
        hands.set { $0.left = .open }
        wait("the target surface to disappear while the old pinch is still reported", for: 5) {
            !$0.isGathering && $0.pinchedIsActive == false
        }
        hands.set { $0.pinch = nil }
        wait("the late release to clear the reported pinch", for: 5) { $0.pinched == nil }
        assertWindow(key, staysAt: start)
    }

    func testDraggingBackToTheStartDoesNotFocusOnRelease() throws {
        try gatherWithWindowsInThreeRows()
        let key = "s_uitest2", start = try position(of: key)
        pinchGatherSurface(of: key)
        hands.set { $0.pinch?.moved = [0.24, 0, 0] }
        wait("the off-center window to drag", for: 5) {
            guard let window = $0.window(key) else { return false }
            return window.isDragged && simd_distance(self.point(window.position), start) > 0.17
        }
        hands.set { $0.pinch?.moved = [0, 0, 0] }
        wait("the window to come back to its starting place while still dragged", for: 5) {
            guard let window = $0.window(key) else { return false }
            return window.isDragged && simd_distance(self.point(window.position), start) < 0.02
        }
        hands.set { $0.pinch = nil }
        wait("release to put the window down", for: 5) { $0.window(key)?.isDragged == false && $0.pinched == nil }
        assertWindow(key, staysAt: start, within: 0.07)
    }

    private func gatherWithWindowsInThreeRows() throws {
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: ["Side", "Upper", "Lower"])
        let places = [
            "s_uitest": [0.0, 1.45, -1.55, 540, 520],
            "s_uitest2": [0.69, 1.45, -1.55, 540, 520],
            "s_uitest3": [-0.50, 2.02, -1.55, 540, 520],
            "s_uitest4": [0.46, 0.85, -1.55, 540, 520],
        ]
        let placements = places.map { key, values in
            "<key>\(key)</key><array>" + values.map { "<real>\($0)</real>" }.joined() + "</array>"
        }.joined()
        app.launchArguments += [
            "-immersiveChatLayout.v1", "<plist version=\"1.0\"><dict>\(placements)</dict></plist>",
            "-immersiveWindowOverlaps.v1", "{}", "-immersiveRows.height", "-0.15",
        ]
        app.launch()
        enterImmersive()
        wait("the four saved window positions", for: 10) { $0.windows.count == 4 }
        hands.set { $0.left = .fist }
        wait("the one-fist gather", for: 10) { $0.isGathering }
    }

    private func checkTapSwitchesRow(_ key: String, above: Bool) throws {
        try gatherWithWindowsInThreeRows()
        let before = try position(of: key)
        let eye = point(try XCTUnwrap(hands.report).eye)
        let level = eye.y - 0.15
        XCTAssertGreaterThan((before.y - level) * (above ? 1 : -1), 0.35)
        let middleBefore = try position(of: "s_uitest")
        try tapGatherSurface(of: key)
        wait("the target row to reach the viewing level and center the window", for: 10) {
            guard let window = $0.window(key) else { return false }
            return self.isAhead(key, in: $0) && abs(window.position[1] - level) < 0.02
        }
        let middle = try position(of: "s_uitest")
        XCTAssertEqual(middle.x, middleBefore.x, accuracy: 0.02, "Focusing another row turned this row")
        XCTAssertEqual(middle.y - middleBefore.y, level - before.y, accuracy: 0.04)
    }

    private func pinchGatherSurface(of key: String, releaseAfterTargetDisappears: Bool = false) {
        hands.set {
            $0.pinch = .init(window: key, at: [0.025, -0.13], moved: [0, 0, 0], releaseAfterTargetDisappears: releaseAfterTargetDisappears)
        }
        wait("the pinch to land on the window's gather surface", for: 5) {
            $0.pinched == "gather-grab-window-\(key)" || $0.pinched == "gather-grab-badge-\(key)"
        }
    }

    private func tapGatherSurface(of key: String) throws {
        let start = try position(of: key)
        pinchGatherSurface(of: key)
        XCTAssertLessThan(simd_distance(try position(of: key), start), 0.01, "Focus must wait for release")
        XCTAssertEqual(hands.report?.window(key)?.isDragged, false)
        hands.set { $0.pinch?.end = .release }
        wait("the tap to release", for: 5) { $0.pinched == nil }
        hands.set { $0.pinch = nil }
    }

    private func isAhead(_ key: String, in report: DragReport) -> Bool {
        guard let window = report.window(key) else { return false }
        let fromEye = point(window.position) - point(report.eye)
        return fromEye.z < 0 && abs(fromEye.x) < 0.015
    }

    private func assertWindow(_ key: String, staysAt start: SIMD3<Float>, within tolerance: Float = 0.02) {
        hands.clearReports()
        wait("three reports after release", for: 5) { _ in self.hands.reports.count >= 3 }
        for window in hands.reports.compactMap({ $0.window(key) }) {
            XCTAssertLessThan(simd_distance(point(window.position), start), tolerance)
        }
    }

    func testBarFlingCanBeCaughtAndFlungAgainAndSavesItsSettledAnchor() throws {
        app.launchEnvironment["TUNER_UITEST_WINDOW_MOMENTUM_STORE"] = "WindowMomentumTests.\(UUID())"
        app.launchEnvironment["TUNER_UITEST_FLOAT_PAGES"] = server.url("/page").absoluteString
        app.launchArguments = UITestChat.seededDefaults()
        app.launch()
        enterImmersive()
        let window = try XCTUnwrap(hands.report?.windows.first)
        let key = window.key
        let bar = [Float(0), -window.size[1] / 2 / 1360 - 0.012]
        let start = point(window.anchor)
        hands.set { $0.pinch = .init(window: key, at: bar, moved: [0.55, 0, 0], end: .release) }
        wait("the bar to be picked up", for: 5) { $0.pinched == "chat-grab-handle-\(key)" && $0.window(key)?.isDragged == true }
        wait("the bar fling to coast", for: 5) { $0.window(key)?.isCoasting == true }
        let firstCoast = try XCTUnwrap(hands.report?.window(key))
        XCTAssertGreaterThan(firstCoast.anchor[0] - start.x, 0.53)
        XCTAssertGreaterThan(firstCoast.anchor[0], try XCTUnwrap(firstCoast.saved?.first))

        hands.set { $0.pinch = nil }
        wait("the first pinch to finish while coasting", for: 5) { !$0.pinchDown && $0.window(key)?.isCoasting == true }
        hands.set { $0.pinch = .init(window: key, at: bar, moved: [0, 0, 0]) }
        wait("the second pinch to catch the bar", for: 5) { $0.window(key)?.isDragged == true }
        let catchReport = try XCTUnwrap(hands.report)
        let caught = try XCTUnwrap(catchReport.window(key))
        XCTAssertFalse(caught.isCoasting)
        XCTAssertLessThan(catchReport.offHand, 0.012, "The bar jumped away from the catch point")
        let atCatch = point(caught.anchor)

        hands.set {
            $0.pinch?.moved = [-0.28, 0, 0]
            $0.pinch?.end = .release
        }
        wait("the second release to coast back", for: 5) { $0.window(key)?.isCoasting == true }
        wait("the second coast to settle", for: 7) {
            guard let window = $0.window(key) else { return false }
            return !window.isDragged && !window.isCoasting
        }
        let settled = try XCTUnwrap(hands.report?.window(key))
        XCTAssertGreaterThan(atCatch.x - settled.anchor[0], 0.36)
        XCTAssertEqual(settled.saved, settled.anchor)
        print("MOMENTUM bar anchor x \(start.x), caught x \(atCatch.x), settled x \(settled.anchor[0])")
        hands.set { $0.pinch = nil }
        app.terminate()
        hands.clearReports()
        app.launch()
        enterImmersive()
        let reopened = try XCTUnwrap(hands.report?.windows.first)
        XCTAssertNotEqual(reopened.key, key, "The new visit opens a new request for the same page")
        XCTAssertLessThan(simd_distance(point(reopened.anchor), point(settled.anchor)), 0.005)
    }

    func testGatherSurfaceFlingRescalesAndStationaryOrCancelledReleasesDoNotCoast() throws {
        app.launchEnvironment["TUNER_UITEST_FLOAT_PAGES"] = server.url("/page").absoluteString
        app.launchArguments += UITestChat.seededDefaults()
        app.launch()
        enterImmersive()
        let window = try XCTUnwrap(hands.report?.windows.first)
        let key = window.key
        hands.set { $0.left = .fist }
        wait("the gather surface", for: 10) { $0.isGathering && $0.window(key)?.isCovered == true }
        let start = point(window.anchor)
        hands.set { $0.pinch = .init(window: key, at: [0.02, -0.15], moved: [0.85, 0, 0], end: .release) }
        wait("the G4 surface to be dragged", for: 5) { $0.window(key)?.isDragged == true && $0.pinched?.hasPrefix("gather-") == true }
        wait("the G4 release to coast", for: 5) { $0.window(key)?.isCoasting == true }
        let early = try XCTUnwrap(hands.report?.window(key))
        wait("the G4 window to keep moving while scaling", for: 5) {
            guard let window = $0.window(key) else { return false }
            return window.isCoasting && window.anchor[0] > early.anchor[0] + 0.07 && window.scale < early.scale
        }
        hands.set { $0.pinch = nil }
        wait("the G4 coast to settle", for: 7) { $0.window(key)?.isCoasting == false }
        let settled = try XCTUnwrap(hands.report?.window(key))
        XCTAssertGreaterThan(settled.anchor[0] - start.x, 0.95)
        print("MOMENTUM G4 anchor x \(start.x) → \(settled.anchor[0]), scale \(early.scale) → \(settled.scale)")

        for end in [Hands.Held.Pinch.End.release, .cancel] {
            hands.clearReports()
            let moved: [Float] = [-0.20, 0, 0]
            hands.set {
                $0.pinch = .init(window: key, at: [0.02, -0.15], moved: moved, end: end == .cancel ? end : nil)
            }
            wait("the gather surface to be picked up again", for: 5) { $0.window(key)?.isDragged == true }
            if end == .release {
                // Same explicit release and sampling path as the fling, after the hand stops.
                RunLoop.current.run(until: Date().addingTimeInterval(1))
                hands.set { $0.pinch?.end = end }
            }
            wait("the \(end.rawValue) to put the window down", for: 5) { $0.window(key)?.isDragged == false && $0.pinched == nil }
            XCTAssertFalse(hands.reports.contains { $0.window(key)?.isCoasting == true })
            hands.set { $0.pinch = nil }
            wait("the injected hand to open", for: 5) { !$0.pinchDown }
        }
    }

    func testOverlappingFlingLeavesAPeekStripAfterRelaunch() throws {
        app.launchEnvironment["TUNER_UITEST_WINDOW_MOMENTUM_STORE"] = "WindowMomentumTests.\(UUID())"
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchArguments = UITestChat.seededDefaults(extraAgentNames: ["Behind"])
        app.launch()
        enterImmersive()
        wait("the two chat windows", for: 10) { $0.windows.count == 2 }
        let first = try XCTUnwrap(hands.report)
        let key = "s_uitest", behind = "s_uitest2"
        let front = try XCTUnwrap(first.window(key))
        let eye = point(first.eye)
        let overlap = eye + (point(try XCTUnwrap(first.window(behind)).anchor) - eye) * 0.54
        let approach = overlap - SIMD3<Float>(0.23, 0, 0)
        let bar = [Float(0), -front.size[1] / 2 / 1360 - 0.012]
        hands.set { $0.pinch = .init(window: key, at: bar, moved: [0, 0, 0]) }
        wait("the front bar to be dragged", for: 8) {
            $0.pinched == "chat-grab-handle-\(key)" && $0.window(key)?.isDragged == true
        }
        let pickup = try XCTUnwrap(hands.report?.window(key))
        var travel = approach - point(pickup.anchor)
        var error = Float.infinity
        // A new grip can take the drawn pose and its offset changes as scale follows the drag.
        // Correct from the reported anchor only after the injected hand reaches each command.
        for _ in 0..<4 {
            hands.set { $0.pinch?.moved = [travel.x, travel.y, travel.z] }
            wait("the injected hand to reach \(travel)", for: 8) {
                guard let arrived = $0.pinchTravel, $0.window(key)?.isDragged == true else { return false }
                return self.point(arrived) == travel
            }
            let arrived = try XCTUnwrap(hands.report)
            let anchor = point(try XCTUnwrap(arrived.window(key)).anchor)
            error = simd_distance(anchor, approach)
            print("MOMENTUM setup hand \(travel), anchor \(anchor), target \(approach), error \(error), grip error \(arrived.offHand)")
            XCTAssertLessThan(arrived.offHand, 0.012, "The window's bar moved away from the injected grip")
            if error < 0.015 { break }
            travel += approach - anchor
        }
        XCTAssertLessThan(error, 0.015, "The front panel did not reach the launch point")
        hands.set {
            $0.pinch?.moved = [travel.x + 0.05, travel.y, travel.z]
            $0.pinch?.end = .release
        }
        wait("the front panel to coast across the back panel", for: 5) { $0.window(key)?.isCoasting == true }
        wait("the front panel to settle", for: 8) { $0.window(key)?.isCoasting == false }

        func showsOverlapAndPeek(_ report: DragReport) -> Bool {
            guard let back = report.window(behind), let atAnchor = back.anchorStrips, let drawn = back.drawnStrips else { return false }
            return atAnchor < 0.45 && drawn >= 0.45 && (report.window(key)?.drawnStrips ?? 0) >= 0.45
        }

        wait("both panels to remain visible with overlapping anchors", for: 8, until: showsOverlapAndPeek)
        let settled = try XCTUnwrap(hands.report)
        hands.set { $0.pinch = nil }
        app.terminate()
        hands.clearReports()
        app.launch()
        enterImmersive()
        wait("the overlap and visible peek to return on relaunch", for: 10, until: showsOverlapAndPeek)
        let restored = try XCTUnwrap(hands.report)
        for id in [key, behind] {
            let before = point(try XCTUnwrap(settled.window(id)).anchor)
            let after = point(try XCTUnwrap(restored.window(id)).anchor)
            print("MOMENTUM anchor \(id) settled \(before), restored \(after)")
            XCTAssertLessThan(simd_distance(before, after), 0.005)
        }
        print("MOMENTUM overlap anchor/drawn strips \(settled.window(behind)?.anchorStrips ?? -1)/\(settled.window(behind)?.drawnStrips ?? -1), restored \(restored.window(behind)?.anchorStrips ?? -1)/\(restored.window(behind)?.drawnStrips ?? -1)")
    }

    /// A window brought right up behind one of the gathered indicators leaves it its pinch.
    func testAnIndicatorJustInFrontOfAWindowKeepsItsPinch() throws {
        // Two centimeters behind it.
        let flag = try bringAWindow(to: 0.02)
        hands.set { $0.pinch = nil }
        wait("the window to be let go", for: 5) { $0.windows.allSatisfy { !$0.isDragged } }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let behind = try XCTUnwrap(hands.report?.flags.first { $0.name == flag }), next = try XCTUnwrap(behind.nextDistance)
        print("The window's surface is \(next - behind.distance) m behind the indicator")
        XCTAssertGreaterThan(next, behind.distance, "The window took the indicator's pinch")
        XCTAssertLessThan(next - behind.distance, 0.07, "The window is not close behind the indicator")
    }

    /// A window held between the user and the gathered indicators, at full strength, and then let go
    /// there, faded with its badge: each indicator it would cover comes in front of it, where it looks
    /// the same size in the same place and takes its own pinch.
    func testAWindowBetweenTheUserAndTheIndicators() throws {
        let name = try bringAWindow(to: -0.12), uncovered = try XCTUnwrap(hands.reports.last { !$0.windows.contains(where: \.isDragged) })
        let before = try XCTUnwrap(uncovered.flags.first { $0.name == name }), eye = point(uncovered.eye)
        for isHeld in [true, false] {
            if !isHeld { hands.set { $0.pinch = nil } }
            wait("the window to be \(isHeld ? "held" : "let go")", for: 5) { $0.windows.contains(where: \.isDragged) == isHeld }
            RunLoop.current.run(until: Date().addingTimeInterval(4))
            let report = try XCTUnwrap(hands.report), flag = try XCTUnwrap(report.flags.first { $0.name == name })
            let next = try XCTUnwrap(flag.nextDistance)
            XCTAssertLessThan(next, before.distance, "The window is not in front of where the indicator was")
            XCTAssertLessThan(flag.distance, next, "The window covers the indicator and takes its pinch")
            let turned = simd_distance(simd_normalize(point(flag.position) - eye), simd_normalize(point(before.position) - eye))
            XCTAssertLessThan(turned, 0.5 * .pi / 180, "The indicator moved as the user sees it")
            print("Window \(isHeld ? "held" : "let go") at \(next) m, the indicator at \(flag.distance) m, \(before.distance) m before")
        }
    }

    /// Gathers the indicators and drags a window on the line from the eye through one of them, to
    /// `offset` meters behind it. Returns the indicator's name, with the window still held.
    private func bringAWindow(to offset: Float) throws -> String {
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: (2...7).map { "Drag Agent \($0)" })
        app.launch()
        enterImmersive()
        hands.set { $0.left = .fist }
        wait("the gather", for: 10) { $0.isGathering && $0.flags.count >= 2 }
        // The ring needs a moment to come to rest.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let report = try XCTUnwrap(hands.report)
        let eye = point(report.eye)
        let window = try XCTUnwrap(report.windows.first { $0.isCovered && !report.flags.map(\.name).contains($0.key) })
        let flag = try XCTUnwrap(report.flags.max { $0.position[0] < $1.position[0] })
        let place = point(flag.position), target = place + simd_normalize(place - eye) * offset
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
        return flag.name
    }

    func testFistHandCannotTapOrCarryAnIndicatorButTheOtherHandCanTap() throws {
        let flag = try gatherAnIndicator()
        hands.clearReports()
        hands.set { $0.carry = .init(indicator: flag, moved: [0, 0, 0], phase: .tapped, hand: "left") }
        wait("the injected tap from the fist hand", for: 5) { $0.indicatorPhase == "tapped" }
        assertNoIndicatorAction(flag)

        hands.set { $0.carry?.phase = .held }
        wait("the injected hold from the fist hand", for: 5) { $0.indicatorPhase == "held" }
        assertNoIndicatorAction(flag)
        hands.set { $0.carry?.phase = .opened }
        wait("the injected release from the fist hand", for: 5) { $0.indicatorPhase == "opened" }
        assertNoIndicatorAction(flag)

        hands.set { $0.carry = .init(indicator: flag, moved: [0, 0, 0], phase: .tapped, hand: "right") }
        wait("a tap from the open hand to focus", for: 5) { $0.isFocusing && $0.isGathering }
        wait("the focused window to arrive in front without being carried", for: 5) {
            guard let window = $0.window(flag) else { return false }
            let point = self.point(window.position) - self.point($0.eye)
            return !$0.isFocusing && !window.isCarried && point.z < 0 && abs(point.x) < 0.01
        }
    }

    func testPendingIndicatorPinchCannotCarryOrFocusThroughTwoFists() throws {
        let flag = try gatherAnIndicator()
        hands.clearReports()
        hands.set {
            $0.carry = .init(indicator: flag, moved: [0, 0, 0], phase: .held, hand: "right", handAfterBegin: .fist)
        }
        wait("the other hand to close after the pinch starts and take the turntable", for: 5) { $0.isTurntableGrabbed }
        assertNoIndicatorAction(flag)
        hands.set { $0.left = .open }
        wait("the two-fist grab to end while the injected pinch continues", for: 5) {
            !$0.isTurntableGrabbed && $0.indicatorPhase == "held"
        }
        assertNoIndicatorAction(flag)
        hands.set { $0.carry?.phase = .opened }
        wait("the stale pinch's release after the turntable grab", for: 5) { $0.indicatorPhase == "opened" }
        assertNoIndicatorAction(flag)
    }

    func testPendingIndicatorPinchDoesNotResumeAfterTrackingLoss() throws {
        let flag = try gatherAnIndicator()
        hands.clearReports()
        hands.set {
            $0.carry = .init(indicator: flag, moved: [0, 0, 0], phase: .held, hand: "right", handAfterBegin: Hands.Held.Hand.none)
        }
        wait("the injected hold with tracking loss after it starts", for: 5) { $0.indicatorPhase == "held" }
        assertNoIndicatorAction(flag)
        hands.set { $0.carry?.handAfterBegin = nil }
        assertNoIndicatorAction(flag)
        hands.set { $0.carry?.phase = .opened }
        wait("the stale pinch's release after tracking returns", for: 5) { $0.indicatorPhase == "opened" }
        assertNoIndicatorAction(flag)
    }

    func testLookingAroundWithGatherFlickerDoesNotFocusWithoutOrWithAnInjectedFistTap() throws {
        try checkLookingDuringFistTrackingLoss(injectedPhase: .tapped)
    }

    func testAnInjectedHoldFromTheLostFistCannotCarryAsGatherReturns() throws {
        try checkLookingDuringFistTrackingLoss(injectedPhase: .held)
    }

    private func checkLookingDuringFistTrackingLoss(injectedPhase: Hands.Held.Carry.Phase) throws {
        app.launchEnvironment["TUNER_UITEST_HEAD_TURN"] = "7"
        _ = try gatherAnIndicator()
        let forward = point(try XCTUnwrap(hands.report).headForward)
        wait("the simulated head to look in another direction", for: 16) {
            simd_distance(self.point($0.headForward), forward) > 0.05 && $0.isGathering
        }

        // Only tracking disappears: the next tracked sample is still a fist.
        let original = try XCTUnwrap(hands.report)
        hands.clearReports()
        hands.set { $0.left = .none }
        wait("the ring to disappear without any indicator callbacks", for: 5) {
            !$0.isGathering && $0.indicatorPhase == nil
        }
        hands.set { $0.left = .fist }
        wait("the ring to return without any indicator callbacks", for: 5) {
            $0.isGathering && $0.indicatorPhase == nil
        }
        assertNoWindowChange(since: original)

        // Repeat the same gap and inject an indicator event from the lost hand.
        let beforeInput = try XCTUnwrap(hands.report)
        let flag = try XCTUnwrap(beforeInput.flags.max { $0.position[1] < $1.position[1] }?.name)
        hands.clearReports()
        hands.set {
            $0.left = .none
            $0.carry = .init(indicator: flag, moved: [0, 0, 0], phase: injectedPhase, hand: "left")
        }
        wait("the ring to disappear and the injected event to reach the indicator", for: 5) {
            !$0.isGathering && $0.indicatorPhase == injectedPhase.rawValue
        }
        // Let a falsely accepted long hold cross the existing carry threshold while tracking is lost.
        assertNoWindowChange(since: beforeInput)
        hands.set { $0.left = .fist }
        wait("the ring to gather again", for: 5) { $0.isGathering }
        if injectedPhase == .held {
            hands.set { $0.carry?.phase = .opened }
            wait("the injected hold to release", for: 5) { $0.indicatorPhase == "opened" }
        }
        assertNoWindowChange(since: beforeInput)
    }

    private func assertNoWindowChange(since before: DragReport) {
        RunLoop.current.run(until: Date().addingTimeInterval(0.9))
        XCTAssertFalse(hands.reports.contains { $0.isFocusing }, "An indicator focused a window")
        XCTAssertFalse(hands.reports.contains { $0.windows.contains(where: \.isCarried) }, "An indicator began a carry")
        guard let last = hands.report else { return XCTFail("Missing final window positions") }
        for window in before.windows {
            guard let after = last.window(window.key) else { return XCTFail("The window disappeared: \(window.key)") }
            XCTAssertLessThan(simd_distance(point(window.restingPosition), point(after.restingPosition)), 0.005)
        }
    }

    func testAnonymousIndicatorPinchCannotTapOrCarryAcrossGatherAndReopening() throws {
        let flag = try gatherAnIndicator()
        let before = try XCTUnwrap(hands.report)
        hands.clearReports()
        hands.set { $0.carry = .init(indicator: flag, moved: [0, 0, 0], phase: .tapped, hand: "unknown") }
        wait("a same-frame anonymous begin and release", for: 5) { $0.indicatorPhase == "tapped" }
        assertNoWindowChange(since: before)

        hands.set { $0.carry?.phase = .held }
        wait("an anonymous hold during gather", for: 5) { $0.indicatorPhase == "held" }
        assertNoWindowChange(since: before)
        hands.set { $0.left = .none }
        wait("the ring to drop with the continuing hold", for: 5) { !$0.isGathering }
        assertNoWindowChange(since: before)
        hands.set { $0.left = .fist }
        wait("the ring to reacquire", for: 5) { $0.isGathering }
        hands.set { $0.left = .open }
        wait("the fist to open while the same event is held", for: 5) { !$0.isGathering }
        hands.set { $0.carry?.phase = .opened }
        wait("the same anonymous event to release", for: 5) { $0.indicatorPhase == "opened" }
        assertNoWindowChange(since: before)
    }

    func testAnonymousIndicatorPressBeforeFistFormationDoesNotPromote() throws {
        let flag = try gatherAnIndicator(left: .open)
        let before = try XCTUnwrap(hands.report)
        hands.clearReports()
        hands.set {
            $0.carry = .init(indicator: flag, moved: [0, 0, 0], phase: .held,
                             hand: "unknown", handAfterBegin: .fist, trackedSide: "left")
        }
        wait("a pinch to begin and be followed by gathering", for: 5) {
            $0.indicatorPhase == "held" && $0.isGathering
        }
        assertNoWindowChange(since: before)
        hands.set { $0.carry?.phase = .opened }
        wait("release after fist formation", for: 5) { $0.indicatorPhase == "opened" }
        assertNoWindowChange(since: before)
    }

    func testLateHandIdentityEnablesADeliberateQuickTapDuringGather() throws {
        let flag = try gatherAnIndicator()
        let before = try XCTUnwrap(hands.report)
        hands.clearReports()
        hands.set { $0.carry = .init(indicator: flag, moved: [0, 0, 0], phase: .held, hand: "unknown") }
        wait("the unresolved hold", for: 5) { $0.indicatorPhase == "held" }
        assertNoWindowChange(since: before)
        hands.set {
            $0.carry?.hand = "right"
            $0.carry?.phase = .opened
        }
        wait("the identified free hand's release to focus", for: 5) { $0.isFocusing }
        wait("the focus spring to complete", for: 5) { !$0.isFocusing && self.isAhead(flag, in: $0) }
        XCTAssertFalse(hands.reports.contains { $0.window(flag)?.isCarried == true })
    }

    func testCancelledIndicatorIDsDoNotAffectANewCarry() throws {
        let flag = try gatherAnIndicator()
        let before = try XCTUnwrap(hands.report)
        hands.clearReports()
        hands.set { $0.carry = .init(indicator: flag, moved: [0, 0, 0], phase: .aborted, hand: "right") }
        wait("begin, cancellation and stale release of one ID", for: 5) { $0.indicatorPhase == "aborted" }
        assertNoWindowChange(since: before)
        hands.set {
            $0.carry = .init(indicator: flag, moved: [0, 0, 0], phase: .held, hand: "right", replayPreviousRelease: true)
        }
        wait("a new ID to carry despite the other ID's stale release", for: 5) { $0.window(flag)?.isCarried == true }
        hands.set { $0.carry?.phase = .opened }
        wait("the new carry to place", for: 5) { $0.indicatorPhase == "opened" && $0.window(flag)?.isCarried == false }
        XCTAssertFalse(hands.reports.contains(where: \.isFocusing))
    }

    func testAnonymousIndicatorTapStillWorksWithoutHandTracking() throws {
        let flag = try gatherAnIndicator(left: .none, right: .none)
        hands.clearReports()
        hands.set { $0.carry = .init(indicator: flag, moved: [0, 0, 0], phase: .tapped, hand: "unknown") }
        wait("the native-input fallback to focus", for: 5) { $0.isFocusing }
        wait("the focus spring to complete", for: 5) { !$0.isFocusing && self.isAhead(flag, in: $0) }
    }

    func testTwoFistTakeoverReturnsAnActiveIndicatorCarry() throws {
        let flag = try gatherAnIndicator()
        let before = try XCTUnwrap(hands.report?.window(flag)?.restingPosition)
        hands.set { $0.carry = .init(indicator: flag, moved: [0, 0, 0], phase: .held, hand: "right") }
        wait("the indicator to be carried by the free hand", for: 5) { $0.window(flag)?.isCarried == true }
        hands.set { $0.right = .fist }
        wait("the grab to take over and return the window", for: 8) {
            $0.isTurntableGrabbed && $0.window(flag)?.isCarried == false
        }
        XCTAssertLessThan(simd_distance(point(try XCTUnwrap(hands.report?.window(flag)?.restingPosition)), point(before)), 0.01)
    }

    // MARK: - Dragging an Edge of the Safe Area

    /// Each edge's indicator drags only its own edge: up and down for the top and bottom, left and right
    /// for the sides. The line along it and its indicator move with the hand, and letting go saves it.
    /// Both sides start out saved together, as earlier builds saved them, and the side not yet dragged
    /// keeps that. Tuner opened again shows the same in Settings.
    func testEachEdgeIndicatorDragsOnlyItsOwnEdgeAndSavesIt() throws {
        let flags = try openWithAnIndicatorOnEachEdge(safeArea: [18, 18, 22])
        var saved: [Float] = [18, 18, 22, 22]
        for (edge, by) in [
            ("right", SIMD3<Float>(0.08, 0, 0)), ("left", SIMD3<Float>(-0.12, 0, 0)),
            ("top", SIMD3<Float>(0, -0.06, 0)), ("bottom", SIMD3<Float>(0, -0.05, 0)),
        ] {
            let flag = try XCTUnwrap(flags[edge])
            let index = try XCTUnwrap(Self.edges.firstIndex(of: edge))
            let before = try XCTUnwrap(hands.report)
            hands.clearReports()
            let others = before.flags.filter { $0.name != flag && $0.edge != nil && $0.edge != edge }
            let expected = try dragEdge(of: flag, on: edge, by: by)
            saved[index] = expected
            wait("the \(edge) edge and its indicator to follow the hand", for: 5) { report in
                guard let guide = report.guide, let angles = report.flags.first(where: { $0.name == flag })?.angles else { return false }
                let drawn = edge == "top" || edge == "bottom" ? abs(angles[1]) : abs(angles[0])
                return report.edgeDrag == edge && guide.edge == edge && abs(drawn - expected) < 1
            }
            let report = try XCTUnwrap(hands.report)
            for (live, want) in zip(report.safeArea, saved) { XCTAssertEqual(live, want, accuracy: 0.05, "\(edge): \(report.safeArea)") }
            XCTAssertEqual(report.savedSafeArea, before.savedSafeArea, "\(edge) was saved before the pinch opened")
            try checkGuide(report, along: edge)
            for other in others {
                let now = try XCTUnwrap(report.flags.first { $0.name == other.name }?.angles)
                let was = try XCTUnwrap(other.angles)
                let along = other.edge == "top" || other.edge == "bottom" ? 1 : 0
                XCTAssertEqual(now[along], was[along], accuracy: 0.5, "\(edge): the \(other.edge ?? "") indicator moved off its edge")
            }
            XCTAssertFalse(report.isFocusing || report.windows.contains(where: \.isCarried), "\(edge): the drag tapped or carried")

            hands.set { $0.carry?.phase = .opened }
            wait("the \(edge) edge to be saved and its line to go", for: 5) { $0.edgeDrag == nil && $0.guide == nil && $0.indicatorPhase == "opened" }
            let released = try XCTUnwrap(hands.report)
            for (value, want) in zip(released.savedSafeArea, saved) { XCTAssertEqual(value, want, accuracy: 0.05, "\(edge): \(released.savedSafeArea)") }
            XCTAssertEqual(released.safeArea, released.savedSafeArea)
            assertNoIndicatorAction(flag)
            hands.set { $0.carry = nil }
        }

        try checkSettings(shows: try XCTUnwrap(hands.report).savedSafeArea)
    }

    /// While the bottom edge's indicator drags that edge up past an agent bar put back where it was
    /// dragged, the field's bottom edge stays on the edge as the hand has it. A cancelled drag puts both
    /// back; a drag let go leaves the field on the edge as saved.
    func testAgentBarFieldKeepsAboveTheBottomEdgeAsItIsDragged() throws {
        // Dragged on an earlier visit 1.1 m away, with its field's bottom 25 degrees down.
        let half = 44 * 0.75 / 2 / 1360.0, height = -1.1 * tan(25 * Double.pi / 180) + half
        let placed = "<plist version=\"1.0\"><array><real>0</real><real>\(height)</real><real>-1.1</real></array></plist>"
        let flag = try XCTUnwrap(try openWithAnIndicatorOnEachEdge(
            safeArea: [18, 30, 30], arguments: ["-immersiveHUDOffset.v1", placed]
        )["bottom"])
        wait("the agent bar to be shown", for: 10) { $0.barBottom?.count == 5 }
        let resting = try XCTUnwrap(hands.report?.barBottom)
        // Put back at 25 degrees down, or higher if the bottom saved when Tuner opened was higher.
        XCTAssertGreaterThanOrEqual(resting[3], -25.1, "\(resting)")
        func fieldOnEdge(_ report: DragReport) -> Bool {
            guard let bottom = report.barBottom, bottom.count == 5 else { return false }
            return abs(bottom[3] + report.safeArea[1]) < 0.1
        }

        for release in [Hands.Held.Carry.Phase.cancelled, .opened] {
            hands.clearReports()
            let expected = try dragEdge(of: flag, on: "bottom", by: SIMD3(0, 0.5, 0))
            XCTAssertLessThan(expected, -resting[3] - 3, "the drag should take the edge above the field")
            wait("the bottom edge to follow the hand with the field on it (\(release))", for: 5) { report in
                report.edgeDrag == "bottom" && abs(report.safeArea[1] - expected) < 0.1 && fieldOnEdge(report)
            }
            let held = try XCTUnwrap(hands.report)
            XCTAssertEqual(held.savedSafeArea[1], 30, accuracy: 0.05, "saved before the pinch opened")
            print("BARFLOOR edge drag \(release) live=\(held.safeArea) bar=\(held.barBottom ?? [])")
            hands.set { $0.carry?.phase = release }
            wait("the drag to end (\(release))", for: 5) { $0.edgeDrag == nil && $0.guide == nil }
            if release == .cancelled {
                wait("the edge and the field to go back", for: 5) { report in
                    Self.same(report.safeArea, [18, 30, 30, 30])
                        && (report.barBottom.map { abs($0[3] - resting[3]) < 0.1 } ?? false)
                }
            } else {
                wait("the field to stay on the saved edge", for: 5) { report in
                    abs(report.savedSafeArea[1] - expected) < 0.1 && fieldOnEdge(report)
                }
            }
            let after = try XCTUnwrap(hands.report)
            print("BARFLOOR after \(release) saved=\(after.savedSafeArea) bar=\(after.barBottom ?? [])")
            hands.set { $0.carry = nil }
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        hands.setSafeArea([])
    }

    /// Before any edge is dragged, a Safe Area saved with both sides together lays out and shows in
    /// Settings with each side at that angle.
    func testBothSidesSavedTogetherAreEachSidesUntilOneIsSet() throws {
        _ = try openWithAnIndicatorOnEachEdge(safeArea: [12, 24, 36])
        let report = try XCTUnwrap(hands.report)
        XCTAssertTrue(Self.same(report.safeArea, [12, 24, 36, 36]), "\(report.safeArea)")
        try checkSettings(shows: [12, 24, 36, 36])
    }

    /// A quick tap on an edge's indicator still brings its window forward, a still hold still picks the
    /// window up, and a hand that moves less than the threshold, or only once the window is picked up,
    /// does neither drag the edge nor stop the carry. A drag cancelled by the system, or by losing the
    /// hand, puts the edge back where it is saved.
    func testTapHoldAndInterruptionsOnAnEdgeIndicatorLeaveTheSafeAreaAlone() throws {
        let safeArea: [Double] = [18, 18, 30, 30]
        var flag = try XCTUnwrap(try openWithAnIndicatorOnEachEdge(safeArea: safeArea)["right"])
        let saved = try XCTUnwrap(hands.report?.savedSafeArea)
        func assertNoEdgeDrag(_ what: String) {
            XCTAssertFalse(hands.reports.contains { $0.edgeDrag != nil || $0.guide != nil || !Self.same($0.safeArea, saved) }, what)
        }

        hands.clearReports()
        hands.set { $0.carry = .init(indicator: flag, moved: [0, 0, 0], phase: .tapped, hand: "right") }
        wait("a quick tap to bring the window forward", for: 5) { $0.isFocusing }
        wait("the window to arrive in front", for: 5) { !$0.isFocusing && self.isAhead(flag, in: $0) }
        assertNoEdgeDrag("a tap dragged the edge")

        let holds: [(String, [Float])] = [("a still hold", [0, 0, 0]), ("a hold that moves less than the threshold", [0.006, 0, 0])]
        for (what, moved) in holds {
            // With the window back out of view, so its indicator is there again.
            flag = try XCTUnwrap(try reopenWithAnIndicatorOnEachEdge(safeArea: safeArea)["right"])
            hands.clearReports()
            hands.set { $0.carry = .init(indicator: flag, moved: [0, 0, 0], phase: .held, hand: "right", movedAfterBegin: moved) }
            wait("\(what) to pick the window up", for: 5) { $0.window(flag)?.isCarried == true }
            let carried = try XCTUnwrap(hands.report?.window(flag)?.position)
            hands.set { $0.carry?.movedAfterBegin = [0.15, 0, 0] }
            wait("the carried window to move with the hand", for: 5) {
                guard let position = $0.window(flag)?.position else { return false }
                return simd_distance(self.point(position), self.point(carried)) > 0.1
            }
            assertNoEdgeDrag("\(what) dragged the edge")
            hands.set { $0.carry?.phase = .opened }
            wait("the window to be put down", for: 5) { $0.window(flag)?.isCarried == false }
            hands.set { $0.carry = nil }
        }

        flag = try XCTUnwrap(try reopenWithAnIndicatorOnEachEdge(safeArea: safeArea)["right"])
        let interruptions: [(String, Hands.Held.Carry.Phase?, Hands.Held.Hand)] = [
            ("a cancelled drag", .cancelled, .open), ("a drag that loses the hand", nil, .none),
        ]
        for (what, phase, hand) in interruptions {
            hands.clearReports()
            _ = try dragEdge(of: flag, on: "right", by: [0.08, 0, 0])
            wait("\(what) to begin", for: 5) { $0.edgeDrag == "right" && $0.guide != nil }
            hands.set {
                if let phase { $0.carry?.phase = phase }
                $0.right = hand
            }
            wait("\(what) to put the edge back", for: 5) { $0.edgeDrag == nil && $0.guide == nil && Self.same($0.safeArea, saved) }
            XCTAssertTrue(Self.same(try XCTUnwrap(hands.report).savedSafeArea, saved), "\(what) saved the edge")
            assertNoIndicatorAction(flag)
            hands.set {
                $0.carry = nil
                $0.right = .open
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
    }

    /// While a fist gathers the indicators, a moving pinch on one drags no edge, and a gather that starts
    /// during a drag puts the edge back and gathers as usual.
    func testAGatherExcludesDraggingTheSafeArea() throws {
        let flags = try openWithAnIndicatorOnEachEdge(safeArea: [18, 18, 30, 30])
        let saved = try XCTUnwrap(hands.report?.savedSafeArea)
        let flag = try XCTUnwrap(flags["right"])

        _ = try dragEdge(of: flag, on: "right", by: [0.08, 0, 0])
        wait("the drag to begin", for: 5) { $0.edgeDrag == "right" }
        hands.set { $0.left = .fist }
        wait("the gather to take over and put the edge back", for: 5) {
            $0.isGathering && $0.edgeDrag == nil && $0.guide == nil && Self.same($0.safeArea, saved)
        }
        hands.set { $0.carry?.phase = .opened }
        wait("the stale pinch to open", for: 5) { $0.indicatorPhase == "opened" }
        XCTAssertTrue(Self.same(try XCTUnwrap(hands.report).savedSafeArea, saved), "the gathered pinch saved the edge")
        hands.set { $0.carry = nil }

        hands.clearReports()
        hands.set { $0.carry = .init(indicator: flag, moved: [0, 0, 0], phase: .held, hand: "right", movedAfterBegin: [0.08, 0, 0]) }
        wait("the gathered indicator to be pinched and moved", for: 5) { $0.indicatorPhase == "held" }
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        XCTAssertFalse(hands.reports.contains { $0.edgeDrag != nil || $0.guide != nil || !Self.same($0.safeArea, saved) }, "a gathered pinch dragged the edge")
        XCTAssertEqual(hands.report?.isGathering, true, "the pinch ended the gather")
        hands.set { $0.carry?.phase = .opened }
        wait("the pinch to open", for: 5) { $0.indicatorPhase == "opened" }
        XCTAssertTrue(Self.same(try XCTUnwrap(hands.report).savedSafeArea, saved))
    }

    private static let edges = ["top", "bottom", "left", "right"]

    private static func same(_ angles: [Float], _ others: [Float]) -> Bool {
        angles.count == others.count && zip(angles, others).allSatisfy { abs($0 - $1) < 0.01 }
    }

    /// Opens Immersive with a chat ahead and one out of view above, below, left and right of it, so an
    /// indicator stands on each edge of the Safe Area, set to `safeArea` (`UITestControls`). Returns
    /// each edge's indicator.
    private func openWithAnIndicatorOnEachEdge(safeArea: [Double], arguments: [String] = []) throws -> [String: String] {
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        // Where the eye starts in the simulator, near enough: each window is well past its edge.
        let eye: [Double] = [0, 1.4, 0], distance = 1.6
        let places: [(azimuth: Double, elevation: Double)] = [(0, 0), (0, 58), (0, -58), (-80, 0), (80, 0)]
        let layout = "<plist version=\"1.0\"><dict>" + places.enumerated().map { index, place in
            let azimuth = place.azimuth * .pi / 180, elevation = place.elevation * .pi / 180
            let point = [
                eye[0] + distance * cos(elevation) * sin(azimuth), eye[1] + distance * sin(elevation),
                eye[2] - distance * cos(elevation) * cos(azimuth), 480, 560,
            ]
            return "<key>\(index == 0 ? "s_uitest" : "s_uitest\(index + 1)")</key><array>"
                + point.map { "<real>\($0)</real>" }.joined() + "</array>"
        }.joined() + "</dict></plist>"
        app.launchArguments = UITestChat.seededDefaults(extraAgentNames: (2...places.count).map { "Edge Agent \($0)" }) + [
            "-immersiveChatLayout.v1", layout, "-immersiveBrowserLayout.v1", "{}", "-immersiveWindowOverlaps.v1", "{}",
        ] + arguments
        app.launch()
        enterImmersive()
        return try setSafeAreaAndFindEdges(safeArea)
    }

    /// Back to where `openWithAnIndicatorOnEachEdge` left things after a window was moved.
    private func reopenWithAnIndicatorOnEachEdge(safeArea: [Double]) throws -> [String: String] {
        app.terminate()
        hands.set { $0 = Hands.Held() }
        hands.clearReports()
        return try openWithAnIndicatorOnEachEdge(safeArea: safeArea)
    }

    private func setSafeAreaAndFindEdges(_ safeArea: [Double]) throws -> [String: String] {
        let wanted = (safeArea.count == 3 ? safeArea + [safeArea[2]] : safeArea).map(Float.init)
        hands.setSafeArea(safeArea)
        hands.set { ($0.left, $0.right) = (.none, .open) }
        wait("the Safe Area to be set and an indicator on each edge", for: 20) { report in
            Self.same(report.savedSafeArea, wanted) && Self.same(report.safeArea, wanted)
                && Set(report.flags.compactMap(\.edge)).isSuperset(of: Self.edges)
        }
        // Settled at the edge.
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let report = try XCTUnwrap(hands.report)
        var flags: [String: String] = [:]
        for edge in Self.edges {
            // The one nearest the middle of the edge, clear of the corners.
            let along = edge == "top" || edge == "bottom" ? 0 : 1
            flags[edge] = try XCTUnwrap(report.flags.filter { $0.edge == edge }.min {
                abs($0.angles?[along] ?? 99) < abs($1.angles?[along] ?? 99)
            }?.name, "No indicator on the \(edge) edge: \(report.flags)")
        }
        return flags
    }

    /// Pinches the indicator `flag` on `edge` and moves the hand `by` meters in the head's own right,
    /// up and back within a frame. Returns the angle the edge should then be at, in degrees.
    private func dragEdge(of flag: String, on edge: String, by: SIMD3<Float>) throws -> Float {
        _ = waitUntil(2) { hands.report != nil }
        let report = try XCTUnwrap(hands.report)
        let index = try XCTUnwrap(Self.edges.firstIndex(of: edge))
        let start = point(try XCTUnwrap(report.flags.first { $0.name == flag }).position)
        let forward = simd_normalize(point(report.headForward))
        let right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0))), up = simd_cross(right, forward)
        let moved = right * by.x + up * by.y - forward * by.z
        func angles(_ point: SIMD3<Float>) -> SIMD2<Float> {
            let away = point - self.point(report.eye)
            let local = SIMD3(simd_dot(away, right), simd_dot(away, up), -simd_dot(away, forward))
            return SIMD2(atan2(local.x, -local.z), atan2(local.y, hypot(local.x, local.z))) * (180 / .pi)
        }
        let turn = angles(start + moved) - angles(start)
        let outward = [turn.y, -turn.y, -turn.x, turn.x][index]
        let range: ClosedRange<Float> = index < 2 ? 8...30 : 15...45
        hands.set {
            $0.carry = .init(indicator: flag, moved: [0, 0, 0], phase: .held, hand: "right", movedAfterBegin: [moved.x, moved.y, moved.z])
        }
        return min(max(report.savedSafeArea[index] + outward, range.lowerBound), range.upperBound)
    }

    /// The line runs the whole length of the edge, at the edge as laid out: level for the top and
    /// bottom, upright for the sides, as far from the eye as the indicators.
    private func checkGuide(_ report: DragReport, along edge: String) throws {
        let guide = try XCTUnwrap(report.guide)
        let area = report.safeArea
        let (top, bottom, left, right) = (area[0], area[1], area[2], area[3])
        let expected: [[Float]] = switch edge {
        case "top": [[-left, top], [right, top]]
        case "bottom": [[-left, -bottom], [right, -bottom]]
        case "left": [[-left, -bottom], [-left, top]]
        default: [[right, -bottom], [right, top]]
        }
        for (end, want) in zip(guide.angles, expected) {
            XCTAssertEqual(end[0], want[0], accuracy: 0.05, "\(edge) guide \(guide.angles)")
            XCTAssertEqual(end[1], want[1], accuracy: 0.05, "\(edge) guide \(guide.angles)")
        }
        let eye = point(report.eye), ends = guide.ends.map(point)
        for end in ends { XCTAssertEqual(simd_distance(end, eye), 1, accuracy: 0.05, "\(edge) guide is not at the indicators") }
        if edge == "top" || edge == "bottom" {
            XCTAssertEqual(ends[0].y, ends[1].y, accuracy: 0.01, "The \(edge) guide is not level")
        } else {
            let a = simd_normalize(SIMD2(ends[0].x - eye.x, ends[0].z - eye.z)), b = simd_normalize(SIMD2(ends[1].x - eye.x, ends[1].z - eye.z))
            XCTAssertGreaterThan(simd_dot(a, b), 0.9999, "The \(edge) guide is not upright")
            XCTAssertGreaterThan(ends[1].y - ends[0].y, 0.3, "The \(edge) guide does not run up the side")
        }
    }

    /// Opens Tuner again, outside Immersive, and reads the Safe Area in Settings → Indicators.
    private func checkSettings(shows angles: [Float]) throws {
        app.terminate()
        let settingsApp = XCUIApplication()
        settingsApp.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        settingsApp.launchArguments = UITestChat.seededDefaults()
        settingsApp.launch()
        app = settingsApp
        let settings = settingsApp.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30))
        settings.tap()
        let tab = settingsTab("Indicators", in: settingsApp)
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "Settings has no Indicators tab")
        tab.tap()
        let form = settingsApp.collectionViews.matching(NSPredicate(format: "identifier != 'Sidebar' AND label != 'Sidebar'"))
            .allElementsBoundByIndex.last
        for (edge, angle) in zip(Self.edges, angles) {
            let slider = settingsApp.sliders["safeArea.\(edge)"]
            for _ in 0..<8 where !slider.exists { form?.swipeUp(velocity: .slow) }
            XCTAssertEqual(slider.value as? String, String(format: "%.0f°", angle), "Settings shows the \(edge) edge")
        }
    }

    private func gatherAnIndicator(
        left: Hands.Held.Hand = .fist, right: Hands.Held.Hand = .open
    ) throws -> String {
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: (2...7).map { "Drag Agent \($0)" })
        app.launch()
        enterImmersive()
        hands.set { ($0.left, $0.right) = (left, right) }
        wait("the indicators", for: 10) { (left != .fist || $0.isGathering) && $0.flags.count >= 2 }
        return try XCTUnwrap(hands.report?.flags.max { $0.position[1] < $1.position[1] }?.name)
    }

    private func assertNoIndicatorAction(_ flag: String) {
        RunLoop.current.run(until: Date().addingTimeInterval(0.9))
        XCTAssertFalse(hands.reports.contains { $0.isFocusing || $0.window(flag)?.isCarried == true })
    }

    /// The window grows from a gathered indicator to row distance. Cancellation returns it to its old home.
    func testAWindowCarriedOutOfTheRingReachesRowDistance() throws {
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: (2...7).map { "Drag Agent \($0)" })
        app.launch()
        enterImmersive()
        hands.set { ($0.left, $0.right) = (.fist, .open) }
        wait("the gather", for: 10) { $0.isGathering && $0.flags.count >= 2 }
        // The ring needs a moment to come to rest.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let flag = try XCTUnwrap(hands.report?.flags.max { $0.position[1] < $1.position[1] })
        let home = try XCTUnwrap(hands.report?.window(flag.name)).restingPosition
        let eye = try XCTUnwrap(hands.report?.eye)
        func radius(_ position: [Float]) -> Float {
            hypot(position[0] - eye[0], position[2] - eye[2])
        }
        for end in [Hands.Held.Carry.Phase.cancelled, .opened] {
            hands.clearReports()
            hands.set { $0.carry = .init(indicator: flag.name, moved: [0, 0, 0], phase: .held, hand: "right") }
            wait("the window to be picked up", for: 5) { $0.window(flag.name)?.isCarried == true }
            // For it to grow to its full size.
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            let growing = hands.reports.compactMap { $0.window(flag.name) }.filter(\.isCarried)
            let full = try XCTUnwrap(growing.last)
            XCTAssertGreaterThan(radius(full.position), radius(flag.position) + 0.1)
            hands.clearReports()
            hands.set { $0.carry?.phase = end }
            wait("the window to be \(end)", for: 5) { $0.window(flag.name)?.isCarried == false }
            let ending = hands.reports.compactMap { $0.window(flag.name) }
            let placed = try XCTUnwrap(ending.last)
            if end == .cancelled {
                XCTAssertEqual(placed.restingPosition, home)
            } else {
                let saved = try XCTUnwrap(placed.saved)
                XCTAssertEqual(radius(saved), radius(full.position), accuracy: 0.03)
                print("Indicator radius \(radius(flag.position)) m, full window \(radius(full.position)) m, saved \(radius(saved)) m")
            }
            hands.set { $0.carry = nil }
            for (name, seen) in [("picked up", growing), ("\(end)", ending)] {
                let nearest = try XCTUnwrap(seen.map(\.nearest).min())
                print("The indicator is \(flag.distance) m away; its window, \(name), came as near as \(nearest) m")
                XCTAssertGreaterThan(nearest, flag.distance - 0.01, "The window came at the user as it was \(name)")
            }
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            XCTAssertEqual(hands.report?.isGathering, true, "Carrying the window ended the gather")
        }
    }

    func testAnInterruptedIndicatorPinchCanBeReacquiredAfterTheFistOpens() throws {
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: (2...7).map { "Drag Agent \($0)" })
        app.launch()
        enterImmersive()

        hands.set { $0.left = .fist }
        wait("the gather", for: 10) { $0.isGathering && $0.flags.count >= 2 }
        let name = try XCTUnwrap(hands.report?.flags.first?.name)
        hands.set { $0.carry = .init(indicator: name, moved: [0, 0, 0], phase: .held) }
        wait("the window to be picked up", for: 5) { $0.window(name)?.isCarried == true }

        hands.set {
            $0.left = .open
            $0.carry = nil
        }
        wait("the ring to go away and the interrupted carry to return", for: 10) {
            !$0.areHandsHidden && $0.window(name)?.isCarried == false
        }
        hands.set { $0.left = .fist }
        wait("the same indicator to return to the ring", for: 10) {
            $0.isGathering && $0.flags.contains { $0.name == name }
        }
        hands.set { $0.carry = .init(indicator: name, moved: [0, 0, 0], phase: .held) }
        wait("a new hold to pick up the same window", for: 5) { $0.window(name)?.isCarried == true }

        hands.set {
            $0.left = .open
            $0.carry?.moved = [0.02, -0.01, 0.01]
        }
        wait("the ring to go away while the moved pinch still carries", for: 5) {
            !$0.isGathering && $0.window(name)?.isCarried == true
        }
        hands.set { $0.carry?.phase = .opened }
        wait("the new pinch to put the window down", for: 5) { $0.window(name)?.isCarried == false }
    }

    /// The app asks for the hands to be hidden from the start of a fist until the indicators are
    /// back at the sides, whichever way the gather ends.
    func testHandsAreHiddenFromTheFistUntilTheIndicatorsAreBack() throws {
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: (2...7).map { "Drag Agent \($0)" })
        app.launch()
        enterImmersive()
        func gather(_ name: String) {
            hands.set { ($0.left, $0.right) = (.open, .open) }
            hands.clearReports()
            // The app has the open hands once it reports again after being told of them.
            wait("the hands to show before \(name)", for: 10) { !$0.isGathering && !$0.areHandsHidden && self.hands.reports.count > 2 }
            hands.clearReports()
            hands.set { $0.left = .fist }
            wait("the gather before \(name)", for: 10) { $0.isGathering && $0.flags.count >= 2 }
            // For captures, and for the ring to come to rest.
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            XCTAssertTrue(hands.reports.filter(\.isGathering).allSatisfy(\.areHandsHidden), "The hands showed during the gather")
            hands.clearReports()
        }
        let endings: [(String, (inout Hands.Held) -> Void)] = [
            ("the fist opens", { $0.left = .open }), ("the hand is lost", { $0.left = .none }), ("the other hand closes", { $0.right = .fist }),
        ]
        for (name, end) in endings {
            gather(name)
            hands.set(end)
            wait("the gather to end as \(name)", for: 10) { !$0.isGathering }
            wait("the hands to show after \(name)", for: 10) { !$0.areHandsHidden }
            XCTAssertTrue(hands.reports.contains { !$0.isGathering && $0.areHandsHidden }, "The hands showed before the indicators were back as \(name)")
            print("As \(name): " + hands.reports.map { "\($0.isGathering ? "gathering" : "let go") \($0.areHandsHidden ? "hidden" : "shown")" }.joined(separator: ", "))
        }

        gather("leaving Immersive")
        // The system can exit while a fist is held. The Agent Bar is suppressed during the grab.
        hands.press("End the Immersive visit")
        XCTAssertTrue(app.buttons["Immersive"].waitForExistence(timeout: 30), "Exit Immersive did not leave")
        // The next visit starts with no step done, and would leave again at once.
        hands.startOver()
        hands.set { ($0.left, $0.right) = (.open, .open) }
        // The window is back a little before the space has closed, and the space reports until it has.
        hands.clearReports()
        var heard = -1
        while heard != hands.reports.count {
            heard = hands.reports.count
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        print("Reports after the window was back: \(heard), hands hidden in \(hands.reports.filter(\.areHandsHidden).count)")
        hands.clearReports()
        enterImmersive()
        let next = hands.reports.map { $0.areHandsHidden ? "hidden" : "shown" }
        XCTAssertFalse(next.contains("hidden"), "The hands stayed hidden on the next visit: \(next)")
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

        // A pinch that moves less than the threshold never picks up the centered window.
        hands.set { $0.left = .fist }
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
        hands.set { $0.left = .open }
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
        if !waitUntil(timeout, { hands.report.map(done) ?? false }) {
            XCTFail("Waited \(Int(timeout)) s for \(what); last report: \(String(describing: hands.report))")
        }
    }

    private func waitUntil(_ timeout: TimeInterval, _ done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if done() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return done()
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

    private static let resizablePage = """
        <!doctype html><html><head><title>Resizable Page</title>\(UITestChat.style)</head><body>
        <p>My layout follows the browser viewport.</p>
        <form method="get"></form>
        <script>
        function report(event) {
          fetch('/event?what=' + [event, innerWidth, innerHeight].join(':'));
        }
        addEventListener('resize', () => report('viewport'));
        addEventListener('load', () => report(location.pathname === '/continued' ? 'continued' : 'loaded'));
        if (location.pathname === '/resizable') {
          const form = document.querySelector('form');
          const poll = setInterval(() => fetch('/go').then(r => r.text()).then(path => {
            if (!path) return;
            clearInterval(poll);
            form.action = path;
            form.requestSubmit();
          }), 300);
        }
        </script></body></html>
        """
}

/// What the app says each time it asks for the hands (`UITestGatherDrag.Report`).
private struct DragReport: Decodable {
    struct Window: Decodable {
        var key: String
        var position: [Float]
        var restingPosition: [Float]
        var isDragged: Bool
        var isCoasting: Bool
        var isCarried: Bool
        var anchor: [Float]
        var saved: [Float]?
        var drawnStrips: Float?
        var anchorStrips: Float?
        var scale: Float
        var size: [Float]
        var nearest: Float
        var opacity: Float
        var isCovered: Bool
    }

    struct Flag: Decodable {
        var name: String
        var position: [Float]
        var distance: Float
        var nextDistance: Float?
        var edge: String?
        var angles: [Float]?
    }

    struct Guide: Decodable {
        var edge: String
        var ends: [[Float]]
        var angles: [[Float]]
    }

    var eye: [Float]
    var headForward: [Float]
    var isGathering: Bool
    var areHandsHidden: Bool
    var isTurntableGrabbed: Bool
    var isFocusing: Bool
    var indicatorPhase: String?
    var windows: [Window]
    var flags: [Flag]
    var pinched: String?
    var pinchedIsActive: Bool?
    var aimed: String?
    var pinchDown: Bool
    var pinchTravel: [Float]?
    var offHand: Float
    var safeArea: [Float]
    var savedSafeArea: [Float]
    var edgeDrag: String?
    var guide: Guide?
    /// The middle of the bottom edge of the agent bar's field, then its elevation in degrees, from level
    /// and from straight ahead of the head the flags are drawn on.
    var barBottom: [Float]?

    func window(_ key: String) -> Window? { windows.first { $0.key == key } }
}

/// The hands the test holds, what the app last reported, and what the pages saw. The server's
/// routes run on its own queue.
private final class Hands: @unchecked Sendable {
    private struct ControlStep: Encodable {
        var number: Int
        var press: String?
        var look: [Float]?
        var safeArea: [Double]?
    }

    struct Held: Encodable {
        struct Pinch: Encodable {
            enum End: String, Encodable { case release, cancel }

            var window: String
            var at: [Float]
            var moved: [Float]
            var cancelled: Bool? = nil
            var releaseAfterTargetDisappears: Bool? = nil
            var end: End? = nil
        }

        enum Hand: String, Encodable { case none, open, fist }

        struct Carry: Encodable {
            enum Phase: String, Encodable { case held, opened, cancelled, tapped, aborted }

            var indicator: String
            var moved: [Float]
            var phase: Phase
            var hand: String? = nil
            var handAfterBegin: Hand? = nil
            var trackedSide: String? = nil
            var replayPreviousRelease: Bool? = nil
            var movedAfterBegin: [Float]? = nil
        }

        var left = Hand.none
        var right = Hand.none
        var pinch: Pinch?
        var carry: Carry?
    }

    private let lock = NSLock()
    private var held = Held()
    private var all: [DragReport] = []
    private var seen: [String] = []
    private var step = ControlStep(number: 0)
    private var named: [String] = []
    private var next = ""

    /// Every report, oldest first, and the latest.
    var reports: [DragReport] { lock.withLock { all } }
    var report: DragReport? { reports.last }
    var events: [String] { lock.withLock { seen } }

    func set(_ change: (inout Held) -> Void) { lock.withLock { change(&held) } }
    /// Runs the action of one of the space's own buttons (`UITestControls`).
    func press(_ button: String) { lock.withLock { step = ControlStep(number: step.number + 1, press: button) } }
    func look(_ degrees: Float) { lock.withLock { step = ControlStep(number: step.number + 1, look: [degrees]) } }
    /// Leaves the next visit nothing to do yet.
    func startOver() { lock.withLock { step = ControlStep(number: step.number + 1) } }
    /// Saves the Safe Area (`UITestControls`): top, bottom and both sides together, or each edge.
    func setSafeArea(_ angles: [Double]) { lock.withLock { step = ControlStep(number: step.number + 1, safeArea: angles) } }
    /// The buttons there are to press.
    var buttons: [String] { lock.withLock { named } }
    func pageSaw(_ event: String) { lock.withLock { seen.append(event) } }
    /// Where the resizable page goes next, when it asks (`/go`); nowhere while empty.
    var destination: String {
        get { lock.withLock { next } }
        set { lock.withLock { next = newValue } }
    }
    func clearReports() { lock.withLock { all = [] } }
    func clearEvents() { lock.withLock { seen = [] } }

    func answerControls(_ state: String) -> String {
        struct Report: Decodable { var buttons: [String] }
        return lock.withLock {
            if let report = try? JSONDecoder().decode(Report.self, from: Data(state.utf8)) { named = report.buttons }
            return (try? JSONEncoder().encode(step)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
    }

    func answer(_ state: String) -> String {
        lock.withLock {
            if let report = try? JSONDecoder().decode(DragReport.self, from: Data(state.utf8)) { all.append(report) }
            return (try? JSONEncoder().encode(held)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
    }
}
