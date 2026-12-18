import XCTest

/// After an update, What's New and Settings show the current note's items for this device and the
/// common ones, and none of the items for other platforms.
@MainActor
final class ReleaseNotesUITests: XCTestCase {
    private struct Note: Decodable {
        struct Item: Decodable {
            let title: String
            let detail: String
            let platforms: [String]?
        }
        let build: Int
        let items: [Item]
    }

    private var platform: String {
#if os(visionOS)
        "vision"
#else
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
#endif
    }

    func testNotesShowOnlyThisPlatformsItems() throws {
        continueAfterFailure = false
        let source = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../TightbeamTuner/CurrentBuildReleaseNote.json")
        let note = try JSONDecoder().decode(Note.self, from: Data(contentsOf: source))
        let shown = note.items.filter { $0.platforms?.contains(platform) ?? true }
        let hidden = note.items.filter { !($0.platforms?.contains(platform) ?? true) }

        let app = XCUIApplication()
        app.launchArguments += UITestChat.seededDefaults()
        // Updated from the build before this note's.
        app.launchArguments += ["-releaseNotesLastSeenBuild", String(note.build - 1)]
        app.launchEnvironment["TUNER_UITEST_BUILD"] = String(note.build)
        app.launch()
        defer { app.terminate() }

        let done = app.buttons["Continue"]
        XCTAssertTrue(done.waitForExistence(timeout: 30), "What's New did not open")
        for item in shown { XCTAssertTrue(text(item.detail, in: app).exists, "Missing: \(item.title)") }
        for item in hidden { XCTAssertFalse(text(item.detail, in: app).exists, "Not for \(platform): \(item.title)") }
        attachScreenshot(of: app, named: "whats-new-\(platform)")
        done.tap()

        // An iPad in portrait opens on the chat area, with the agent list behind Show Sidebar.
        let sidebar = app.buttons["Show Sidebar"]
        if !app.buttons["Settings"].waitForExistence(timeout: 5), sidebar.exists { sidebar.tap() }
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 10))
        app.buttons["Settings"].tap()
        let compatibility = try XCTUnwrap(shown.first { $0.title == "Compatibility" })
        let releaseNotes = app.buttons["Release Notes"]
        scroll(app, to: releaseNotes)
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", compatibility.detail)).firstMatch.exists)
        releaseNotes.tap()
        XCTAssertTrue(app.navigationBars["Release Notes"].waitForExistence(timeout: 10))
        for item in shown {
            scroll(app, to: text(item.detail, in: app))
            for other in hidden {
                XCTAssertFalse(text(other.detail, in: app).exists, "Not for \(platform): \(other.title)")
            }
        }
        attachScreenshot(of: app, named: "release-notes-\(platform)")
    }

    /// Details are longer than the 128 characters an element subscript accepts.
    private func text(_ label: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private func scroll(_ app: XCUIApplication, to element: XCUIElement) {
        for _ in 0..<12 where !(element.exists && element.isHittable) { app.swipeUp() }
        XCTAssertTrue(element.exists, "Not found: \(element)")
    }

    private func attachScreenshot(of app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
