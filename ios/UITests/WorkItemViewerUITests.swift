import XCTest

/// Tapping a work-item pill in a chat opens Chat's work-item viewer. When Chat marks the overlay as
/// the work-item viewer, Tuner gives it the whole chat area: the floating top controls and the
/// native composer go away while it is open and come back when it closes. An overlay without the
/// marker, as an older Chat sends, leaves them in place.
@MainActor
final class WorkItemViewerUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!

    /// Stands in for Chat: the usual reply and handshake, two work-item pills, and a full-page viewer.
    /// The first pill reports the viewer with Chat's `presentation: 'work-item'` marker; the second
    /// reports a plain overlay, as Chat did before the marker.
    private static let page = UITestChat.page
        .replacingOccurrences(of: "initial-scale=1", with: "initial-scale=1, viewport-fit=cover")
        .replacingOccurrences(of: "</style>\n</head>", with: """
            #viewer { display: none; position: fixed; inset: 0; background: #fff; flex-direction: column;
                      justify-content: space-between; padding-top: max(16px, env(safe-area-inset-top));
                      padding-bottom: env(safe-area-inset-bottom); }
            #viewer.open { display: flex; }
            #viewer > button:first-child { align-self: center; min-height: 44px; }
            </style>
            </head>
            """)
        .replacingOccurrences(of: "<script>", with: """
            <button id="pill" onclick="openViewer(true)">Work item pill</button>
            <button id="legacy-pill" onclick="openViewer(false)">Older work item pill</button>
            <button onclick="startDraft()">Edit previous message</button>
            <p id="capability"></p>
            <div id="viewer" role="dialog">
              <button onclick="closeViewer()">Close work item</button>
              <p>Work item details</p>
              <button id="fail-send" hidden onclick="failSend()">Fail pending send</button>
              <p>Bottom of work item</p>
            </div>
            <script>
            let pendingSend;
            function startDraft() {
              window.__TIGHTBEAM_CHAT_HOST__.onEvent({
                event: 'restore-requested', version: 1, lifetimeId: 'uitest',
                sessionKey: new URLSearchParams(location.search).get('session') || 's_uitest',
                messageId: 'fixture-message', content: 'Keep these words'
              });
            }
            function openViewer(marked) {
              document.getElementById('viewer').classList.add('open');
              document.getElementById('fail-send').hidden = !marked || !pendingSend;
              const event = { event: 'overlay', version: 1, lifetimeId: 'uitest', open: true };
              if (marked) event.presentation = 'work-item';
              window.__TIGHTBEAM_CHAT_HOST__.onEvent(event);
            }
            function failSend() {
              const { lifetimeId, correlationId } = pendingSend;
              pendingSend = undefined;
              window.__TIGHTBEAM_CHAT_HOST__.onEvent({
                event: 'failed', version: 1, lifetimeId, correlationId, attempt: 1, reason: 'refused'
              });
            }
            function closeViewer() {
              document.getElementById('viewer').classList.remove('open');
              window.__TIGHTBEAM_CHAT_HOST__.onEvent({ event: 'overlay', version: 1, lifetimeId: 'uitest', open: false });
            }
            """)
        .replacingOccurrences(of: "document.body.appendChild(sent);", with: """
            pendingSend = command;
            sent.textContent = 'Send received by Chat';
            document.body.appendChild(sent);
            """)
        .replacingOccurrences(of: "if (host) host.onEvent({", with: """
            if (host && host.capabilities && host.capabilities.workItemFullscreen) {
              document.getElementById('capability').textContent = 'Host offers full-screen work items';
            }
            if (host) host.onEvent({
            """)

    override func setUp() async throws {
        continueAfterFailure = false
        server = try await PageServer.start(pages: ["/chat": Self.page])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchArguments += UITestChat.seededDefaults()
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testTheWorkItemViewerGetsTheWholeChatAreaUntilItCloses() throws {
        app.launch()
        // An iPad in portrait opens on the chat area, with the agent list behind Show Sidebar.
        let sidebar = app.buttons["Show Sidebar"]
        if sidebar.waitForExistence(timeout: 10) { sidebar.tap() }
        let agent = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch
        XCTAssertTrue(agent.waitForExistence(timeout: 20))
        agent.tap()
        XCTAssertTrue(app.staticTexts[UITestChat.replyText].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Host offers full-screen work items"].waitForExistence(timeout: 10))

        let reload = app.buttons["Reload Chat"]
        let composer = app.textViews["Message"]
        let closeViewer = app.webViews.buttons["Close work item"]
        let viewerBottom = app.webViews.staticTexts["Bottom of work item"]
        assertChromeShown(reload, composer, "before the viewer opens")
        let composerHeight = composer.frame.height
        XCTAssertGreaterThan(composerHeight, 0)

        // Chat marks the viewer: Tuner's top controls and composer leave the viewer the chat area.
        app.webViews.buttons["Work item pill"].tap()
        XCTAssertTrue(closeViewer.waitForExistence(timeout: 10))
        XCTAssertTrue(reload.waitForNonExistence(timeout: 10), "The top controls stayed over the work-item viewer")
        XCTAssertTrue(composer.waitForNonExistence(timeout: 10), "The composer stayed over the work-item viewer")
        XCTAssertTrue(closeViewer.isHittable, "The viewer's top is covered")
        XCTAssertTrue(viewerBottom.isHittable, "The viewer's bottom is covered")
        let fullScreenBottomGap = app.webViews.firstMatch.frame.maxY - viewerBottom.frame.maxY
        attachScreenshot("work-item-viewer-open")

        closeViewer.tap()
        XCTAssertTrue(closeViewer.waitForNonExistence(timeout: 10))
        assertChromeShown(reload, composer, "after the viewer closes")

        // An older Chat sends no marker: the top controls and composer stay where they were.
        app.webViews.buttons["Older work item pill"].tap()
        XCTAssertTrue(closeViewer.waitForExistence(timeout: 10))
        assertChromeShown(reload, composer, "with an unmarked overlay")
        XCTAssertTrue(viewerBottom.isHittable)
        let unmarkedBottomGap = app.webViews.firstMatch.frame.maxY - viewerBottom.frame.maxY
        // Both presentations share the system safe area. The unmarked one also reserves the composer.
        XCTAssertGreaterThan(unmarkedBottomGap - fullScreenBottomGap, composerHeight / 2,
                             "The full-screen viewer still reserves the native composer inset")
        attachScreenshot("unmarked-overlay-open")
        closeViewer.tap()
        XCTAssertTrue(closeViewer.waitForNonExistence(timeout: 10))
        assertChromeShown(reload, composer, "after the unmarked overlay closes")

        // A send can fail while the composer is out of sight. Closing the viewer returns the text.
        let draft = "Keep these words"
        app.webViews.buttons["Edit previous message"].tap()
        let send = app.buttons["Send"]
        let readyToSend = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: send)
        XCTAssertEqual(XCTWaiter.wait(for: [readyToSend], timeout: 10), .completed, app.debugDescription)
        XCTAssertEqual(composer.value as? String, draft)
        send.tap()
        XCTAssertTrue(app.staticTexts["Send received by Chat"].waitForExistence(timeout: 10), app.debugDescription)
        app.webViews.buttons["Work item pill"].tap()
        XCTAssertTrue(composer.waitForNonExistence(timeout: 10))
        app.webViews.buttons["Fail pending send"].tap()
        closeViewer.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        XCTAssertEqual(composer.value as? String, draft)
    }

    private func assertChromeShown(_ reload: XCUIElement, _ composer: XCUIElement, _ when: String) {
        XCTAssertTrue(reload.waitForExistence(timeout: 10), "No top controls \(when)")
        XCTAssertTrue(composer.waitForExistence(timeout: 10), "No composer \(when)")
    }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
