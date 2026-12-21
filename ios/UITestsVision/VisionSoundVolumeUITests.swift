import XCTest

/// The sound, flame, row, window scaling and Safe Area sliders in Settings outside the Immersive Space. Each slider
/// moves and is where it was left when Tuner is opened again.
///
/// A UI test hears nothing. The app logs each take it plays and its level (subsystem
/// `co.clicketyclacks.tightbeam-tuner`, category `SoundEngine`): to see the takes the moving
/// sliders play, read that log from the simulator while this test runs.
@MainActor
final class VisionSoundVolumeUITests: XCTestCase {
    private static let volumes = ["Master", "Flame", "Tap", "Gather", "Release", "List row in", "List row out"]

    private var server: PageServer!
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        server = try await PageServer.start(pages: ["/chat": UITestChat.page])
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testEachSoundHasAVolumeSliderThatMovesAndIsRemembered() throws {
        try checkSliders(Self.volumes, tab: "Sounds")
    }

    func testEachFlameSliderMovesAndIsRemembered() throws {
        try checkSliders(["Distance", "Speed", "Size", "Flicker", "Brightness"], tab: "Flames", identifierPrefix: "flame-slider-")
    }

    /// The sliders for the rows in Immersive, set from outside it.
    func testTheRowSlidersMoveAndAreRemembered() throws {
        try checkSliders(["immersiveRows.height", "immersiveRows.force", "immersiveRows.hold"], tab: "Gestures")
    }

    func testTheWindowScalingSlidersMoveAndAreRemembered() throws {
        try checkSliders(["sidewaysAmount", "upDownAmount"],
                         tab: "Window Scaling", identifierPrefix: "immersiveEdgeScaling.", firstSlider: "immersiveEdgeScaling.sidewaysAmount")
    }

    private func checkSliders(_ titles: [String], tab: String, identifierPrefix: String = "", firstSlider: String? = nil) throws {
        try openSettings(tab: tab, firstSlider: firstSlider)
        var left: [String: String] = [:]
        for (index, title) in titles.enumerated() {
            let slider = try slider(identifierPrefix + title)
            drag(slider, to: 0.9)
            let high = try XCTUnwrap(slider.value as? String)
            // Each is left somewhere different, low on its track.
            drag(slider, to: 0.1 + 0.05 * CGFloat(index))
            let low = try XCTUnwrap(slider.value as? String)
            XCTAssertGreaterThan(try percent(high), try percent(low) + 20, "\(title) did not move")
            left[title] = low
            sleep(1) // For the take the slider plays, and captures.
        }
        app.terminate()

        try openSettings(tab: tab, firstSlider: firstSlider)
        for title in titles {
            XCTAssertEqual(try slider(identifierPrefix + title).value as? String, left[title], "\(title) was not remembered")
        }
    }

    /// The safe area sliders move and are remembered the same way.
    func testEachSafeAreaSliderMovesAndIsRemembered() throws {
        try openSettings(tab: "Indicators")
        var left: [String: String] = [:]
        for (index, title) in ["Top", "Bottom", "Sides"].enumerated() {
            let slider = try safeAreaSlider(title)
            drag(slider, to: 0.9)
            let high = try XCTUnwrap(slider.value as? String)
            drag(slider, to: [0.15, 0.30, 0.25][index])
            let low = try XCTUnwrap(slider.value as? String)
            XCTAssertNotEqual(high, low, "\(title) did not move")
            left[title] = low
            sleep(1) // For captures.
        }
        XCTAssertNotEqual(left["Top"], left["Bottom"], "Top and Bottom moved together")
        app.terminate()

        try openSettings(tab: "Indicators")
        for title in ["Top", "Bottom", "Sides"] {
            XCTAssertEqual(try safeAreaSlider(title).value as? String, left[title], "\(title) was not remembered")
        }
    }

