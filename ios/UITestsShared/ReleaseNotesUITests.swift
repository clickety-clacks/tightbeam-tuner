import XCTest

/// After an update, What's New lists what the builds since Tuner was last opened changed on this
/// device, and Settings lists every build that changed something here. Neither shows other
/// platforms' items, "Breaking changes: None" or a Compatibility that asks for nothing.
@MainActor
final class ReleaseNotesUITests: XCTestCase {
    private struct Note: Decodable {
        struct Item: Decodable {
            let title: String
            let detail: String
            let platforms: [String]?
        }
        let version: String
        let build: Int
        let date: String
        let items: [Item]
    }

    private var platform: String {
#if os(visionOS)
        "vision"
#else
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
#endif
    }

    /// The build the tests update to. Newer notes don't change what they expect.
    private let current = 127

    private func platformItems(_ note: Note) -> [Note.Item] {
        note.items.filter { $0.platforms?.contains(platform) ?? true }
    }

    /// No build up to `current` has a Compatibility item that asks for anything.
    private func items(_ note: Note) -> [Note.Item] {
        let items = platformItems(note).filter { $0.title != "Compatibility" && $0.detail != "None." }
        return items.allSatisfy { $0.title == "What to Test" } ? [] : items
    }

    private func heading(_ note: Note) -> String { "\(note.version) (\(note.build)) · \(note.date)" }

    private func launch(updatingFrom lastSeen: Int?) -> XCUIApplication {
        let app = XCUIApplication()
        var arguments = UITestChat.seededDefaults()
        if let marker = arguments.firstIndex(of: "-releaseNotesLastSeenBuild") {
            arguments.removeSubrange(marker...marker + 1)
        }
        app.launchArguments += arguments
        if let lastSeen { app.launchArguments += ["-releaseNotesLastSeenBuild", String(lastSeen)] }
        app.launchEnvironment["TUNER_UITEST_BUILD"] = String(current)
        app.launch()
        return app
    }

#if !os(visionOS)
    /// Builds 120 to 127 changed only Vision Pro.
    func testVisionProOnlyBuildsDoNotOpenWhatsNew() {
        // The second launch has only the mark the first one left.
        for lastSeen in [119, nil] {
            let app = launch(updatingFrom: lastSeen)
            XCTAssertTrue(app.staticTexts[UITestChat.agentName].firstMatch.waitForExistence(timeout: 30)
                || app.buttons["Show Sidebar"].exists, "Tuner did not open")
            XCTAssertFalse(app.buttons["Continue"].waitForExistence(timeout: 8), "What's New opened with nothing to show")
            attachScreenshot(of: app, named: "no-whats-new-\(platform)")
            app.terminate()
        }
    }

    /// Between 118 and 127, only 119 changed anything on iPhone and iPad.
    func testWhatsNewAcrossMixedBuildsShowsOnlyThisDevicesChanges() {
        let app = launch(updatingFrom: 118)
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 30), "What's New did not open")
        for title in ["No more SSH", "Already connected? Nothing to do", "What to Test", "Breaking changes"] {
            XCTAssertEqual(app.staticTexts.matching(identifier: title).count, 1, title)
        }
        XCTAssertFalse(app.staticTexts["Compatibility"].exists)
        XCTAssertFalse(app.staticTexts["None."].exists)
        attachScreenshot(of: app, named: "whats-new-mixed-\(platform)")
    }
#endif

    func testNotesShowOnlyThisPlatformsItems() throws {
        continueAfterFailure = false
        let folder = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "TightbeamTuner/ReleaseNotes")
        let notes = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .map { try JSONDecoder().decode(Note.self, from: Data(contentsOf: $0)) }
            // Vision Pro's list starts at its first build.
            .filter { $0.build <= current && (platform != "vision" || $0.build >= 95) }
            .sorted { $0.build > $1.build }
        let latest = try XCTUnwrap(notes.first)
        let lastSeen = 105
        let shownDetails = Set(notes.flatMap(items).map(\.detail))
        let hiddenDetails = Set(notes.flatMap(\.items).map(\.detail)).subtracting(shownDetails)
        XCTAssertFalse(hiddenDetails.isEmpty)

        let app = launch(updatingFrom: lastSeen)
        defer { app.terminate() }
        let hidden = app.staticTexts.matching(NSPredicate(format: "label IN %@",
            Array(hiddenDetails) + notes.filter { items($0).isEmpty }.map(heading)))

        let done = app.buttons["Continue"]
        XCTAssertTrue(done.waitForExistence(timeout: 30), "What's New did not open")
        for note in notes {
            for item in items(note) where note.build > lastSeen {
                XCTAssertTrue(text(item.detail, in: app).exists, "Missing: \(note.build) \(item.title)")
            }
        }
        XCTAssertEqual(hidden.count, 0, "What's New shows something that is not for this device")
        attachScreenshot(of: app, named: "whats-new-\(platform)")
        done.tap()

        // An iPad in portrait opens on the chat area, with the agent list behind Show Sidebar.
        let sidebar = app.buttons["Show Sidebar"]
        if !app.buttons["Settings"].waitForExistence(timeout: 5), sidebar.exists { sidebar.tap() }
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 10))
        app.buttons["Settings"].tap()
#if os(visionOS)
        let general = app.buttons["General"]
        XCTAssertTrue(general.waitForExistence(timeout: 10))
        general.tap()
#endif
        let compatibility = try XCTUnwrap(platformItems(latest).first { $0.title == "Compatibility" })
        scroll(app, to: app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", compatibility.detail)).firstMatch)
        let releaseNotes = app.buttons["Release Notes"]
        scroll(app, to: releaseNotes)
        releaseNotes.tap()
        XCTAssertTrue(app.navigationBars["Release Notes"].waitForExistence(timeout: 10))
        for (index, note) in notes.filter({ !items($0).isEmpty }).enumerated() {
            scroll(app, to: text(heading(note), in: app))
            if index % 3 == 0 { attachScreenshot(of: app, named: "release-notes-\(platform)-\(note.build)") }
            for item in items(note) { scroll(app, to: text(item.detail, in: app)) }
            XCTAssertEqual(hidden.count, 0, "Release Notes shows something that is not for this device near \(note.build)")
        }
    }

    /// Details are longer than the 128 characters an element subscript accepts.
    private func text(_ label: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private func scroll(_ app: XCUIApplication, to element: XCUIElement) {
        for _ in 0..<12 where !element.exists {
#if os(visionOS)
            // The app has no one window to swipe on visionOS; the sheet's topmost list does. The agent
            // list stays on screen behind the sheet.
            app.collectionViews.matching(NSPredicate(format: "identifier != 'Sidebar' AND label != 'Sidebar'"))
                .allElementsBoundByIndex.last?.swipeUp(velocity: .slow)
#else
            app.swipeUp(velocity: .slow)
#endif
        }
        XCTAssertTrue(element.exists, "Not found: \(element)")
    }

    private func attachScreenshot(of app: XCUIApplication, named name: String) {
        // A UI test cannot take screenshots on visionOS.
#if !os(visionOS)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
#endif
    }
}
