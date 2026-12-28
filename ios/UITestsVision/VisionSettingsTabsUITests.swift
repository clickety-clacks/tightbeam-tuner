import XCTest
import simd

/// Settings' tabs on Vision Pro: every tab opens and holds its settings, outside the Immersive Space,
/// where the strip of tabs sits along the leading edge of the Settings sheet, and in it, and Settings opens on the tab
/// last used. In Immersive the strip stays just off the window's leading edge as the
/// window pops in, turns, is pushed away and is resized, and other windows keep clear of it.
///
/// The Immersive Space's panels are not exposed to UI tests, so there the app presses the tabs and
/// tells the test what is in the list and where the strip is (`UITestControls`, `UITestWindowReport`).
/// That the names show on a look, and that a pinch lands on a tab, is for the headset to show. To see
/// the tabs, record the simulator with `xcrun simctl io <device> recordVideo` while this test runs:
/// each `SHOT` line printed says when something is in view.
@MainActor
final class VisionSettingsTabsUITests: ImmersiveControlsTestCase {
    private var server: PageServer!
    private let places = Places()

    /// Every tab, with what reads out in it.
    private static let tabs: [(name: String, holds: [String])] = [
        ("General", ["System", "Version", "Release Notes"]),
        ("Sounds", ["Master", "Flame", "Tap", "Gather", "Release", "List row in", "List row out"]),
        ("Flames", ["Distance", "Speed", "Size", "Flicker", "Brightness"]),
        ("Gestures", ["Turntable, following the fists", "Row height", "Force to switch rows"]),
        ("Indicators", ["Horizontal threshold", "Vertical threshold"]),
        ("Following", ["Off-screen window indicators", "Arm list", "Forward Hysteresis"]),
        ("Window Scaling", ["Window size", "Dead zone", "Smooth start", "Shrink sooner or later", "Size at the far edge", "Depth"]),
    ]
    private static let fields = ["Chat server URL", "Gateway URL", "Tightbeam user"]

    /// Where Settings and the other windows were at each report.
    private final class Places: @unchecked Sendable {
        struct Place {
            /// Three corners each, lower left, lower right and upper left.
            var window: [SIMD3<Double>], tabs: [SIMD3<Double>]
            /// Where the other windows are drawn, with their sizes in points.
            var others: [String: [Double]]
            var eye: [Double]
            var isMoving: Bool
            var drawnScale: Double

            var scale: Double { simd_distance(window[0], window[2]) }
        }

        private let lock = NSLock()
        private var places: [Place] = []

        var all: [Place] { lock.withLock { places } }
        func reset() { lock.withLock { places = [] } }
        func add(_ query: [String: String]) {
            func read(_ name: String) -> [String: [Double]] {
                (try? JSONDecoder().decode([String: [Double]].self, from: Data((query[name] ?? "").utf8))) ?? [:]
            }
            func corners(_ values: [Double]?) -> [SIMD3<Double>]? {
                values.map { values in stride(from: 0, to: values.count, by: 3).map { SIMD3(values[$0], values[$0 + 1], values[$0 + 2]) } }
            }
            let settings = read("settings")
            guard let window = corners(settings["window"]), let tabs = corners(settings["tabs"]), let eye = read("eye")["eye"],
                  let drawnScale = read("scales")["settings"]?.first else { return }
            let others = read("drawn").filter { $0.key != "settings" }
            lock.withLock {
                places.append(Place(window: window, tabs: tabs, others: others, eye: eye,
                                    isMoving: query["moving"] == "true", drawnScale: drawnScale))
            }
        }
    }

