import XCTest

/// Typing in the Immersive Space on every visit, however the last one ended and whatever had the
/// keyboard outside: in a chat, in a web page and in the search field, left with the button, by
/// typing, and with the Digital Crown, each while a field still has the keyboard.
@MainActor
final class VisionImmersiveTypingUITests: ImmersiveControlsTestCase {
    /// Typed in the search field, this leaves Immersive.
    private static let word = "leave"
    private static let message = "Message"
    private static let search = "Search agents or URL"
    private static let page = "Page field"

    private enum Exit { case button, typing, crown }

    /// The field typed in on each visit, the one that has the keyboard outside before it, and how
    /// the visit ends.
    private static let visits: [(field: String, outside: String?, exit: Exit)] = [
        (message, nil, .button),
        (message, message, .button),
        (search, search, .button),
        (search, nil, .crown),
        (message, search, .crown),
        (page, page, .button),
        (page, nil, .typing),
        (search, page, .typing),
        (page, search, .crown),
        (message, nil, .button),
        (search, nil, .typing),
    ]

    /// What the web page's field holds, and what `UITestZoomKeys` is to do next.
    private final class WebPage: @unchecked Sendable {
        private let lock = NSLock()
        private var held = "", commands: [String] = []

        var text: String { lock.withLock { held } }
        func note(_ text: String) { lock.withLock { held = text } }
        func send(_ command: String) { lock.withLock { commands.append(command) } }
        func next() -> String { lock.withLock { commands.isEmpty ? "" : commands.removeFirst() } }
    }

    private let webPage = WebPage()
    private var server: PageServer!

    override func setUp() async throws {
        continueAfterFailure = false
        let controls = controls, webPage = webPage
        server = try await PageServer.start(pages: [
            "/chat": UITestChat.page,
            "/page": """
                <!doctype html><html><head><title>Page</title>\(UITestChat.style)</head><body>
                <h1>Page</h1><input aria-label="\(Self.page)"><script>
                let last = '';
                setInterval(() => {
                  const now = document.querySelector('input').value;
                  if (now !== last) fetch('/typed?text=' + encodeURIComponent(last = now));
                }, 100);
                </script></body></html>
                """,
        ], routes: [
            "/controls": { PageServer.Response(body: controls.answer($0.query["state"] ?? "")) },
            "/keys": { _ in PageServer.Response(body: webPage.next()) },
            "/typed": { webPage.note($0.query["text"] ?? ""); return PageServer.Response(body: "") },
        ])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_IMMERSIVE_TYPING"] = Self.word
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchEnvironment["TUNER_UITEST_ZOOM_KEYS"] = server.url("/keys").absoluteString
        app.launchArguments += UITestChat.seededDefaults()
        app.launchArguments += ["-immersiveChatLayout.v1", "{}", "-immersiveBrowserLayout.v1", "{}"]
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testTypingArrivesOnEveryVisitToImmersive() throws {
        app.launch()
        // The chat and the page join the space on the first visits that need them.
        for (index, visit) in Self.visits.enumerated() {
            let name = "Visit \(index + 1), typing in \(visit.field)"
            let immersive = app.buttons["Immersive"]
            XCTAssertTrue(immersive.waitForExistence(timeout: 30), "\(name): the window did not come back")
            try showOnTheRight(visit.field == Self.page || visit.outside == Self.page ? Self.page : Self.message)
            if let field = visit.outside { typeOutside(in: field) }
            XCTAssertEqual(app.buttons.matching(identifier: "Immersive").count, 1, "\(name): a second window opened")

            // A second tap while Immersive is opening must not leave the window open.
            if (index + 1).isMultiple(of: 3) { immersive.doubleTap() } else { immersive.tap() }
            // Everything outside closes for the visit. The system can bring a window back a moment
            // later, which Tuner closes again: one left open takes the keyboard.
            XCTAssertTrue(immersive.waitForNonExistence(timeout: 20), "\(name): the window did not close")
            wait("Immersive to open") { !$0.windowsOpen.isEmpty }
            sleep(3)
            XCTAssertFalse(immersive.exists, "\(name): the window is open in Immersive")

            // Unlike anything typed before, and typed into whatever the field already holds.
            let typed = String(repeating: String(index % 10), count: 3)
            let held = text(in: visit.field)
            try choose(visit.field, isFirst: index == 0)
            type(typed)
            XCTAssertTrue(waitFor { self.text(in: visit.field).count == held.count + typed.count },
                          "\(name): typed \(typed) into \(held), got \(text(in: visit.field))")
            print("\(name), after \(index == 0 ? "launch" : "\(Self.visits[index - 1].exit)"): \(held) -> \(text(in: visit.field))")

            try leave(by: visit.exit)
            controls.startOver()
        }
        XCTAssertTrue(app.buttons["Immersive"].waitForExistence(timeout: 30), "Last visit: typing did not arrive")
    }

    /// Closing a window in the Immersive Space while its field has the keyboard leaves it to others.
    func testTypingArrivesAfterClosingTheWindowThatHadTheKeyboard() throws {
        app.launch()
        try showOnTheRight(Self.message)
        app.buttons["Immersive"].tap()
        wait("Immersive to open") { !$0.windowsOpen.isEmpty }
        sleep(3)
        try choose(Self.message, isFirst: true)
        type("1")
        wait("typing to reach the chat") { $0.fields[Self.message] == "1" }
        try press("Close Chat")
        wait("the chat to close") { $0.windowsOpen.isEmpty }
        try choose(Self.search)
        type("23")
        wait("typing to reach the search field") { $0.fields[Self.search] == "23" }
    }

    /// Puts the chat or the web page on the right of the window outside.
    private func showOnTheRight(_ field: String) throws {
        if field == Self.page {
            guard !app.textFields[Self.page].exists else { return }
            let address = app.searchFields[Self.search]
            address.tap()
            address.typeText(server.url("/page").absoluteString + "\n")
            XCTAssertTrue(app.textFields[Self.page].waitForExistence(timeout: 20))
        } else {
            let agent = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch
            XCTAssertTrue(agent.waitForExistence(timeout: 30))
            agent.tap()
            XCTAssertTrue(app.textViews[Self.message].waitForExistence(timeout: 20))
        }
    }

    private func typeOutside(in field: String) {
        let element = switch field {
        case Self.search: app.searchFields[field]
        case Self.page: app.textFields[field]
        default: app.textViews[field]
        }
        // A page's field is not always where its frame says until it has been drawn.
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        app.typeText("o")
    }

    private func text(in field: String) -> String {
        field == Self.page ? webPage.text : controls.report?.fields[field] ?? ""
    }

    /// Puts the keyboard in a field in the Immersive Space.
    private func choose(_ field: String, isFirst: Bool = false) throws {
        if field == Self.page {
            webPage.send("focus page0")
            sleep(1)
        } else {
            try typeIn(field, "", ifFirst: isFirst)
        }
    }

    private func leave(by exit: Exit) throws {
        switch exit {
        case .button:
            try press("Menu")
            wait("the menu") { $0.buttons.contains("Exit Immersive") }
            // Nothing is left in Immersive to say it was done; the window coming back does.
            _ = controls.next(press: "Exit Immersive")
        case .typing:
            try typeIn(Self.search, "")
            for _ in text(in: Self.search) { app.typeKey(.delete, modifierFlags: []) }
            type(Self.word + "\n")
        case .crown:
            XCUIDevice.shared.press(.home)
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10), "The Digital Crown did not leave")
            app.activate()
        }
    }

    private func waitFor(_ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(10)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }
}
