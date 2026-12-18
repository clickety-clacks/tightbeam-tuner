import XCTest

/// After an update, What's New lists the builds since Tuner was last opened and Settings lists
/// every build, each with this device's items and the common ones, and none for other platforms.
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

    private func items(_ note: Note) -> [Note.Item] {
        note.items.filter { $0.platforms?.contains(platform) ?? true }
    }

    func testNotesShowOnlyThisPlatformsItems() throws {
        continueAfterFailure = false
        let folder = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "TightbeamTuner/ReleaseNotes")
        let notes = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .map { try JSONDecoder().decode(Note.self, from: Data(contentsOf: $0)) }
            // Vision Pro's list starts at its first build.
            .filter { platform != "vision" || $0.build >= 95 }
            .sorted { $0.build > $1.build }
        let current = try XCTUnwrap(notes.first)
        let lastSeen = current.build - 4
        let shownDetails = Set(notes.flatMap(items).map(\.detail))
        let hiddenDetails = Set(notes.flatMap(\.items).map(\.detail)).subtracting(shownDetails)
        XCTAssertFalse(hiddenDetails.isEmpty)

        let app = XCUIApplication()
        app.launchArguments += UITestChat.seededDefaults()
        app.launchArguments += ["-releaseNotesLastSeenBuild", String(lastSeen)]
        app.launchEnvironment["TUNER_UITEST_BUILD"] = String(current.build)
        app.launch()
        defer { app.terminate() }
        let hidden = app.staticTexts.matching(NSPredicate(format: "label IN %@", Array(hiddenDetails)))

        let done = app.buttons["Continue"]
        XCTAssertTrue(done.waitForExistence(timeout: 30), "What's New did not open")
        for note in notes {
            for item in items(note) where note.build > lastSeen {
                XCTAssertTrue(text(item.detail, in: app).exists, "Missing: \(note.build) \(item.title)")
            }
        }
        XCTAssertEqual(hidden.count, 0, "What's New shows another platform's items")
        attachScreenshot(of: app, named: "whats-new-\(platform)")
        done.tap()

        // An iPad in portrait opens on the chat area, with the agent list behind Show Sidebar.
        let sidebar = app.buttons["Show Sidebar"]
        if !app.buttons["Settings"].waitForExistence(timeout: 5), sidebar.exists { sidebar.tap() }
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 10))
        app.buttons["Settings"].tap()
        let compatibility = try XCTUnwrap(items(current).first { $0.title == "Compatibility" })
        let releaseNotes = app.buttons["Release Notes"]
        scroll(app, to: releaseNotes)
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", compatibility.detail)).firstMatch.exists)
        releaseNotes.tap()
        XCTAssertTrue(app.navigationBars["Release Notes"].waitForExistence(timeout: 10))
        for (index, note) in notes.enumerated() {
            scroll(app, to: text("\(note.version) (\(note.build)) · \(note.date)", in: app))
            if index % 3 == 0 { attachScreenshot(of: app, named: "release-notes-\(platform)-\(note.build)") }
            for item in items(note) { scroll(app, to: text(item.detail, in: app)) }
            XCTAssertEqual(hidden.count, 0, "Release Notes shows another platform's items near \(note.build)")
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