    override func setUp() async throws {
        continueAfterFailure = false
        let controls = controls, places = places
        server = try await PageServer.start(pages: ["/chat": UITestChat.page], routes: [
            "/controls": { PageServer.Response(body: controls.answer($0.query["state"] ?? "")) },
            "/windows": { request in
                places.add(request.query)
                return PageServer.Response(body: "")
            },
        ])
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    private func launch(agents: [String] = [], floating: Bool = false, showingNames: Bool = false, arguments: [String] = []) {
        app?.terminate()
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchEnvironment["TUNER_UITEST_WINDOW_REPORT"] = server.url("/windows").absoluteString
        app.launchEnvironment["TUNER_UITEST_WINDOW_REPORT_EVERY"] = "0.03"
        if showingNames { app.launchEnvironment["TUNER_UITEST_SETTINGS_TAB_NAMES"] = "1" }
        if floating { app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1" }
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: agents)
        app.launchArguments += ["-immersiveChatLayout.v1", "{}", "-immersiveBrowserLayout.v1", "{}"]
        app.launchArguments += arguments
        app.launch()
    }

    /// Says in the log when `name` is in view, and leaves a capture time to take it.
    private func shot(_ name: String, for time: TimeInterval = 3) {
        print("SHOT \(Date().timeIntervalSince1970) \(name)")
        RunLoop.current.run(until: Date().addingTimeInterval(time))
    }

    func testHeadStabilityControlsRememberDegreesAfterRelaunch() throws {
        let controls = ["immersiveHeadStability.deadZone", "immersiveHeadStability.smoothRamp", "immersiveForwardHysteresis"]
        func openFollowing() {
            launch()
            openSettingsOutside()
            tab("Following").tap()
        }
        func slider(_ key: String) throws -> XCUIElement {
            let slider = app.sliders[key]
            try bringScalingControlIntoView(knob(of: slider), in: "Following")
            return slider
        }
        openFollowing()
        var values: [String] = []
        for key in controls {
            let setting = try slider(key)
            let before = try XCTUnwrap(setting.value as? String)
            knob(of: setting).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.2, thenDragTo: setting.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: 0.5)))
            let value = try XCTUnwrap(setting.value as? String)
            XCTAssertNotEqual(value, before)
            values.append(value)
        }
        openFollowing()
        XCTAssertEqual(try controls.map { try XCTUnwrap(slider($0).value as? String) }, values)
    }

    func testEveryTabOutsideImmersive() throws {
        launch()
        openSettingsOutside()
        // Inside the leading edge of Settings, one under the other and clear of the form.
        let cancel = app.buttons["Cancel"].frame, icons = Self.tabs.map { tab($0.name).frame }
        print("The tabs are at \(icons) and Cancel at \(cancel)")
        for icon in icons { XCTAssertLessThan(icon.maxX, cancel.minX, "A tab overlaps the Settings form") }
        for (upper, lower) in zip(icons, icons.dropFirst()) { XCTAssertLessThan(upper.maxY, lower.minY + 1, "The tabs are not one under the other") }
        for (name, holds) in Self.tabs {
            tab(name).tap()
            XCTAssertTrue(element(holds[0]).waitForExistence(timeout: 10), "Settings did not open \(name)")
            shot("outside \(name)")
            for label in holds {
                if label == "Version" {
                    for field in Self.fields { scrollTo(app.textFields[field], named: field) }
                }
                scrollTo(element(label), named: label)
            }
            if name == "General" {
                for label in ["Immersive curve", "Thickness", "Glow", "Softness"] {
                    XCTAssertFalse(element(label).exists, "Unexpected demo setting: \(label)")
                }
            }
        }
        app.buttons["Cancel"].tap()
        XCTAssertTrue(tab("Following").waitForNonExistence(timeout: 10), "Cancel did not close Settings")

        // On the tab last used, also after quitting.
        openSettingsOutside()
        XCTAssertTrue(element("Window size").waitForExistence(timeout: 10), "Settings did not open on the tab last used")
        launch()
        openSettingsOutside()
        XCTAssertTrue(element("Window size").waitForExistence(timeout: 10), "Settings did not open on the tab last used after quitting")

        // What is typed stays while another tab is open, and a connection that fails says so, whichever
        // tab it was saved from.
        tab("General").tap()
        let host = app.textFields["Chat server URL"]
        let address = server.url("").absoluteString
        let previous = try XCTUnwrap(host.value as? String)
        host.tap()
        host.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count))
        host.typeText(address)
        XCTAssertEqual(host.value as? String, address)
        tab("Sounds").tap()
        XCTAssertTrue(element("Master").waitForExistence(timeout: 10))
        tab("General").tap()
        XCTAssertEqual(host.value as? String, address, "The address typed was lost")
        tab("Sounds").tap()
        app.buttons["Save and connect"].firstMatch.tap()
        XCTAssertTrue(host.waitForExistence(timeout: 60), "A failed connection did not show where it is set")
        scrollTo(element("That address didn't answer as a Tightbeam Chat server."), named: "connection error")
        XCTAssertTrue(app.buttons["Save and connect"].firstMatch.exists)
    }

    func testScalingDirectionsRememberTheirOwnSettingsAndDepth() throws {
        let identifiers = [
            "windowScalingFullSizeAngle", "windowScalingRampWidth", "windowScalingShape", "windowScalingEndpoint",
        ]
        let positions: [CGFloat] = [0.72, 0.73, 0.81, 0.39]

        func control(_ identifier: String) throws -> XCUIElement {
            let slider = app.sliders[identifier]
            try bringScalingControlIntoView(knob(of: slider))
            return slider
        }

        func drag(_ slider: XCUIElement, to position: CGFloat) {
            knob(of: slider).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.2, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: position, dy: 0.5)))
        }

        func values() throws -> [String] {
            try identifiers.map { try XCTUnwrap(control($0).value as? String) }
        }

        func choose(_ direction: String) throws {
            let tab = app.buttons[direction].firstMatch
            try bringScalingControlIntoView(tab)
            tab.tap()
        }

        openScalingSettings(arguments: ["-immersiveEdgeScaling.depth", "0.25"])
        XCTAssertFalse(app.sliders["windowScalingPreviewAngle"].exists)
        XCTAssertTrue(element("Open Settings in Immersive for a live preview.").exists)
        XCTAssertFalse(app.staticTexts["windowScalingLiveReading"].exists)
        let beforeSideways = try values()
        for (identifier, position) in zip(identifiers, positions) { drag(try control(identifier), to: position) }
        let sideways = try values()
        for (before, after) in zip(beforeSideways, sideways) { XCTAssertNotEqual(before, after) }

        try choose("Up and down")
        let beforeVertical = try values()
        for (identifier, position) in zip(identifiers, [0.32, 0.41, 0.22, 0.55]) { drag(try control(identifier), to: position) }
        let vertical = try values()
        for (before, after) in zip(beforeVertical, vertical) { XCTAssertNotEqual(before, after) }

        XCTAssertEqual(try depthSwitch().value as? String, "0", "The oldest Depth key does not turn Depth on")
        XCTAssertEqual(try control(Self.depthTarget).value as? String, "100 cm")
        drag(try control(Self.depthTarget), to: 1)
        XCTAssertEqual(try control(Self.depthTarget).value as? String, "200 cm", "The distance is set while Depth is off")
        try depthSwitch().tap()
        XCTAssertEqual(try depthSwitch().value as? String, "1")
        drag(try control(Self.depthTarget), to: 0)
        XCTAssertEqual(try control(Self.depthTarget).value as? String, "35 cm")
        try depthSwitch().tap()
        XCTAssertEqual(try depthSwitch().value as? String, "0")
        XCTAssertEqual(try control(Self.depthTarget).value as? String, "35 cm", "Turning Depth off keeps its distance")

        openScalingSettings()
        XCTAssertEqual(try values(), sideways)
        try choose("Up and down")
        XCTAssertEqual(try values(), vertical)
        let reset = app.buttons["Reset direction"]
        try bringScalingControlIntoView(reset)
        reset.tap()
        XCTAssertEqual(try values(), ["10°", "10°", "50", "75%"])
        try choose("Sideways")
        XCTAssertEqual(try values(), sideways)
        XCTAssertEqual(try depthSwitch().value as? String, "0")
        XCTAssertEqual(try control(Self.depthTarget).value as? String, "35 cm")
    }

    /// The earlier Depth was a relative pull: it turns Depth on at 100 cm, until Depth is set anew.
    /// Each run has a new simulator and tests run in name order, so nothing has set Depth before this.
    func testAnEarlierDepthOpensOnAt100CentimetersUntilChanged() throws {
        let earlier = ["-immersiveEdgeScaling.depthDistance", "0.4"]
        openScalingSettings(arguments: earlier)
        XCTAssertEqual(try depthSwitch().value as? String, "1")
        let target = app.sliders[Self.depthTarget]
        try bringScalingControlIntoView(target)
        XCTAssertEqual(target.value as? String, "100 cm")
        try depthSwitch().tap()
        XCTAssertEqual(try depthSwitch().value as? String, "0")

        openScalingSettings(arguments: earlier)
        XCTAssertEqual(try depthSwitch().value as? String, "0", "Turning Depth off wins over the earlier setting")
        openScalingSettings(arguments: ["-immersiveEdgeScaling.depthDistance", "0"])
        XCTAssertEqual(try depthSwitch().value as? String, "0")
    }

    private static let depthTarget = "immersiveEdgeScaling.depthTarget"

    private func depthSwitch() throws -> XCUIElement {
        let toggle = app.switches["immersiveEdgeScaling.depthEnabled"]
        try bringScalingControlIntoView(toggle)
        return toggle
    }

    private func knob(of slider: XCUIElement) -> XCUIElement {
        slider.descendants(matching: .other).matching(identifier: "AXSliderKnob").firstMatch
    }

    private func openScalingSettings(arguments: [String] = []) {
        launch(arguments: arguments)
        openSettingsOutside()
        tab("Window Scaling").tap()
    }

    private func scalingForm() throws -> XCUIElement {
        try XCTUnwrap(app.collectionViews.matching(NSPredicate(format: "identifier != 'Sidebar' AND label != 'Sidebar'"))
            .allElementsBoundByIndex.last)
    }

    private func bringScalingControlIntoView(_ target: XCUIElement, in tab: String = "Window Scaling") throws {
        let form = try scalingForm()
        let barBottom = app.navigationBars[tab].frame.maxY

        func isVisible() -> Bool {
            guard target.exists, target.isHittable else { return false }
            return target.frame.minY > barBottom && form.frame.contains(target.frame)
        }

        for _ in 0..<12 where !isVisible() {
            if target.exists && target.frame.minY <= barBottom {
                form.swipeDown(velocity: .slow)
            } else {
                form.swipeUp(velocity: .slow)
            }
        }
        XCTAssertTrue(isVisible(), "Could not reach \(target.identifier)")
    }

    func testEveryTabInImmersive() throws {
        launch(agents: ["Tabs Second Agent", "Tabs Third Agent"], floating: true)
        enterImmersive()
        try openSettingsInImmersive()
        for (name, holds) in Self.tabs {
            try press("\(name) tab")
            // The scaling form can extend beyond the viewport. Its controls have a dedicated test.
            let visible = name == "Window Scaling" ? Array(holds.prefix(2)) : holds
            wait("\(name) to hold \(visible)") { report in visible.allSatisfy { label in report.list.contains { $0.contains(label) } } }
            if name == "General" { wait("the connection") { report in Self.fields.allSatisfy { report.fields[$0] != nil } } }
            // Only its own.
            for other in Self.tabs where other.name != name {
                XCTAssertFalse(controls.report?.list.contains(other.holds[0]) ?? false, "\(name) also holds \(other.holds[0])")
            }
            shot("immersive \(name)")
        }
        try press("Close Settings")
        wait("Settings to close") { $0.windowsOpen["settings"] == nil && !$0.buttons.contains("Following tab") }
        try openSettingsInImmersive()
        wait("the tab last used") { $0.list.contains { $0.contains("Window size") } }

        // The same outside.
        try openAgentBarMenu()
        wait("the menu") { $0.buttons.contains("Exit Immersive") }
        _ = controls.next(press: "Exit Immersive")
        openSettingsOutside()
        XCTAssertTrue(element("Window size").waitForExistence(timeout: 10), "Settings did not open on the tab last used in Immersive")

        // For a picture of the names, which show on a look.
        launch(floating: true, showingNames: true)
        enterImmersive()
        try openSettingsInImmersive()
        try press("Sounds tab")
        shot("immersive names")
    }

    func testTheStripStaysWithTheWindow() throws {
        launch(agents: ["Tabs Second Agent", "Tabs Third Agent"], floating: true)
        enterImmersive()
        wait("the windows") { $0.windowsOpen.count == 3 }
        sleep(3)
        places.reset()
        try openSettingsInImmersive()
        sleep(2)
        let popIn = places.all, open = try XCTUnwrap(popIn.last)
        let smallest = try XCTUnwrap(popIn.map(\.scale).min())
        print("Settings popped in from \(smallest / open.scale) of its size over \(popIn.count) reports")
        XCTAssertLessThan(smallest, 0.97 * open.scale, "No report of Settings popping in")
        for place in popIn { checkStrip(place, "popping in") }

        // The windows beside Settings made room for the strip too.
        let edge = azimuth(open.tabs[0], from: open.eye)
        for (key, other) in open.others {
            let center = SIMD3(other[0], other[1], other[2]), away = simd_distance(center, SIMD3(open.eye[0], open.eye[1], open.eye[2]))
            let from = azimuth(center, from: open.eye), half = atan2(other[3] / 2 / 1360, away)
            print("\(key) from \(from - half) to \(from + half); the strip begins at \(edge)")
            if from < edge { XCTAssertLessThan(from + half, edge + 0.002, "\(key) reaches into the strip") }
        }
        shot("strip straight ahead")

        func after(_ name: String, _ step: Int) throws -> Places.Place {
            places.reset()
            try perform(step, "\(name) did nothing")
            var last = 0
            let end = Date().addingTimeInterval(20)
            while Date() < end {
                RunLoop.current.run(until: Date().addingTimeInterval(1))
                let all = places.all
                if all.count > last + 5, let a = all.last, !a.isMoving, simd_distance(a.window[0], all[all.count - 6].window[0]) < 0.0005 { break }
                last = all.count
            }
            for place in places.all { checkStrip(place, name) }
            shot("strip \(name)")
            return try XCTUnwrap(places.all.last)
        }
        // To the side, where it faces the user from there.
        let turned = try after("turned", controls.next(fists: .init(turn: -0.35, seconds: 0.8, hold: 1.5)))
        let turn = acos(min(1, simd_dot(across(turned.window), across(open.window)))) * 180 / .pi
        print("The window turned \(turn) degrees")
        XCTAssertGreaterThan(turn, 15, "The window did not turn")
        let resized = try after("turned and resized", controls.next(resize: .init(window: "settings", width: 480, height: 560)))
        XCTAssertLessThan(resized.scale, 0.8 * open.scale, "The window was not resized")
        let away = try after("turned, resized and pushed away", controls.next(fists: .init(spread: 1.35, seconds: 0.8, hold: 1.5)))
        XCTAssertGreaterThan(distance(away), 1.2 * distance(resized), "The window was not pushed away")
    }

    /// The strip is in the window's own plane, or just in front of it, upright with it, half way up its
    /// leading edge and as far off it as it is wide, at any scale.
    private func checkStrip(_ place: Places.Place, _ name: String) {
        let right = across(place.window), up = simd_normalize(place.window[2] - place.window[0]), front = simd_cross(right, up)
        XCTAssertEqual(simd_dot(across(place.tabs), right), 1, accuracy: 1e-4, "\(name): the strip is turned")
        XCTAssertEqual(simd_dot(simd_normalize(place.tabs[2] - place.tabs[0]), up), 1, accuracy: 1e-4, "\(name): the strip is tilted")
        let scale = place.drawnScale, width = simd_distance(place.tabs[0], place.tabs[1])
        XCTAssertEqual(width, scale * 68 / 1360, accuracy: 2e-4, "\(name): the strip's size")
        let gap = simd_dot(place.window[0] - place.tabs[1], right), ahead = simd_dot(place.tabs[0] - place.window[0], front)
        XCTAssertEqual(gap, scale * 16 / 1360, accuracy: 2e-4, "\(name): the strip is not just off the window's edge")
        XCTAssertEqual(ahead, scale * 0.008, accuracy: 2e-4, "\(name): the strip is not just in front")
        let middle = (place.window[0] + place.window[2]) / 2, own = (place.tabs[0] + place.tabs[2]) / 2
        XCTAssertEqual(simd_dot(own - middle, up), 0, accuracy: 2e-4, "\(name): the strip is not half way up")
    }

    private func across(_ corners: [SIMD3<Double>]) -> SIMD3<Double> { simd_normalize(corners[1] - corners[0]) }
    private func distance(_ place: Places.Place) -> Double {
        simd_distance((place.window[1] + place.window[2]) / 2, SIMD3(place.eye[0], place.eye[1], place.eye[2]))
    }

    /// To the right of where the eye faces, in radians.
    private func azimuth(_ point: SIMD3<Double>, from eye: [Double]) -> Double {
        remainder(atan2(point.x - eye[0], eye[2] - point.z) - eye[3], 2 * .pi)
    }

    private func enterImmersive() {
        controls.startOver()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 30))
        immersive.tap()
        wait("a window in Immersive", timeout: 60) { !$0.windowsOpen.isEmpty }
    }

    private func openSettingsInImmersive() throws {
        try openAgentBarMenu()
        try press("Settings…")
        wait("Settings to open") { $0.windowsOpen["settings"] != nil && $0.buttons.contains("General tab") }
    }

    private func openSettingsOutside() {
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30))
        settings.tap()
        if !tab("General").waitForExistence(timeout: 10) { print(app.debugDescription) }
        XCTAssertTrue(tab("General").exists, "Settings has no tabs")
    }

    private func tab(_ name: String) -> XCUIElement { settingsTab(name, in: app) }

    private func scrollTo(_ element: XCUIElement, named name: String) {
        let form = app.collectionViews.matching(NSPredicate(format: "identifier != 'Sidebar' AND label != 'Sidebar'"))
            .allElementsBoundByIndex.last
        for _ in 0..<12 where !element.exists { form?.swipeUp(velocity: .slow) }
        XCTAssertTrue(element.exists, "Settings has no \(name)")
    }

    private func element(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }
}
