import UIKit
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
    /// the visit ends. Leaving by typing needs an empty search field: the Delete key this test
    /// can press does not empty one.
    private static let visits: [(field: String, outside: String?, exit: Exit)] = [
        (message, nil, .button),
        (message, message, .button),
        (search, search, .button),
        (search, nil, .crown),
        (message, search, .crown),
        (page, page, .button),
        (page, nil, .typing),
        (search, page, .button),
        (page, search, .crown),
        (message, nil, .typing),
        (search, nil, .button),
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

    func testOptInKeyboardTraceCopiesSceneAndFocusWithoutDraftText() throws {
        // The trace is in Settings → General. Settings opens on the tab used last, which an earlier
        // test on this simulator may have left elsewhere.
        app.launchArguments += ["-settingsTab", "general"]
        app.launch()
        try showOnTheRight(Self.message)

        let settings = app.buttons["Settings"]
        let start = app.buttons["Start Keyboard Trace"]
        let stop = app.buttons["Stop and Copy Keyboard Trace"]
        settings.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertFalse(stop.exists)
        start.tap()
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()

        let message = app.textViews[Self.message]
        let draft = "Private draft sample"
        message.focus()
        typeFirst("P", "ordinary message") { (message.value as? String)?.hasPrefix("P") == true }
        type(String(draft.dropFirst()))
        XCTAssertEqual(message.value as? String, draft)

        let immersive = app.buttons["Immersive"]
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20))
        wait("Immersive chat") { !$0.windowsOpen.isEmpty }
        try typeIn(Self.message, "")
        try typeIn(Self.search, "")
        try leave(by: .button)
        XCTAssertTrue(immersive.waitForExistence(timeout: 30))

        settings.tap()
        XCTAssertTrue(stop.waitForExistence(timeout: 10))
        stop.tap()
        XCTAssertTrue(app.staticTexts["Keyboard trace copied to clipboard"].exists)
        XCTAssertTrue(start.exists)
        app.buttons["Cancel"].tap()

        // The visionOS simulator drops the Command key, so Command-V cannot paste the trace into a
        // field here. This runner shares the simulator's pasteboard with the app: read the copy there.
        XCTAssertTrue(waitFor { UIPasteboard.general.string?.contains("Tuner keyboard trace v1") == true })
        let pasted = try XCTUnwrap(UIPasteboard.general.string)
        let traceStart = try XCTUnwrap(pasted.range(of: "Tuner keyboard trace v1")).lowerBound
        let trace = String(pasted[traceStart...])
        XCTAssertTrue(trace.contains("editing.begin hardware="))
        XCTAssertTrue(trace.contains("message first=true scene=window#"))
        XCTAssertTrue(trace.contains("message first=true scene=immersive#"))
        XCTAssertTrue(trace.contains("search first=true scene=immersive#"))
        XCTAssertTrue(trace.contains("letGo reason=enterImmersive"))
        XCTAssertTrue(trace.contains("letGo reason=sceneDisconnected"))
        XCTAssertTrue(trace.contains("letGo reason=leaveImmersive"))
        XCTAssertTrue(trace.contains("letGo.endEditing"))
        XCTAssertTrue(trace.contains("guideHeight="))
        XCTAssertTrue(trace.contains("trace.stop"))
        for privateValue in [draft, UITestChat.agentName, "s_uitest", "chat.invalid"] {
            XCTAssertFalse(trace.contains(privateValue))
        }
        let evidence = XCTAttachment(string: trace)
        evidence.name = "keyboard-trace"
        evidence.lifetime = .keepAlways
        add(evidence)
    }

    func testTypingArrivesOnEveryVisitToImmersive() throws {
        app.launch()
        // The chat and the page join the space on the first visits that need them.
        for (index, visit) in Self.visits.enumerated() {
            let name = "Visit \(index + 1), typing in \(visit.field)"
            let immersive = app.buttons["Immersive"]
            XCTAssertTrue(immersive.waitForExistence(timeout: 30), "\(name): the window did not come back")
            controls.startOver()
            try showOnTheRight(visit.field == Self.page || visit.outside == Self.page ? Self.page : Self.message)
            if let field = visit.outside { typeOutside(in: field, name) }
            XCTAssertEqual(app.buttons.matching(identifier: "Immersive").count, 1, "\(name): a second window opened")

            // A second tap while Immersive is opening must not leave the window open.
            if (index + 1).isMultiple(of: 3) { immersive.doubleTap() } else { immersive.tap() }
            // Everything outside closes for the visit. The system can bring a window back a moment
            // later, which Tuner closes again: one left open takes the keyboard.
            XCTAssertTrue(immersive.waitForNonExistence(timeout: 20), "\(name): the window did not close")
            wait("Immersive to open") { !$0.windowsOpen.isEmpty }
            sleep(3)
            XCTAssertFalse(immersive.exists, "\(name): the window is open in Immersive")

            let held = text(in: visit.field)
            try choose(visit.field)
            typeFirst(String(index % 10), name) { text(in: visit.field).count > held.count }
            let started = text(in: visit.field)
            type(String(repeating: String(index % 10), count: 3))
            XCTAssertTrue(waitFor { self.text(in: visit.field).count == started.count + 3 },
                          "\(name): typed three keys into \(started), got \(text(in: visit.field))")
            print("\(name), after \(index == 0 ? "launch" : "\(Self.visits[index - 1].exit)"): \(held) -> \(text(in: visit.field))")

            try leave(by: visit.exit)
        }
        XCTAssertTrue(app.buttons["Immersive"].waitForExistence(timeout: 30), "Last visit: the window did not come back")
    }

    /// Closing a window in the Immersive Space while its field has the keyboard leaves it to others.
    func testTypingArrivesAfterClosingTheWindowThatHadTheKeyboard() throws {
        app.launch()
        try showOnTheRight(Self.message)
        app.buttons["Immersive"].tap()
        wait("Immersive to open") { !$0.windowsOpen.isEmpty }
        sleep(3)
        try choose(Self.message)
        typeFirst("1", "The chat") { !text(in: Self.message).isEmpty }
        try press("Close Chat")
        wait("the chat to close") { $0.windowsOpen.isEmpty }
        try choose(Self.search)
        typeFirst("2", "The search field, after the chat closed") { !text(in: Self.search).isEmpty }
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

    /// Chooses a field in the window outside and types in it.
    private func typeOutside(in field: String, _ name: String) {
        let element = switch field {
        case Self.search: app.searchFields[field]
        case Self.page: app.textFields[field]
        default: app.textViews[field]
        }
        func held() -> String { field == Self.page ? webPage.text : element.value as? String ?? "" }
        let before = held()
        switch field {
        case Self.search: element.tap()
        // XCTest cannot tell that a page's field can be tapped.
        case Self.page: element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        default: element.focus()
        }
        typeFirst("o", "\(name): \(field) outside") { held() != before }
    }

    private func text(in field: String) -> String {
        field == Self.page ? webPage.text : controls.report?.fields[field] ?? ""
    }

    /// Puts the keyboard in a field in the Immersive Space.
    private func choose(_ field: String) throws {
        if field == Self.page {
            webPage.send("focus page0")
            sleep(1)
        } else {
            try typeIn(field, "")
        }
    }

    private func leave(by exit: Exit) throws {
        switch exit {
        case .button:
            try openAgentBarMenu()
            wait("the menu") { $0.buttons.contains("Exit Immersive") }
            // Nothing is left in Immersive to say it was done; the window coming back does.
            _ = controls.next(press: "Exit Immersive")
        case .typing:
            try typeIn(Self.search, "")
            typeFirst(String(Self.word.prefix(1)), "Leaving by typing") { !text(in: Self.search).isEmpty }
            type(Self.word.dropFirst() + "\n")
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
