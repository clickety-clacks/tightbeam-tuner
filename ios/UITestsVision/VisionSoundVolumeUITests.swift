import XCTest

/// The sound volumes in Settings, outside the Immersive Space: a master slider and one for each
/// sound, each of which moves and is where it was left when Tuner is opened again.
///
/// A UI test hears nothing. The app logs each take it plays and its level (subsystem
/// `co.clicketyclacks.tightbeam-tuner`, category `SoundEngine`): to see the takes the moving
/// sliders play, read that log from the simulator while this test runs.
@MainActor
final class VisionSoundVolumeUITests: XCTestCase {
    /// Each slider's name, and what it is stored and identified as.
    private static let sliders = [
        ("Master", "soundVolume.master"), ("Flame", "soundVolume.flameWhump"), ("Tap", "soundVolume.indicatorBonk"),
        ("Gather", "soundVolume.gather"), ("Release", "soundVolume.release"),
        ("List row in", "soundVolume.listIn"), ("List row out", "soundVolume.listOut"),
    ]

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
        for (index, (title, key)) in Self.sliders.enumerated() {
            let slider = try slider(key)
            XCTAssertEqual(slider.label, title)
            slider.adjust(toNormalizedSliderPosition: 0.9)
            let high = try XCTUnwrap(slider.value as? String)
            // Each is left somewhere different, low on its track.
            slider.adjust(toNormalizedSliderPosition: 0.1 + 0.05 * CGFloat(index))
            let low = try XCTUnwrap(slider.value as? String)
            XCTAssertGreaterThan(try percent(high), try percent(low) + 20, "\(title) did not move")
            left[title] = low
            sleep(1) // For the take the slider plays, and captures.
        }
        app.terminate()

        try openSettings()
        for (title, key) in Self.sliders {
            XCTAssertEqual(try slider(key).value as? String, left[title], "\(title) was not remembered")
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
        let master = app.descendants(matching: .any).matching(identifier: Self.sliders[0].1).firstMatch
        if !master.waitForExistence(timeout: 10) {
            print(app.debugDescription)
            XCTFail("Settings has no sound volumes")
        }
    }

    private func slider(_ key: String) throws -> XCUIElement {
        let slider = app.descendants(matching: .any).matching(identifier: key).firstMatch
        for _ in 0..<12 where !(slider.exists && slider.isHittable) {
            // The app has no one window to swipe on visionOS; the sheet's topmost list does.
            app.collectionViews.matching(NSPredicate(format: "identifier != 'Sidebar' AND label != 'Sidebar'"))
                .allElementsBoundByIndex.last?.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(slider.exists, "No slider for \(key)")
        return slider
    }

    private func percent(_ value: String) throws -> Double {
        try XCTUnwrap(Double(value.trimmingCharacters(in: CharacterSet(charactersIn: "%"))), value)
    }
}
