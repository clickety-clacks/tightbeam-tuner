import XCTest

/// The zoom scales whole chat pages, text included, in every chat, or the selected web page alone.
/// The keys that change it (Command-plus, Command-minus, Command-0) cannot be sent here: the visionOS
/// simulator drops the Command key. So the zoom is set as saved defaults, as the keys save it, and
/// read when the windows open, or the app asks this runner's server what to do as if keys had been
/// pressed (`UITestZoomKeys`). Every page tells the server how wide it finds its window, which
/// shrinks as the page is zoomed, also in the Immersive Space, whose panels UI tests cannot see, and
/// how far its content runs past the window's side.
@MainActor
final class VisionChatZoomUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!

    private static let secondAgent = "Zoom Test Agent"

    /// What the app is to do next, and what each page last reported, by its name: the width of its
    /// window, how much wider its content is, and what has been typed in its field.
    private final class Pages: @unchecked Sendable {
        private let lock = NSLock()
        private var commands: [String] = []
        private var widths: [String: Double] = [:]
        private var overflows: [String: Double] = [:]
        private var typed: [String: String] = [:]

        func send(_ command: String) { lock.withLock { commands.append(command) } }
        func next() -> String { lock.withLock { commands.isEmpty ? "" : commands.removeFirst() } }
        func note(_ name: String, width: Double, overflow: Double, typed text: String) {
            lock.withLock { widths[name] = width; overflows[name] = overflow; typed[name] = text }
        }
        func overflow(_ name: String) -> Double? { lock.withLock { overflows[name] } }
        var allWidths: [String: Double] { lock.withLock { widths } }
        func text(_ name: String) -> String { lock.withLock { typed[name] ?? "" } }
    }

    private let pages = Pages()

    /// Reports the page's state whenever it changes.
    private static let reporter = """
        <script>(() => {
          const name = new URLSearchParams(location.search).get('session') || location.pathname.slice(1);
          let last = '';
          setInterval(() => {
            const now = new URLSearchParams({
              name, width: innerWidth, overflow: document.documentElement.scrollWidth - document.documentElement.clientWidth,
              typed: document.querySelector('input')?.value ?? ''
            }).toString();
            if (now !== last && innerWidth > 0) fetch('/page-state?' + (last = now));
          }, 100);
        })()</script>
        """

    private static func webPage(_ title: String) -> String {
        """
        <!doctype html><html><head><title>\(title)</title>\(UITestChat.style)</head><body>
        <h1>\(title) heading</h1><input aria-label="Page field"><p>\(String(repeating: "Words to read at any size. ", count: 12))</p>\(reporter)</body></html>
        """
    }

    override func setUp() async throws {
        continueAfterFailure = false
        server = try await PageServer.start(
            pages: ["/chat": UITestChat.page + Self.reporter, "/first": Self.webPage("First page"), "/second": Self.webPage("Second page")],
            routes: [
                "/keys": { [pages] _ in PageServer.Response(body: pages.next()) },
                "/page-state": { [pages] request in
                    if let name = request.query["name"], let width = request.query["width"].flatMap(Double.init) {
                        pages.note(name, width: width, overflow: request.query["overflow"].flatMap(Double.init) ?? 0, typed: request.query["typed"] ?? "")
                    }
                    return PageServer.Response(body: "")
                },
            ]
        )
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testSavedZoomScalesTextAndLayoutInEveryChat() throws {
        let normal = try chatFrames(zoom: "1")
        app.terminate()
        let zoomed = try chatFrames(zoom: "1.5")
        for (before, after) in zip(normal, zoomed) {
            XCTAssertEqual(after.height / before.height, 1.5, accuracy: 0.08, "Text: \(before) -> \(after)")
            XCTAssertEqual(after.width / before.width, 1.5, accuracy: 0.08, "Text: \(before) -> \(after)")
            XCTAssertEqual(after.minY / before.minY, 1.5, accuracy: 0.08, "Layout: \(before) -> \(after)")
        }
    }

    /// In the Immersive Space with two chats and two web pages: the keys zoom the page used last and
    /// nothing else, or both chats and no page once a chat was used last. A window brought forward by
    /// its off-screen indicator counts as used, and so does a page whose own field is typed in.
    func testTheKeysZoomOnlyTheSelectedPageInImmersive() throws {
        let first = "first", second = "second", chats = ["s_uitest", "s_uitest2"]
        launchForKeys(environment: [
            "TUNER_UITEST_FLOAT_ALL_CHATS": "1",
            "TUNER_UITEST_FLOAT_PAGES": ["/first", "/second"].map { server.url($0).absoluteString }.joined(separator: " "),
        ])
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 20))
        immersive.tap()
        XCTAssertTrue(waitFor(timeout: 60) { self.pages.allWidths.count == 4 }, "Reported: \(pages.allWidths)")
        sleep(3)
        let start = pages.allWidths

        try press(["tap page0", "in", "in", "in", "in"], zooms: [first: 1.2], from: start)
        try press(["use page1", "out", "out"], zooms: [first: 1.2, second: 0.9], from: start)
        try press(["tap " + chats[0], "in", "in"], zooms: [first: 1.2, second: 0.9, chats[0]: 1.1, chats[1]: 1.1], from: start)

        // The first page's field takes the keyboard and a real key is typed in it.
        pages.send("focus page0")
        sleep(1)
        XCTAssertTrue(waitFor { app.typeKey(XCUIKeyboardKey(rawValue: "z"), modifierFlags: []); return !pages.text(first).isEmpty }, "Typing did not reach the page")
        for page in [first, second] + chats { XCTAssertEqual(pages.overflow(page), 0, "\(page) runs past its window's side") }
        try press(["in"], zooms: [first: 1.25, second: 0.9, chats[0]: 1.1, chats[1]: 1.1], from: start)
        try press(["actual"], zooms: [second: 0.9, chats[0]: 1.1, chats[1]: 1.1], from: start)
        // Leaves the chats at their usual size, which is kept, for other tests.
        try press(["use " + chats[0], "actual"], zooms: [second: 0.9], from: start)
    }

    /// Outside it the page on the right is the selected window, also while its field has the
    /// keyboard, and with a chat there the keys zoom the chats.
    func testTheKeysZoomThePageOnTheRightOutsideImmersive() throws {
        launchForKeys()
        let field = app.searchFields["Search agents or URL"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(waitFor { self.pages.allWidths.count == 1 })
        sleep(1)
        try press(["in", "in"], zooms: ["s_uitest": 1.1], from: pages.allWidths)
        let chatWidth = pages.allWidths["s_uitest"]
        XCTAssertEqual(pages.overflow("s_uitest"), 0, "The zoomed chat runs past the window's side")

        field.tap()
        field.typeText(server.url("/first").absoluteString + "\n")
        let input = app.textFields["Page field"]
        XCTAssertTrue(input.waitForExistence(timeout: 20))
        sleep(1)
        let start = try XCTUnwrap(pages.allWidths["first"])
        let heading = app.staticTexts["First page heading"]
        let height = heading.frame.height
        input.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        app.typeText("typed")
        XCTAssertTrue(waitFor { self.pages.text("first") == "typed" }, "Got \(pages.text("first"))")
        try press(["in", "in", "in", "in"], zooms: ["first": 1.2], from: ["first": start])
        XCTAssertEqual(heading.frame.height / height, 1.2, accuracy: 0.08)
        XCTAssertEqual(pages.overflow("first"), 0, "The zoomed page runs past the window's side")
        XCTAssertEqual(pages.allWidths["s_uitest"], chatWidth)

        // The chats kept the size they had, whatever the page did.
        row.tap()
        XCTAssertTrue(app.staticTexts[UITestChat.replyText].waitForExistence(timeout: 20))
        sleep(2)
        let width = try XCTUnwrap(chatWidth)
        XCTAssertEqual(try XCTUnwrap(pages.allWidths["s_uitest"]), width, accuracy: 2)
        // Leaves the chats at their usual size, which is kept, for other tests.
        try press(["actual"], zooms: ["s_uitest": 1 / 1.1], from: ["s_uitest": width])
    }

    private func launchForKeys(environment: [String: String] = [:]) {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_ZOOM_KEYS"] = server.url("/keys").absoluteString
        app.launchEnvironment.merge(environment) { $1 }
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: [Self.secondAgent])
        app.launchArguments += ["-immersiveChatLayout.v1", "{}", "-immersiveBrowserLayout.v1", "{}"]
        app.launch()
    }

    /// Does `commands`, after which each page's zoom since `start` is what `zooms` says, and 1 for
    /// the pages it leaves out, and stays so.
    private func press(_ commands: [String], zooms: [String: Double], from start: [String: Double]) throws {
        commands.forEach(pages.send)
        func wrong() -> [String] {
            let now = pages.allWidths
            return start.compactMap { name, width in
                let zoom = width / (now[name] ?? 0), expected = zooms[name] ?? 1
                return abs(zoom - expected) < 0.02 ? nil : "\(name) is at \(zoom), not \(expected)"
            }
        }
        _ = waitFor { wrong().isEmpty }
        sleep(1)
        XCTAssertEqual(wrong(), [], "After \(commands)")
        print("After \(commands): " + start.keys.sorted().map { "\($0) \(String(format: "%.2f", start[$0]! / (pages.allWidths[$0] ?? 0)))" }.joined(separator: ", "))
    }

    /// The reply's frame on the page in each of two agents' chats, chosen one after the other in the list.
    private func chatFrames(zoom: String) throws -> [CGRect] {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: [Self.secondAgent])
        app.launchArguments += ["-chatPageZoom", zoom]
        app.launch()
        return try [UITestChat.agentName, Self.secondAgent].map { name in
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 20))
            row.tap()
            let reply = app.staticTexts[UITestChat.replyText]
            XCTAssertTrue(waitFor { reply.exists }, "Expected \(name)'s chat")
            sleep(2)
            let page = app.webViews.firstMatch.frame.origin
            return reply.frame.offsetBy(dx: -page.x, dy: -page.y)
        }
    }

    private func waitFor(timeout: TimeInterval = 15, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }
}