    func testIndicatorAppearanceSlidersAreIndependentAndRemembered() throws {
        try openSettings(tab: "Indicators")
        let horizontal = "indicatorAppearance.horizontal", vertical = "indicatorAppearance.vertical"
        let top = "safeArea.top"
        let originalTop = try indicatorSlider(top).value as? String
        let originalVertical = try indicatorSlider(vertical).value as? String
        drag(try indicatorSlider(horizontal), to: 0.8)
        let horizontalAngle = try XCTUnwrap(try indicatorSlider(horizontal).value as? String)
        XCTAssertNotEqual(horizontalAngle, "45°")
        XCTAssertEqual(try indicatorSlider(vertical).value as? String, originalVertical)
        drag(try indicatorSlider(vertical), to: 0.25)
        let verticalAngle = try XCTUnwrap(try indicatorSlider(vertical).value as? String)
        XCTAssertNotEqual(verticalAngle, originalVertical)
        XCTAssertEqual(try indicatorSlider(horizontal).value as? String, horizontalAngle)
        XCTAssertEqual(try indicatorSlider(top).value as? String, originalTop)

        app.terminate()
        app.launch()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30))
        settings.tap()
        XCTAssertTrue(app.navigationBars["Indicators"].waitForExistence(timeout: 10))
        XCTAssertEqual(try indicatorSlider(horizontal).value as? String, horizontalAngle)
        XCTAssertEqual(try indicatorSlider(vertical).value as? String, verticalAngle)
        XCTAssertEqual(try indicatorSlider(top).value as? String, originalTop)
    }

    private func safeAreaSlider(_ title: String) throws -> XCUIElement {
        try indicatorSlider("safeArea.\(title.lowercased())")
    }

    private func indicatorSlider(_ identifier: String) throws -> XCUIElement {
        let slider = app.sliders[identifier]
        let form = try XCTUnwrap(app.collectionViews.matching(NSPredicate(format: "identifier != 'Sidebar' AND label != 'Sidebar'"))
            .allElementsBoundByIndex.last)
        let knob = slider.descendants(matching: .other).matching(identifier: "AXSliderKnob").firstMatch
        // The title bar lies over the top of the form; a knob under it cannot be dragged.
        let barBottom = app.navigationBars["Indicators"].frame.maxY
        func knobIsVisible() -> Bool {
            guard slider.exists, slider.isHittable, knob.exists else { return false }
            return knob.frame.minY > barBottom && form.frame.contains(knob.frame)
        }
        for _ in 0..<12 where !knobIsVisible() {
            if knob.exists ? knob.frame.minY <= barBottom : identifier.hasPrefix("indicatorAppearance.") {
                form.swipeDown(velocity: .slow)
            } else {
                form.swipeUp(velocity: .slow)
            }
        }
        XCTAssertTrue(
            knobIsVisible(),
            "No visible slider knob for \(identifier). Bar bottom \(barBottom), knob \(knob.exists ? knob.frame : .zero). \(form.debugDescription)"
        )
        return slider
    }

    private func openSettings(tab: String, firstSlider: String? = nil) throws {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_SETTINGS_SLIDER"] = firstSlider
        app.launchArguments += UITestChat.seededDefaults()
        app.launch()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30))
        settings.tap()
        let tabButton = settingsTab(tab, in: app)
        XCTAssertTrue(tabButton.waitForExistence(timeout: 10), "Settings has no \(tab) tab")
        tabButton.tap()
        XCTAssertTrue(app.navigationBars[tab].waitForExistence(timeout: 10))
        if let firstSlider {
            XCTAssertTrue(app.sliders[firstSlider].waitForExistence(timeout: 10),
                          "Settings has no slider for \(firstSlider). Settings: \(app.sliders.debugDescription)")
        }
    }

    private func slider(_ title: String) throws -> XCUIElement {
        let slider = app.sliders[title]
        for _ in 0..<12 {
            if slider.exists && slider.isHittable { return slider }
            let list = app.collectionViews.matching(NSPredicate(format: "identifier != 'Sidebar' AND label != 'Sidebar'"))
                .allElementsBoundByIndex.last
            try XCTUnwrap(list, "No Settings form").swipeUp(velocity: .slow)
        }
        XCTAssertTrue(slider.exists && slider.isHittable, "No visible slider for \(title). Settings: \(app.sliders.debugDescription)")
        return slider
    }

    /// Drags the slider's knob, as a hand does. `adjust(toNormalizedSliderPosition:)` finds no track
    /// to move along on visionOS.
    private func drag(_ slider: XCUIElement, to position: CGFloat) {
        slider.descendants(matching: .other).matching(identifier: "AXSliderKnob").firstMatch
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.2, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: position, dy: 0.5)))
    }

    private func percent(_ value: String) throws -> Double {
        try XCTUnwrap(Double(value.trimmingCharacters(in: CharacterSet(charactersIn: "%"))), value)
    }
}
