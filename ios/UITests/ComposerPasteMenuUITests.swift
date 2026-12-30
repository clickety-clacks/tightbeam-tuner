import UniformTypeIdentifiers
import XCTest

/// Paste in the message field's + menu adds the copied photo with one tap, each time the menu opens,
/// and pasting a photo straight into the message field adds it the same way while text still pastes as text.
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

    /// The + menu's Paste. While the message field has the keyboard, iPad's shortcut bar above the
    /// keyboard has a Paste button too; that one pastes through the field rather than the menu, so it
    /// is left out.
    private var menuPaste: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == 'Paste' AND identifier != %@",
                                         "assistantPaste:forEvent:")).firstMatch
    }

    /// Opens the + menu, taps its Paste once, and checks that the photo joined the draft.
    private func pasteWithOneTap(_ step: String) {
        let before = pasted.count
        let add = app.buttons["Add attachment"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let paste = menuPaste
        XCTAssertTrue(paste.waitForExistence(timeout: 5), "\(step): the menu has no Paste")
        XCTAssertTrue(paste.isEnabled, "\(step): Paste is unavailable")
        paste.tap()
        let added = expectation(for: NSPredicate(format: "count == %d", before + 1), evaluatedWith: pasted)
        let result = XCTWaiter.wait(for: [added], timeout: 10)
        XCTAssertFalse(app.staticTexts["Could not add a photo"].exists, "\(step): the photo could not be read")
        XCTAssertEqual(result, .completed, "\(step): one tap on Paste did not add the photo")
        XCTAssertFalse(menuPaste.exists, "\(step): the menu stayed open")
        XCTAssertFalse(app.buttons["Photo Library"].exists, "\(step): the menu stayed open")
        XCTAssertFalse(app.buttons["Files"].exists, "\(step): the menu stayed open")
    }

    private var field: XCUIElement { app.textViews["Message"] }

    /// Pastes into the message field with its own Paste command, as a person does by tapping the field.
    private func pasteFromFieldMenu(_ step: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 10), "\(step): no message field")
        let paste = app.menuItems["Paste"]
        // A tap in the focused field shows its edit menu; a hold does too when the caret is not under the tap.
        field.tap()
        if !paste.waitForExistence(timeout: 2) { field.tap() }
        if !paste.waitForExistence(timeout: 2) { field.press(forDuration: 1.2) }
        if !paste.waitForExistence(timeout: 5) {
            keepScreenshot("\(step)-no-paste-command")
            XCTFail("\(step): the message field offers no Paste")
            return
        }
        paste.tap()
    }

    private func waitForPhotos(_ count: Int, _ step: String) {
        let added = expectation(for: NSPredicate(format: "count == %d", count), evaluatedWith: pasted)
        let result = XCTWaiter.wait(for: [added], timeout: 10)
        XCTAssertFalse(app.staticTexts["Could not add a photo"].exists, "\(step): the photo could not be read")
        XCTAssertEqual(result, .completed, "\(step): the draft has \(pasted.count) photos, not \(count)")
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

    /// The photo pastes straight into the message field, from its Paste command and with Command-V,
    /// and joins the draft as one from the + menu's Paste does. Copied text, including text that carries
    /// a picture of itself, still pastes as text.
    func testPhotoPastesStraightIntoTheMessageFieldAndTextStillPastesAsText() async throws {
        copyPhoto(.systemOrange)
        try await launchChat(updating: false)

        pasteFromFieldMenu("field Paste command")
        waitForPhotos(1, "field Paste command")
        XCTAssertEqual(field.value as? String ?? "", "", "the photo also went into the text")

        copyPhoto(.systemPurple)
        field.typeKey("v", modifierFlags: .command)
        waitForPhotos(2, "Command-V")

        // The + menu's Paste adds the same kind of photo beside them.
        pasteWithOneTap("+ menu after field pastes")
        XCTAssertEqual(pasted.count, 3)
        keepScreenshot("photos-pasted-into-field")

        // Some apps copy text with a picture of it in the same item; that pastes the text and no photo.
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        UIPasteboard.general.items = [[UTType.utf8PlainText.identifier: "Words with a picture",
                                       UTType.png.identifier: picture.pngData()!]]
        pasteFromFieldMenu("text with a picture Paste command")
        let withPicture = expectation(for: NSPredicate(format: "value == %@", "Words with a picture"), evaluatedWith: field)
        XCTAssertEqual(XCTWaiter.wait(for: [withPicture], timeout: 10), .completed,
                       "text with a picture pasted as \(String(describing: field.value))")
        XCTAssertEqual(pasted.count, 3, "pasting text with a picture added a photo")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Words with a picture".count))

        UIPasteboard.general.string = "Pasted words"
        pasteFromFieldMenu("text Paste command")
        let typed = expectation(for: NSPredicate(format: "value == %@", "Pasted words"), evaluatedWith: field)
        XCTAssertEqual(XCTWaiter.wait(for: [typed], timeout: 10), .completed,
                       "text pasted as \(String(describing: field.value))")
        XCTAssertEqual(pasted.count, 3, "pasting text added a photo")
        keepScreenshot("text-pasted-into-field")
        // The draft outlives the app; leave the field empty for the tests after this one.
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Pasted words".count))
    }
}
