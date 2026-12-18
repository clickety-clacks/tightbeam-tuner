import Network
import XCTest

/// Drives the Vision Pro app end to end: web addresses typed in the agent search open browser
/// windows, and text copies and pastes in chat and browser windows. Pages come from a small HTTP
/// server in this runner, so nothing leaves the machine.
@MainActor
final class VisionBrowserAndPasteUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!

    private static let agentName = "Copy Test Agent"
    private static let replyText = "Copyable reply from the agent"
    private static let browserText = "Browser page for copying"

    override func setUp() async throws {
        continueAfterFailure = false
        server = try await PageServer.start(pages: [
            "/chat": Self.chatPage,
            "/page": Self.browserPage,
            "/next": Self.nextPage,
        ])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchArguments += Self.seededDefaults()
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    // MARK: - Browser windows from the search field

    func testTypedAddressOpensItsOwnBrowserWindowWithNavigation() throws {
        app.launch()
        let search = app.textFields["Search agents..."]
        XCTAssertTrue(search.waitForExistence(timeout: 20))

        // A word is still an agent search.
        search.tap()
        search.typeText("Copy")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", Self.agentName)).firstMatch
            .waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["OpenAddress"].exists)
        clear(search)

        // A bare domain opens over HTTPS.
        search.typeText("example.com/some/path")
        let open = app.buttons["OpenAddress"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertTrue(open.label.contains("https://example.com/some/path"), open.label)
        clear(search)

        // An explicit URL opens as typed, in a window with the page and its address.
        let pageURL = server.url("/page").absoluteString
        search.typeText(pageURL + "\n")
        XCTAssertTrue(app.staticTexts[Self.browserText].waitForExistence(timeout: 20))
        let address = app.textFields["BrowserAddress"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertEqual(address.value as? String, pageURL)
        attachScreenshot("browser-window")

        // Back, forward and reload.
        center(app.links["Next page"]).tap()
        XCTAssertTrue(app.staticTexts["Second page"].waitForExistence(timeout: 10))
        XCTAssertEqual(address.value as? String, server.url("/next").absoluteString)
        app.buttons["Back"].tap()
        XCTAssertTrue(app.staticTexts[Self.browserText].waitForExistence(timeout: 10))
        app.buttons["Forward"].tap()
        XCTAssertTrue(app.staticTexts["Second page"].waitForExistence(timeout: 10))
        app.buttons["Reload"].tap()
        XCTAssertTrue(app.staticTexts["Second page"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Open in Safari"].isEnabled)
    }

    func testEachTypedAddressOpensItsOwnWindow() throws {
        app.launch()
        let search = app.textFields["Search agents..."]
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        search.tap()
        let pageURL = server.url("/page").absoluteString
        search.typeText(pageURL + "\n")
        let addresses = app.textFields.matching(identifier: "BrowserAddress")
        XCTAssertTrue(waitFor(timeout: 20) { addresses.count == 1 })
        // The same address again is a second window, not the first one brought forward.
        focus(search)
        search.typeText(pageURL + "\n")
        XCTAssertTrue(waitFor(timeout: 20) { addresses.count == 2 })
        attachScreenshot("two-browser-windows")
    }

    func testAddressTypedInImmersiveHUDOpensUsableBrowserWindow() throws {
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 20))
        immersive.tap()
        XCTAssertTrue(app.buttons["Exit Immersive"].waitForExistence(timeout: 20))

        let search = app.textFields["Search agents..."]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText(server.url("/page").absoluteString + "\n")
        XCTAssertTrue(app.staticTexts[Self.browserText].waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["Exit Immersive"].exists, "The browser opens beside the space, not instead of it")

        // The window takes typing and paste while the space is open.
        let input = app.textFields["Page field"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        copy(app.staticTexts[Self.browserText])
        paste(into: input)
        XCTAssertTrue(waitFor { (input.value as? String)?.isEmpty == false && (input.value as? String) != "Page field" },
                      "Pasted text should land in the page's field")
        attachScreenshot("immersive-browser-window")
    }

    // MARK: - Copy and paste

    func testCopyFromBrowserPageAndPasteIntoItsField() throws {
        app.launch()
        let search = app.textFields["Search agents..."]
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        search.tap()
        search.typeText(server.url("/page").absoluteString + "\n")
        let text = app.staticTexts[Self.browserText]
        XCTAssertTrue(text.waitForExistence(timeout: 20))

        copy(text)
        let input = app.textFields["Page field"]
        paste(into: input)
        XCTAssertTrue(waitFor { (input.value as? String).map(Self.browserText.contains) == true
            && (input.value as? String) != "" },
                      "Got \(String(describing: input.value))")
    }

    func testCopyFromConversationAndPasteIntoMessageFieldWhileTyping() throws {
        let field = try openChat()
        // The message field has the keyboard, as it does after sending.
        focus(field)
        field.typeText("Quote")
        XCTAssertEqual(field.value as? String, "Quote")

        copy(app.staticTexts[Self.replyText])
        paste(into: field)
        // Holding in the field selects its word, which the pasted word replaces.
        XCTAssertTrue(waitFor { (field.value as? String).map { $0 != "Quote" && Self.replyText.contains($0) } == true },
                      "Got \(String(describing: field.value))")
        attachScreenshot("chat-paste")
    }

    func testCopyFromConversationAndPasteIntoEmptyMessageField() throws {
        let field = try openChat()
        copy(app.staticTexts[Self.replyText])
        paste(into: field)
        XCTAssertTrue(waitFor { (field.value as? String).map { !$0.isEmpty && Self.replyText.contains($0) } == true },
                      "Got \(String(describing: field.value))")
    }

    func testCopyAndPasteInImmersiveChatPanel() throws {
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 20))
        immersive.tap()
        XCTAssertTrue(app.buttons["Exit Immersive"].waitForExistence(timeout: 20))
        let search = app.textFields["Search agents..."]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("Copy\n")
        XCTAssertTrue(app.staticTexts[Self.replyText].waitForExistence(timeout: 20))
        let field = app.textViews["Message"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        focus(field)
        field.typeText("Quote: ")

        copy(app.staticTexts[Self.replyText])
        paste(into: field)
        XCTAssertTrue(waitFor { (field.value as? String)?.hasPrefix("Quote: ") == true
            && (field.value as? String).map { $0.count > "Quote: ".count } == true },
                      "Got \(String(describing: field.value))")
        attachScreenshot("immersive-chat-paste")
    }

    // MARK: - Helpers

    private func openChat() throws -> XCUIElement {
        app.launch()
        let search = app.textFields["Search agents..."]
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        search.tap()
        search.typeText("Copy\n")
        XCTAssertTrue(app.staticTexts[Self.replyText].waitForExistence(timeout: 20))
        let field = app.textViews["Message"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        return field
    }

    /// Selects a word of `element` with a long press and chooses Copy.
    private func copy(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        // Web text reports itself not hittable, so press at its first word.
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).press(forDuration: 1.5)
        let copy = app.menuItems["Copy"]
        if !copy.waitForExistence(timeout: 5) {
            attachScreenshot("no-copy-menu")
            XCTFail("No Copy command after selecting text")
            return
        }
        copy.tap()
    }

    private func paste(into element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        focus(element).press(forDuration: 1.5)
        let paste = app.menuItems["Paste"]
        if !paste.waitForExistence(timeout: 5) {
            attachScreenshot("no-paste-menu")
            XCTFail("No Paste command in the field")
            return
        }
        paste.tap()
    }

    /// Taps `field` until it has the keyboard and returns the point that worked. A window placed
    /// beside the agent list is turned toward the viewer, and the simulator's synthesized taps
    /// land up to a few lines above the element's reported frame there.
    @discardableResult
    private func focus(_ field: XCUIElement) -> XCUICoordinate {
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        for dy in [0.5, 2.0, 1.5, 2.5, 1.0, 3.0, 3.5, 0.0, -0.5] {
            let point = field.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: dy))
            point.tap()
            if waitFor(timeout: 2, { hasFocus(field) }) { return point }
        }
        XCTFail("Could not give \(field) the keyboard")
        return center(field)
    }

    private func hasFocus(_ element: XCUIElement) -> Bool {
        (element.value(forKey: "hasKeyboardFocus") as? Bool) == true
    }

    /// Web content reports itself not hittable on visionOS, so it is tapped by position.
    private func center(_ element: XCUIElement) -> XCUICoordinate {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    }

    private func clear(_ field: XCUIElement) {
        let value = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
    }

    private func waitFor(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// A complete connection and a cached roster with one agent, so the app opens straight to its
    /// agent list. The roster refresh itself fails, which leaves the cached agents in place.
    private static func seededDefaults() -> [String] {
        let connection: [String: Any] = [
            "chatServer": "https://chat.invalid",
            "gateway": "http://127.0.0.1:9",
            "sshHost": "127.0.0.1",
            "sshPort": 9,
            "sshUser": "tester",
            "sshHostKey": "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAXWEZVxTQJMZqTghRBFjxylNJgpZQtySyEepJnZcjsn uitest",
            "tightbeamPath": "tightbeam",
            "tightbeamUser": "tester",
        ]
        let roster: [String: Any] = [
            "schemaVersion": 1,
            "connection": connection,
            "agents": [["sessionKey": "s_uitest", "displayName": agentName, "state": "active", "archetype": "generic"]],
        ]
        func plistData(_ object: Any) -> String {
            let data = try! JSONSerialization.data(withJSONObject: object)
            return "<" + data.map { String(format: "%02x", $0) }.joined() + ">"
        }
        return [
            "-connection.v1", plistData(connection),
            "-rosterSnapshot.v1", plistData(roster),
            "-releaseNotesLastSeenBuild", "1000000",
            // Each test starts with empty message fields.
            "-composerDrafts", plistData([String: String]()),
        ]
    }

    // MARK: - Pages

    private static let style = """
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>body { font: 28px -apple-system; margin: 32px; } input { font: 24px -apple-system; width: 80%; }</style>
        """

    /// Stands in for Chat: one agent reply, and the host handshake that turns on Tuner's composer.
    private static let chatPage = """
        <!doctype html><html><head>\(style)
        <style>.bubble { -webkit-user-select: text; user-select: text; background: #eee; border-radius: 18px; padding: 16px; }</style>
        </head><body>
        <div class="bubble" role="article"><p>\(replyText)</p></div>
        <script>
        window.__TIGHTBEAM_CHAT_COMMAND__ = () => {};
        const host = window.__TIGHTBEAM_CHAT_HOST__;
        if (host) host.onEvent({
          event: 'ready', version: 1, lifetimeId: 'uitest',
          sessionKey: new URLSearchParams(location.search).get('session') || 's_uitest',
          agentDisplayName: '\(agentName)', capabilities: {}
        });
        </script></body></html>
        """

    private static let browserPage = """
        <!doctype html><html><head><title>Browser Test</title>\(style)</head><body>
        <p>\(browserText)</p>
        <p><input aria-label="Page field" placeholder="Page field"></p>
        <p><a href="/next">Next page</a></p>
        </body></html>
        """

    private static let nextPage = """
        <!doctype html><html><head><title>Second</title>\(style)</head><body><p>Second page</p></body></html>
        """
}

