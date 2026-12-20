import XCTest

/// The sound volumes and the safe area in Settings, outside the Immersive Space: a master slider and one for each
/// sound, each of which moves and is where it was left when Tuner is opened again.
///
/// A UI test hears nothing. The app logs each take it plays and its level (subsystem
/// `co.clicketyclacks.tightbeam-tuner`, category `SoundEngine`): to see the takes the moving
/// sliders play, read that log from the simulator while this test runs.
@MainActor
final class VisionSoundVolumeUITests: XCTestCase {
    private static let sliders = ["Master", "Flame", "Tap", "Gather", "Release", "List row in", "List row out"]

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
        try openSettings()
        var left: [String: String] = [:]
        for (index, title) in Self.sliders.enumerated() {
            let slider = try slider(title)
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

        try openSettings()
        for title in Self.sliders {
            XCTAssertEqual(try slider(title).value as? String, left[title], "\(title) was not remembered")
        }
    }

    /// The safe area's sliders, below the sounds', move and are remembered the same way.
    func testEachSafeAreaSliderMovesAndIsRemembered() throws {
        try openSettings()
        var left: [String: String] = [:]
        for (index, title) in ["Top", "Bottom", "Sides"].enumerated() {
            let slider = try safeAreaSlider(title)
            drag(slider, to: 0.9)
            let high = try XCTUnwrap(slider.value as? String)
            drag(slider, to: 0.15 + 0.15 * CGFloat(index))
            let low = try XCTUnwrap(slider.value as? String)
            XCTAssertNotEqual(high, low, "\(title) did not move")
            left[title] = low
            sleep(1) // For captures.
        }
        XCTAssertNotEqual(left["Top"], left["Bottom"], "Top and Bottom moved together")
        app.terminate()

        try openSettings()
        for title in ["Top", "Bottom", "Sides"] {
            XCTAssertEqual(try safeAreaSlider(title).value as? String, left[title], "\(title) was not remembered")
        }
    }

    private func safeAreaSlider(_ title: String) throws -> XCUIElement {
        let slider = app.sliders["safeArea.\(title.lowercased())"]
        let form = try XCTUnwrap(app.collectionViews.matching(NSPredicate(format: "identifier != 'Sidebar' AND label != 'Sidebar'"))
            .allElementsBoundByIndex.last)
        for _ in 0..<20 where !(slider.exists && slider.isHittable) {
            // Move less than a screen so a single row cannot skip over the visible form.
            form.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.72))
                .press(forDuration: 0.05, thenDragTo: form.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.35)),
                       withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(slider.exists && slider.isHittable, "No visible slider for \(title)")
        return slider
    }

    private func openSettings() throws {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchArguments += UITestChat.seededDefaults()
        app.launch()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30))
        settings.tap()
        XCTAssertTrue(app.sliders["Master"].waitForExistence(timeout: 10), "Settings has no sound volumes")
    }

    private func slider(_ title: String) throws -> XCUIElement {
        let slider = app.sliders[title]
        for _ in 0..<12 where !(slider.exists && slider.isHittable) {
            // The app has no one window to swipe on visionOS; the sheet's topmost list does.
            app.collectionViews.matching(NSPredicate(format: "identifier != 'Sidebar' AND label != 'Sidebar'"))
                .allElementsBoundByIndex.last?.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(slider.exists, "No slider for \(title)")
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
