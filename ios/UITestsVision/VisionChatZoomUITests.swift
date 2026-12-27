import XCTest

/// The zoom scales whole chat pages, text included, in every chat, or the selected web page alone.
/// The keys that change it (Command-plus, Command-minus, Command-0) cannot be sent here: the visionOS
/// simulator drops the Command key. So the zoom is set as saved defaults, as the keys save it, and
/// read when the windows open, or the app asks this runner's server what to do as if keys had been
/// pressed (`UITestZoomKeys`). Every page tells the server how wide it finds its window, which
/// shrinks as the page is zoomed, also in the Immersive Space, whose panels UI tests cannot see, how
/// far its content runs past the window's side, how much it keeps clear at the bottom, where Tuner's
/// message field covers a chat, and how large its text is, which a pinch changes. UI tests
/// cannot pinch on visionOS, so the chat's page sends itself a pinch's events.
@MainActor
final class VisionChatZoomUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!

    private static let secondAgent = "Zoom Test Agent"

    /// What the app and the chat pages are to do next, and what each page last reported, by its name:
    /// the width of its window, how much wider its content is, what it keeps clear at the bottom,
    /// what has been typed in its field, and how large its text is.
    private final class Pages: @unchecked Sendable {
        private let lock = NSLock()
        private var commands: [String] = []
        private var widths: [String: Double] = [:]
        private var overflows: [String: Double] = [:]
        private var clear: [String: Double] = [:]
        private var typed: [String: String] = [:]
        private var textSizes: [String: Double] = [:]
        private var pageIDs: [String: String] = [:]
        private var textAdjustments: [String: String] = [:]
        private var pinches: [String: String] = [:]
        private var savedZoom: [String: String] = [:]

        func send(_ command: String) { lock.withLock { commands.append(command) } }
        func next() -> String { lock.withLock { commands.isEmpty ? "" : commands.removeFirst() } }
        func note(_ name: String, id: String, width: Double, overflow: Double, clear bottom: Double, typed text: String, textSize: Double, textAdjustment: String) {
            lock.withLock {
                pageIDs[name] = id
                widths[name] = width; overflows[name] = overflow; clear[name] = bottom; typed[name] = text; textSizes[name] = textSize
                textAdjustments[name] = textAdjustment
            }
        }
        /// Forgets what the pages reported, so that only pages opened from here on count.
        func forget() {
            lock.withLock {
                widths = [:]; overflows = [:]; clear = [:]; typed = [:]; textSizes = [:]
                pageIDs = [:]; textAdjustments = [:]
            }
        }
        /// What the page keeps clear at the bottom, as a part of its window's width, which its zoom
        /// does not change.
        func clearShare(_ name: String) -> Double? { lock.withLock { clear[name].flatMap { bottom in widths[name].map { bottom / $0 } } } }
        func clear(_ name: String) -> Double { lock.withLock { clear[name] ?? -1 } }
        func overflow(_ name: String) -> Double? { lock.withLock { overflows[name] } }
        var allWidths: [String: Double] { lock.withLock { widths } }
        /// How large each page's text is, in points of its own, so its zoom does not count.
        var allTextSizes: [String: Double] { lock.withLock { textSizes } }
        func pinch(_ name: String, by scale: Double) {
            pinch(name, command: "\(scale)")
        }
        func pinch(_ name: String, command: String) {
            lock.withLock { if let id = pageIDs[name] { pinches[id] = command } }
        }
        func nextPinch(_ id: String) -> String { lock.withLock { pinches.removeValue(forKey: id) ?? "" } }
        var adjustments: [String: String] { lock.withLock { textAdjustments } }
        func text(_ name: String) -> String { lock.withLock { typed[name] ?? "" } }
        func noteSavedZoom(_ values: [String: String]) { lock.withLock { savedZoom = values } }
        var saved: [String: String] { lock.withLock { savedZoom } }
    }

    private let pages = Pages()

    /// Reports the page's state whenever it changes.
    private static let reporter = """
        <script>(() => {
          const query = new URLSearchParams(location.search);
          const name = (query.get('session') || location.pathname.slice(1)) + (query.get('testSpace') === 'shared' ? ':shared' : '');
          const id = window.__testPageID = Math.random().toString(36).slice(2);
          const bottom = document.body.appendChild(document.createElement('div'));
          bottom.style.cssText = 'position: fixed; visibility: hidden; height: env(safe-area-inset-bottom)';
          const text = document.body.appendChild(document.createElement('span'));
          text.style.cssText = 'position: fixed; top: 0; visibility: hidden; font-size: 100px; line-height: normal';
          text.textContent = 'M';
          let last = '';
          setInterval(() => {
            const now = new URLSearchParams({
              name, id, width: innerWidth, overflow: document.documentElement.scrollWidth - document.documentElement.clientWidth,
              clear: bottom.getBoundingClientRect().height, textSize: text.getBoundingClientRect().height,
              textAdjustment: document.documentElement.style.webkitTextSizeAdjust, typed: document.querySelector('input')?.value ?? ''
            }).toString();
            if (now !== last && innerWidth > 0) fetch('/page-state?' + (last = now));
          }, 100);
        })()</script>
        """

    /// Fills its window as Chat does, which is when a page is told what to keep clear.
    private static let chatPage = UITestChat.page
        .replacingOccurrences(of: "initial-scale=1", with: "initial-scale=1, viewport-fit=cover") + reporter + """
        <script>setInterval(async () => {
          const command = await (await fetch('/pinches?' + new URLSearchParams({ id: window.__testPageID }))).text();
          if (!command) return;
          const [first, value] = command.split(' ');
          const dispatch = (type, scale) => document.dispatchEvent(Object.assign(
            new Event('gesture' + type, { bubbles: true, cancelable: true }), { scale }));
          if (first === 'end') { dispatch('end', 1); return; }
          const scale = Number(value ?? first);
          dispatch('start', 1);
          dispatch('change', scale);
          if (first !== 'begin') dispatch('end', scale);
        }, 300)</script>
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
            pages: ["/chat": Self.chatPage, "/first": Self.webPage("First page"), "/second": Self.webPage("Second page")],
            routes: [
                "/keys": { [pages] _ in PageServer.Response(body: pages.next()) },
                "/saved-zoom": { [pages] request in
                    pages.noteSavedZoom(request.query)
                    return PageServer.Response(body: "")
                },
                "/pinches": { [pages] request in PageServer.Response(body: pages.nextPinch(request.query["id"] ?? "")) },
                "/page-state": { [pages] request in
                    if let name = request.query["name"], let width = request.query["width"].flatMap(Double.init) {
                        pages.note(name, id: request.query["id"] ?? "", width: width, overflow: request.query["overflow"].flatMap(Double.init) ?? 0,
                                   clear: request.query["clear"].flatMap(Double.init) ?? 0, typed: request.query["typed"] ?? "",
                                   textSize: request.query["textSize"].flatMap(Double.init) ?? 0, textAdjustment: request.query["textAdjustment"] ?? "")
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

    /// Chats opened at a zoom kept from before: after a launch, from the list, on entering the
    /// Immersive Space and on leaving it. Their text and layout have that size, and whatever the
    /// zoom they keep the same space clear for the message field, also once it has grown.
    func testSavedZoomScalesTextAndLayoutInEveryChat() throws {
        let normal = try openedChats(zoom: 1)
        XCTAssertGreaterThan(try XCTUnwrap(normal.clear["outside, first"]), 40)
        XCTAssertGreaterThan(try XCTUnwrap(normal.clear["outside, field grown"]), try XCTUnwrap(normal.clear["outside, second"]) + 10)
        for zoom in [1.05, 1.5, 2, 0.7] {
            app.terminate()
            let zoomed = try openedChats(zoom: zoom)
            XCTAssertEqual(zoomed.widths, normal.widths, "Text size must keep the same viewport")
            for (when, space) in normal.clear {
                XCTAssertEqual(try XCTUnwrap(zoomed.clear[when]), space, accuracy: 1.5, "Space for the message field at \(zoom), \(when)")
            }
            for (before, after) in zip(normal.frames, zoomed.frames) {
                XCTAssertEqual(after.height / before.height, zoom, accuracy: 0.08, "Text: \(before) -> \(after)")
                XCTAssertEqual(after.width / before.width, zoom, accuracy: 0.08, "Text: \(before) -> \(after)")
                XCTAssertEqual(after.minX, before.minX, accuracy: 2, "Left gutter: \(before) -> \(after)")
            }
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
        let start = pages.allWidths, text = pages.allTextSizes
        let clear = try XCTUnwrap(pages.clearShare(chats[0]))

        try press(["tap page0", "in", "in", "in", "in"], zooms: [first: 1.2], from: start)
        try press(["use page1", "out", "out"], zooms: [first: 1.2, second: 0.9], from: start)
        // The second chat is the one off to the side by now, so it has an indicator to tap.
        try press(["tap " + chats[1], "in", "in"], zooms: [first: 1.2, second: 0.9], from: start)

        checkTextSizes([chats[0]: 1.1, chats[1]: 1.1], from: text)
        for chat in chats { try assertClear(chat, clear) }

        // The first page's field takes the keyboard and a real key is typed in it.
        pages.send("focus page0")
        sleep(1)
        XCTAssertTrue(waitFor { app.typeKey(XCUIKeyboardKey(rawValue: "z"), modifierFlags: []); return !pages.text(first).isEmpty }, "Typing did not reach the page")
        for page in [first, second] + chats { XCTAssertEqual(pages.overflow(page), 0, "\(page) runs past its window's side") }
        try press(["in"], zooms: [first: 1.25, second: 0.9], from: start)
        try press(["actual"], zooms: [second: 0.9], from: start)
        checkTextSizes([chats[0]: 1.1, chats[1]: 1.1], from: text)
        try press(["use " + chats[0], "actual"], zooms: [second: 0.9], from: start)
        checkTextSizes([:], from: text)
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
        let clear = try XCTUnwrap(pages.clearShare("s_uitest"))
        let chatText = pages.allTextSizes
        try press(["in", "in"], zooms: [:], from: pages.allWidths)
        checkTextSizes(["s_uitest": 1.1], from: chatText)
        try assertClear("s_uitest", clear)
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
        try assertClear("s_uitest", clear)
        // Leaves the chats at their usual size, which is kept, for other tests.
        checkTextSizes(["s_uitest": 1.1], from: chatText)
        try press(["actual"], zooms: [:], from: ["s_uitest": width])
        checkTextSizes([:], from: chatText)
    }

    /// Quitting in the Immersive Space and opening again: each web page has the zoom it had, and the
    /// chats the zoom the keys set and the text size a pinch set.
    func testSizesInImmersiveComeBackAfterQuitting() throws {
        let first = "first", second = "second", chats = ["s_uitest", "s_uitest2"]
        let shared = chats[0] + ":shared"
        let spaces = ["TUNER_UITEST_ZOOM_SPACES": "1"]
        launchForKeys(environment: [
            "TUNER_UITEST_FLOAT_ALL_CHATS": "1",
            "TUNER_UITEST_FLOAT_PAGES": ["/first", "/second"].map { server.url($0).absoluteString }.joined(separator: " "),
        ].merging(spaces) { _, space in space })
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 20))
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(waitFor { self.pages.allWidths[shared] != nil })
        sleep(2)
        let outside = [shared: try XCTUnwrap(pages.allWidths[shared])]
        let outsideText = [shared: try XCTUnwrap(pages.allTextSizes[shared])]
        pages.forget()
        immersive.tap()
        let inSpace = [first, second] + chats
        XCTAssertTrue(waitFor(timeout: 60) { inSpace.allSatisfy { self.pages.allWidths[$0] != nil } }, "Reported: \(pages.allWidths)")
        sleep(3)
        let start = pages.allWidths.filter { inSpace.contains($0.key) }
        let text = pages.allTextSizes.filter { inSpace.contains($0.key) }
        checkTextSizes([:], from: [chats[0]: try XCTUnwrap(outsideText[shared])])
        try press(["use page0", "in", "in", "in", "in"], zooms: [first: 1.2], from: start)
        try press(["use page1", "out", "out"], zooms: [first: 1.2, second: 0.9], from: start)
        let zooms = [first: 1.2, second: 0.9]
        func checkChats(_ size: Double) {
            checkTextSizes([chats[0]: size, chats[1]: size], from: text)
            checkSavedZoom(text: size)
        }
        try press(["use " + chats[0], "in", "in"], zooms: zooms, from: start)
        checkChats(1.1)
        pages.pinch(chats[0], by: 0.6)
        checkChats(0.7)
        try press(["out"], zooms: zooms, from: start)
        checkChats(0.7)
        try press(["in"], zooms: zooms, from: start)
        checkChats(0.75)
        try press(["out"], zooms: zooms, from: start)
        checkChats(0.7)

        // Twice, so what came back is also kept.
        for _ in 0..<2 {
            quitAndReopen(environment: spaces)
            XCTAssertTrue(waitFor(timeout: 60) { inSpace.allSatisfy { self.pages.allWidths[$0] != nil } }, "Reported: \(pages.allWidths)")
            XCTAssertFalse(immersive.exists, "Tuner did not go back into Immersive")
            try press([], zooms: zooms, from: start)
            checkSavedZoom(text: 0.7)
            checkTextSizes([chats[0]: 0.7, chats[1]: 0.7], from: text)
        }

        pages.forget()
        XCUIDevice.shared.press(.home)
        _ = app.wait(for: .runningBackground, timeout: 10)
        app.activate()
        XCTAssertTrue(immersive.waitForExistence(timeout: 30), "The Digital Crown did not leave Immersive")
        XCTAssertTrue(waitFor { self.pages.allWidths[shared] != nil }, "The same chat did not come back")
        try press([], zooms: [:], from: outside)
        checkSavedZoom(text: 0.7)
        checkTextSizes([shared: 0.7], from: outsideText)

        pages.forget()
        immersive.tap()
        XCTAssertTrue(waitFor(timeout: 60) { self.pages.allWidths[chats[0]] != nil && self.pages.allWidths[chats[1]] != nil })
        try press([], zooms: zooms, from: start.filter { self.pages.allWidths[$0.key] != nil })
        checkSavedZoom(text: 0.7)
        checkTextSizes([chats[0]: 0.7, chats[1]: 0.7], from: text.filter { chats.contains($0.key) })

        // Leaves the chats at their usual size, which is kept, for other tests.
        try press(["use " + chats[0], "actual"], zooms: [:], from: start.filter { chats.contains($0.key) })
        checkTextSizes([:], from: text.filter { chats.contains($0.key) })
        checkSavedZoom(text: 1)
    }

    /// Quitting outside the Immersive Space and opening again: the page on the right has the zoom it
    /// had, a page opened after that its usual size, and the chat the zoom the keys set and the text
    /// size a pinch set.
    func testSizesOutsideImmersiveComeBackAfterQuitting() throws {
        launchForKeys()
        let field = app.searchFields["Search agents or URL"]
        func open(_ page: String) throws {
            XCTAssertTrue(field.waitForExistence(timeout: 20))
            field.tap()
            field.typeText(server.url("/" + page).absoluteString + "\n")
            XCTAssertTrue(waitFor { self.pages.allWidths[page] != nil }, "The page did not open")
            sleep(1)
        }
        try open("first")
        let page = ["first": try XCTUnwrap(pages.allWidths["first"])]
        try press(["in", "in", "in"], zooms: ["first": 1.15], from: page)
        for _ in 0..<2 {
            quitAndReopen()
            XCTAssertTrue(waitFor(timeout: 30) { self.pages.allWidths["first"] != nil }, "The page did not come back")
            try press([], zooms: ["first": 1.15], from: page)
        }
        try open("second")
        XCTAssertEqual(try XCTUnwrap(pages.allWidths["second"]), try XCTUnwrap(page["first"]), accuracy: 2, "A new page's size")

        let chat = "s_uitest"
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch.tap()
        XCTAssertTrue(waitFor { self.pages.allWidths[chat] != nil }, "The chat did not open")
        sleep(2)
        let start = [chat: try XCTUnwrap(pages.allWidths[chat])], text = pages.allTextSizes
        let chatText = text.filter { $0.key == chat }
        pages.pinch(chat, by: 1.5)
        checkTextSizes([chat: 1.5], from: chatText)
        try press(["in"], zooms: [:], from: start)
        checkTextSizes([chat: 1.55], from: chatText)
        try press(["out"], zooms: [:], from: start)
        checkTextSizes([chat: 1.5], from: chatText)
        checkSavedZoom(text: 1.5)
        quitAndReopen()
        XCTAssertTrue(waitFor(timeout: 30) { self.pages.allWidths[chat] != nil }, "The chat did not come back")
        try press([], zooms: [:], from: start)
        checkTextSizes([chat: 1.5], from: chatText)
        checkSavedZoom(text: 1.5)
        try press(["actual"], zooms: [:], from: start)
        checkTextSizes([:], from: chatText)
    }

    /// Opens the app again as it was, with nothing the tests set at launch standing in for a size.
    private func quitAndReopen(environment: [String: String] = [:]) {
        app.terminate()
        pages.forget()
        launchForKeys(environment: environment, reopening: true)
    }

    func testLegacyChatZoomAndOffGridPinchKeepOneScale() throws {
        let chat = "s_uitest"
        for (seed, expected, legacy) in [(",1.25", 1.25, 1.25), ("1,1.5", 1.0, 1.5), ("1.32,1.5", 1.32, 1.5)] {
            app?.terminate()
            pages.forget()
            launchForKeys(environment: ["TUNER_UITEST_CHAT_ZOOM_PREFS": seed])
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 20))
            row.tap()
            XCTAssertTrue(waitFor { self.pages.allTextSizes[chat] != nil })
            sleep(1)
            let viewport = [chat: try XCTUnwrap(pages.allWidths[chat])]
            checkSavedZoom(text: expected, legacyPage: legacy)
            XCTAssertEqual(pages.adjustments[chat], "\(Int((100 * expected).rounded()))%")
            if expected == 1.32 {
                try press(["in"], zooms: [:], from: viewport)
                checkSavedZoom(text: 1.37, legacyPage: legacy)
                XCTAssertEqual(pages.adjustments[chat], "137%")

                // The next gesture begins at 137%. A live key update must not interrupt its preview.
                pages.pinch(chat, command: "begin 0.9")
                XCTAssertTrue(waitFor { self.pages.adjustments[chat] == "122%" })
                try press(["out"], zooms: [:], from: viewport)
                checkSavedZoom(text: 1.32, legacyPage: legacy)
                XCTAssertEqual(pages.adjustments[chat], "122%")
                pages.pinch(chat, command: "end")
                XCTAssertTrue(waitFor { self.pages.adjustments[chat] == "122%" })
                sleep(1)
                checkSavedZoom(text: 1.22, legacyPage: legacy)
                try press(["out"], zooms: [:], from: viewport)
                checkSavedZoom(text: 1.17, legacyPage: legacy)
                XCTAssertEqual(pages.adjustments[chat], "117%")
            }
            try press(["actual"], zooms: [:], from: viewport)
            checkSavedZoom(text: 1, legacyPage: legacy)
            XCTAssertEqual(pages.adjustments[chat], "100%")
        }
    }

    /// Each page's text size since `start` becomes what `sizes` says, and 1 for the pages it leaves out.
    private func checkTextSizes(_ sizes: [String: Double], from start: [String: Double]) {
        func now() -> [String: Double] { start.reduce(into: [:]) { $0[$1.key] = (pages.allTextSizes[$1.key] ?? 0) / $1.value } }
        _ = waitFor { now().allSatisfy { abs($1 - (sizes[$0] ?? 1)) < 0.02 } }
        sleep(1)
        print("Text sizes: \(now().sorted { $0.key < $1.key }.map { "\($0.key) \(String(format: "%.2f", $0.value))" }.joined(separator: ", "))")
        print("DOM text adjustments: \(pages.adjustments)")
        for (name, size) in now() { XCTAssertEqual(size, sizes[name] ?? 1, accuracy: 0.02, "\(name)'s text size") }
    }

    private func checkSavedZoom(text: Double, legacyPage: Double? = nil) {
        pages.noteSavedZoom([:])
        pages.send("report")
        XCTAssertTrue(waitFor { !self.pages.saved.isEmpty }, "The app did not report its saved zoom")
        print("Saved chat zoom: \(pages.saved)")
        XCTAssertEqual(pages.saved["chatTextZoom"].flatMap(Double.init) ?? 0, text, accuracy: 0.0001)
        XCTAssertEqual(pages.saved["chatPageZoom"].flatMap(Double.init), legacyPage)
    }

    private func launchForKeys(environment: [String: String] = [:], reopening: Bool = false) {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_ZOOM_KEYS"] = server.url("/keys").absoluteString
        if !reopening {
            // Fresh scenarios start with no zoom preferences unless the scenario seeds its own.
            app.launchEnvironment["TUNER_UITEST_CHAT_ZOOM_PREFS"] = ","
        }
        app.launchEnvironment.merge(environment) { $1 }
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: [Self.secondAgent], reopening: reopening)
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

    /// The chat keeps as much of its window clear for the message field as `share` says.
    private func assertClear(_ chat: String, _ share: Double) throws {
        XCTAssertGreaterThan(share, 0.04, "No space was kept clear for the message field")
        XCTAssertEqual(try XCTUnwrap(pages.clearShare(chat)), share, accuracy: 0.002, "\(chat)'s space for the message field")
    }

    /// Launches at a kept `zoom` and opens two agents' chats, one after the other in the list, then
    /// both in the Immersive Space, then the second one outside again. The message field in the
    /// second chat grows and shrinks on the way. Returns the reply's frame on each chat's page, and how much each
    /// chat kept clear at the bottom, as it looks on screen.
    private func openedChats(zoom: Double) throws -> (frames: [CGRect], clear: [String: Double], widths: [String: Double]) {
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchArguments += UITestChat.seededDefaults(extraAgentNames: [Self.secondAgent])
        app.launchArguments += ["-chatTextZoom", "\(zoom)", "-immersiveChatLayout.v1", "{}"]
        pages.forget()
        app.launch()
        var clear: [String: Double] = [:], widths: [String: Double] = [:]
        func note(_ when: String, _ chat: String) {
            clear[when] = pages.clear(chat)
            widths[when] = pages.allWidths[chat]
            print("At \(zoom), \(when): inset \(pages.clear(chat)), viewport \(widths[when] ?? 0)")
        }
        let chats = [("outside, first", UITestChat.agentName, "s_uitest"), ("outside, second", Self.secondAgent, "s_uitest2")]
        let frames = try chats.map { when, name, chat in
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 20))
            row.tap()
            let reply = app.staticTexts[UITestChat.replyText]
            XCTAssertTrue(waitFor { self.pages.allWidths[chat] != nil && reply.exists }, "Expected \(name)'s chat")
            sleep(2)
            note(when, chat)
            let page = app.webViews.firstMatch.frame.origin
            return reply.frame.offsetBy(dx: -page.x, dy: -page.y)
        }

        let field = app.textViews["Message"], height = field.frame.height
        field.focus()
        let message = String(repeating: "long enough to need more lines ", count: 5)
        app.typeText(message)
        XCTAssertTrue(waitFor { field.frame.height > height + 10 }, "The message field did not grow")
        sleep(1)
        note("outside, field grown", "s_uitest2")
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: message.count))
        XCTAssertTrue(waitFor { field.frame.height < height + 1 }, "The message field did not shrink")
        sleep(1)
        note("outside, field emptied", "s_uitest2")
        app.typeText(message)
        XCTAssertTrue(waitFor { field.frame.height > height + 10 }, "The message field did not grow")

        pages.forget()
        let immersive = app.buttons["Immersive"]
        immersive.tap()
        XCTAssertTrue(waitFor(timeout: 60) { self.pages.allWidths.count == 2 }, "Reported: \(pages.allWidths)")
        sleep(3)
        note("in Immersive, first", "s_uitest")
        note("in Immersive, field grown", "s_uitest2")

        pages.forget()
        XCUIDevice.shared.press(.home)
        // The window sometimes comes back by itself before the app counts as in the background.
        _ = app.wait(for: .runningBackground, timeout: 10)
        app.activate()
        XCTAssertTrue(immersive.waitForExistence(timeout: 30), "The Digital Crown did not leave Immersive")
        XCTAssertTrue(waitFor { self.pages.allWidths["s_uitest2"] != nil }, "The chat did not come back")
        sleep(2)
        note("outside again, field grown", "s_uitest2")
        return (frames, clear, widths)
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