/// Serves fixed HTML pages on the loopback interface.
final class PageServer: @unchecked Sendable {
    private let listener: NWListener
    private let pages: [String: String]
    private let queue = DispatchQueue(label: "PageServer")
    private(set) var port: UInt16 = 0
    private var starting: CheckedContinuation<Void, Error>?

    private init(pages: [String: String]) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        self.pages = pages
    }

    static func start(pages: [String: String]) async throws -> PageServer {
        let server = try PageServer(pages: pages)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            // The handlers run one at a time on the server's queue.
            server.starting = continuation
            server.listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    server.port = server.listener.port?.rawValue ?? 0
                    server.starting?.resume()
                    server.starting = nil
                case .failed(let error):
                    server.starting?.resume(throwing: error)
                    server.starting = nil
                default: break
                }
            }
            server.listener.newConnectionHandler = { connection in server.serve(connection) }
            server.listener.start(queue: server.queue)
        }
        return server
    }

    func url(_ path: String) -> URL {
        URL(string: "http://127.0.0.1:\(port)\(path)")!
    }

    func stop() { listener.cancel() }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [pages] data, _, _, _ in
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let target = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let path = target.split(separator: "?").first.map(String.init) ?? target
            let body = pages[path]
            let payload = Data((body ?? "Not found").utf8)
            let head = "HTTP/1.1 \(body == nil ? "404 Not Found" : "200 OK")\r\n"
                + "Content-Type: text/html; charset=utf-8\r\nContent-Length: \(payload.count)\r\n"
                + "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + payload, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }
}
