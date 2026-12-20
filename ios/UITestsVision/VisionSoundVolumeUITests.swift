import XCTest

/// The sound volumes in Settings, outside the Immersive Space: a master slider and one for each
/// sound, each of which moves and is where it was left when Tuner is opened again. So are the sliders
/// for the rows of windows in Immersive, and for how windows there are scaled.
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
        try checkSliders(Self.sliders)
    }

    /// The sliders for the rows in Immersive, set from outside it.
    func testTheRowSlidersMoveAndAreRemembered() throws {
        try checkSliders(["immersiveRows.height", "immersiveRows.force", "immersiveRows.hold"])
    }

    /// The sliders for how windows in Immersive shrink toward the edges of view, set from outside it.
    func testTheWindowScalingSlidersMoveAndAreRemembered() throws {
        try checkSliders([
            "immersiveEdgeScaling.sidewaysAmount", "immersiveEdgeScaling.sidewaysCurve",
            "immersiveEdgeScaling.upDownAmount", "immersiveEdgeScaling.upDownCurve",
        ])
    }

    private func checkSliders(_ titles: [String]) throws {
        try openSettings()
        var left: [String: String] = [:]
        for (index, title) in titles.enumerated() {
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
        for title in titles {
            XCTAssertEqual(try slider(title).value as? String, left[title], "\(title) was not remembered")
        }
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
        let forms = app.collectionViews.matching(NSPredicate(format: "identifier != 'Sidebar' AND label != 'Sidebar'"))
        let form = try XCTUnwrap(forms.allElementsBoundByIndex.last, "No Settings form")
        let isSound = Self.sliders.contains(title)
        for _ in 0..<24 {
            let visible = form.frame.insetBy(dx: 0, dy: 42)
            if slider.exists && slider.isHittable && (isSound || visible.contains(slider.frame)) { return slider }
            if isSound {
                form.swipeUp(velocity: .slow)
            } else {
                // Keep the gesture in the form's content. A short, slow scroll exposes lazy rows
                // one group at a time, and moves a clipped knob away from the toolbar.
                let up = !slider.exists || slider.frame.midY > visible.midY
                let start = form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.65 : 0.35))
                let end = form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.35 : 0.65))
                start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
            }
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
