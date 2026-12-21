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
        ("Safe Area", ["Top", "Bottom", "Sides"]),
        ("Following", ["Search field", "Off-screen window indicators", "Arm list"]),
        ("Window Scaling", ["Sideways amount", "Sideways curve", "Up and down amount", "Up and down curve", "Depth"]),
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

    private func launch(agents: [String] = [], floating: Bool = false, showingNames: Bool = false, legacyDepth: Double? = nil) {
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
        if let legacyDepth { app.launchArguments += ["-immersiveEdgeScaling.depth", String(legacyDepth)] }
        app.launch()
    }

    /// Says in the log when `name` is in view, and leaves a capture time to take it.
    private func shot(_ name: String, for time: TimeInterval = 3) {
        print("SHOT \(Date().timeIntervalSince1970) \(name)")
        RunLoop.current.run(until: Date().addingTimeInterval(time))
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
                for label in ["Thickness", "Glow", "Softness"] { scrollTo(element(label), named: label) }
            }
        }
        app.buttons["Cancel"].tap()
        XCTAssertTrue(tab("Following").waitForNonExistence(timeout: 10), "Cancel did not close Settings")

        // On the tab last used, also after quitting.
        openSettingsOutside()
        XCTAssertTrue(element("Sideways amount").waitForExistence(timeout: 10), "Settings did not open on the tab last used")
        launch()
        openSettingsOutside()
        XCTAssertTrue(element("Sideways amount").waitForExistence(timeout: 10), "Settings did not open on the tab last used after quitting")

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

    func testDepthDistanceStartsOffAndIsRemembered() throws {
        var depth: XCUIElement { app.sliders["immersiveEdgeScaling.depthDistance"] }
        func dragDepth(to position: CGFloat) throws {
            let knob = knob(of: depth)
            try bringScalingControlIntoView(knob)
            knob.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.2, thenDragTo: depth.coordinate(withNormalizedOffset: CGVector(dx: position, dy: 0.5)))
        }

        openScalingSettings(legacyDepth: 0.25)
        try bringScalingControlIntoView(knob(of: depth))
        XCTAssertEqual(depth.value as? String, "Off")
        try dragDepth(to: 0.8)
        let distance = try XCTUnwrap(depth.value as? String)
        XCTAssertTrue(distance.hasSuffix(" cm"))
        openScalingSettings()
        try bringScalingControlIntoView(knob(of: depth))
        XCTAssertEqual(depth.value as? String, distance)
        try dragDepth(to: 0)
    }

    func testResponseCurvesCanBeDraggedRememberedAndReset() throws {
        let settings = ["sidewaysCurve", "upDownCurve"]
        func handle(_ setting: String) throws -> XCUIElement {
            let slider = app.sliders["immersiveEdgeScaling.\(setting)"]
            try bringScalingControlIntoView(knob(of: slider))
            return slider
        }

        func reset(_ setting: String) throws {
            let button = app.buttons["immersiveEdgeScaling.\(setting).reset"]
            try bringScalingControlIntoView(button)
            button.tap()
        }

        openScalingSettings()
        let hint = app.staticTexts["Drag the ring left to shrink sooner, or right to shrink later."].firstMatch
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Window size (% of saved size)"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Head angle from center (°)"].firstMatch.exists)
        var defaults: [String: String] = [:]
        var edited: [String: String] = [:]
        for setting in settings {
            try reset(setting)
            let handle = try handle(setting)
            let original = try XCTUnwrap(handle.value as? String)
            defaults[setting] = original
            let point = knob(of: handle)
            let from = point.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            from.press(forDuration: 0.2, thenDragTo: from.withOffset(CGVector(dx: 48, dy: 0)),
                       withVelocity: .slow, thenHoldForDuration: 0.3)
            let current = try XCTUnwrap(handle.value as? String)
            XCTAssertNotEqual(current, original, "\(setting) did not move")
            edited[setting] = current

            // visionOS XCTest records a video but does not expose window screenshot capture.
            print("CURVE_CAPTURE \(setting) \(Date().timeIntervalSince1970) \(current)")

            if setting == "sidewaysCurve" {
                let top = point.frame.minY
                let offHandle = point.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                    .withOffset(CGVector(dx: -64, dy: 0))
                offHandle.press(forDuration: 0.1, thenDragTo: offHandle.withOffset(CGVector(dx: 0, dy: -100)))
                XCTAssertTrue(!point.exists || point.frame.minY < top - 20, "A drag outside the handle should scroll the form")
                if !point.exists || !point.isHittable {
                    try scalingForm().swipeDown(velocity: .slow)
                    try bringScalingControlIntoView(point)
                }
                XCTAssertEqual(handle.value as? String, current, "Scrolling beside the handle should not edit the curve")
            }
        }

        openScalingSettings()
        for setting in settings {
            XCTAssertEqual(try handle(setting).value as? String, edited[setting], "\(setting) was not remembered")
        }
        try reset("sidewaysCurve")
        XCTAssertEqual(try handle("sidewaysCurve").value as? String, defaults["sidewaysCurve"])
        XCTAssertEqual(try handle("upDownCurve").value as? String, edited["upDownCurve"])
        try reset("upDownCurve")
        for setting in settings {
            XCTAssertEqual(try handle(setting).value as? String, defaults[setting])
        }
    }

    private func knob(of slider: XCUIElement) -> XCUIElement {
        slider.descendants(matching: .other).matching(identifier: "AXSliderKnob").firstMatch
    }

    private func openScalingSettings(legacyDepth: Double? = nil) {
        launch(legacyDepth: legacyDepth)
        openSettingsOutside()
        tab("Window Scaling").tap()
    }

    private func scalingForm() throws -> XCUIElement {
        try XCTUnwrap(app.collectionViews.matching(NSPredicate(format: "identifier != 'Sidebar' AND label != 'Sidebar'"))
            .allElementsBoundByIndex.last)
    }

    private func bringScalingControlIntoView(_ target: XCUIElement) throws {
        let form = try scalingForm()
        let barBottom = app.navigationBars["Window Scaling"].frame.maxY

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
            // The curve plots extend the form beyond a viewport. Their controls are exercised by
            // the dedicated curve tests, while this checks the section shown when switching tabs.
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
        wait("the tab last used") { $0.list.contains { $0.contains("Sideways amount") } }

        // The same outside.
        try press("Menu")
        wait("the menu") { $0.buttons.contains("Exit Immersive") }
        _ = controls.next(press: "Exit Immersive")
        openSettingsOutside()
        XCTAssertTrue(element("Sideways amount").waitForExistence(timeout: 10), "Settings did not open on the tab last used in Immersive")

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
        try press("Menu")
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
