import UniformTypeIdentifiers
import XCTest

/// Paste in the message field's + menu adds the copied photo with one tap, each time the menu opens.
@MainActor
final class ComposerPasteMenuUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!

    /// Chat taking photos; with `updating`, Chat also reports a new model label every 300 ms, as a
    /// working Chat updates the message field while the menu is open.
    private func launchChat(updating: Bool) async throws {
        var page = UITestChat.page.replacingOccurrences(of: "capabilities: {}", with: """
            capabilities: { attachments: { maxAttachments: 4, maxAttachmentBytes: 100000, maxTotalBytes: 400000 } }
            """)
        if updating {
            page = page.replacingOccurrences(of: "</script>", with: """
                host.onEvent({ event: 'connection', version: 1, lifetimeId: 'uitest', state: 'connected' });
                let model = 0;
                setInterval(() => {
                  model = 1 - model;
                  host.onEvent({ event: 'agent-model', version: 1, lifetimeId: 'uitest', sessionKey: 's_uitest',
                                 model: model ? 'Model One' : 'Model Two' });
                }, 300);
                </script>
                """)
        }
        server = try await PageServer.start(pages: ["/chat": page])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchArguments += UITestChat.seededDefaults()
        app.launch()
        let sidebar = app.buttons["Show Sidebar"]
        if sidebar.waitForExistence(timeout: 10) { sidebar.tap() }
        let agent = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch
        XCTAssertTrue(agent.waitForExistence(timeout: 20))
        agent.tap()
        XCTAssertTrue(app.staticTexts[UITestChat.replyText].waitForExistence(timeout: 20))
        // A draft can outlive the app; start without photos.
        removePastedPhotos()
    }

    private func removePastedPhotos() {
        while pasted.count > 0 { pasted.firstMatch.tap() }
    }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        // The photos would stay in the agent's draft for the tests after these.
        if let app, app.state == .runningForeground { removePastedPhotos() }
        app?.terminate()
        server?.stop()
    }

    /// Copies a photo as another app does.
    private func copyPhoto(_ color: UIColor) {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        UIPasteboard.general.setData(image.pngData()!, forPasteboardType: UTType.png.identifier)
    }

    private var pasted: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove pasted-image'"))
    }

    /// Opens the + menu, taps its Paste once, and checks that the photo joined the draft.
    private func pasteWithOneTap(_ step: String) {
        let before = pasted.count
        let add = app.buttons["Add attachment"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let paste = app.buttons["Paste"].firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5), "\(step): the menu has no Paste")
        XCTAssertTrue(paste.isEnabled, "\(step): Paste is unavailable")
        paste.tap()
        let added = expectation(for: NSPredicate(format: "count == %d", before + 1), evaluatedWith: pasted)
        let result = XCTWaiter.wait(for: [added], timeout: 10)
        XCTAssertFalse(app.staticTexts["Could not add a photo"].exists, "\(step): the photo could not be read")
        XCTAssertEqual(result, .completed, "\(step): one tap on Paste did not add the photo")
        XCTAssertFalse(app.buttons["Paste"].exists, "\(step): the menu stayed open")
    }

    private func keepScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testOneTapPastesEachTimeTheMenuOpens() async throws {
        copyPhoto(.systemRed)
        try await launchChat(updating: false)
        pasteWithOneTap("first opening")
        pasteWithOneTap("second opening")
        // Copy something new elsewhere and come back.
        XCUIDevice.shared.press(.home)
        copyPhoto(.systemBlue)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        pasteWithOneTap("opening after copying in another app")
        XCTAssertEqual(pasted.count, 3)
        keepScreenshot("three-photos-pasted")
    }

    /// Before, each update drew the open menu again, and iOS refused a Paste tap made while it faded in.
    func testOneTapPastesWhileChatUpdatesTheMessageField() async throws {
        copyPhoto(.systemGreen)
        try await launchChat(updating: true)
        pasteWithOneTap("first opening")
        pasteWithOneTap("second opening")
        pasteWithOneTap("third opening")
        XCTAssertEqual(pasted.count, 3)
        keepScreenshot("pasted-while-chat-updates")
    }
}
