import XCTest

/// Window sharing in SharePlay on Vision Pro: in the Immersive Space, a person shares one of their
/// own chat or browser windows, and the others see its live pixels as a read-only window where the
/// sharer has it, the sharer's size. Stopping, closing the window and leaving the session take it away.
///
/// Joining with nothing shared still signals the other participants, whether the session is there as
/// Tuner launches or is joined while it runs, and so does someone joining later; Tuner keeps running
/// through each.
///
/// The simulator has no FaceTime, so the SharePlay stand-in gives a session, and the transport runs
/// two genuine WebRTC peers in the app, joined only by a simulated group messenger: this app's
/// windows are captured and encoded by one peer and decoded by the other, whose received windows
/// the app shows, set aside from the windows they mirror (`TUNER_UITEST_SHARED_VIEWER_OFFSET`).
/// The fixture pages show four colored quadrants that swap when the test says, so what is sent and
/// what is shown can be compared by their coarse colors (`SharedWindowSignature`), read back from
/// the shown window's texture. A real call between two Vision Pros, hardware encoding, and
/// networks other than this one are for devices to show, and so is the SharePlay messenger itself,
/// which calls back from its own queue as it sends: the stand-in's signaling does not use it.
@MainActor
final class VisionWindowShareUITests: ImmersiveControlsTestCase {
    private var server: PageServer!
    private let fixture = Fixture()
    private static let chat = "s_uitest"
    /// Where the windows others share are shown in this test, from where they are shared.
    private static let viewerOffset: [Float] = [0, 0.7, 0]

    /// What the fixture pages show: each swaps its quadrants' colors when its number changes.
    final class Fixture: @unchecked Sendable {
        private let lock = NSLock()
        private var values = ["chat": 0, "page": 0, "declined": 0]
        func value(_ name: String) -> Int { lock.withLock { values[name] ?? 0 } }
        func advance(_ name: String) { lock.withLock { values[name, default: 0] += 1 } }
    }

    private static func quadrants(_ which: String) -> String {
        """
        <style>
        .q { position: fixed; width: 50%; height: 50%; z-index: -1 } #a { left: 0; top: 0 } #b { right: 0; top: 0 }
        #c { left: 0; bottom: 0 } #d { right: 0; bottom: 0 }
        #n { position: fixed; left: 0; right: 0; top: 42%; text-align: center; font: bold 72px sans-serif; color: #fff }
        </style>
        <div class="q" id="a"></div><div class="q" id="b"></div><div class="q" id="c"></div><div class="q" id="d"></div>
        <div id="n"></div>
        <script>
        (() => {
          const palettes = [['#e02020', '#20c040', '#2050e0', '#f0d000'], ['#f0d000', '#2050e0', '#20c040', '#e02020']];
          let shown = -1;
          async function poll() {
            try {
              const value = parseInt(await (await fetch('/fixture?w=\(which)')).text());
              if (value !== shown) {
                shown = value;
                ['a', 'b', 'c', 'd'].forEach((id, i) => document.getElementById(id).style.background = palettes[value % 2][i]);
                document.getElementById('n').textContent = 'Frame ' + value;
              }
            } catch (e) {}
            setTimeout(poll, 200);
          }
          poll();
        })();
        </script>
        """
    }

    /// Chat keeping its own composer, as when it declines host mode, once the test says (1): the
    /// page then shows its own composer along the bottom, magenta, with an unsent draft in it. The
    /// draft is edited (2) and cleared (3), and then (4) Chat hides its composer and hands it back
    /// to Tuner, as a `ready` does.
    private static let declines = """
        <script>
        (() => {
          const own = document.createElement('div');
          own.style.cssText = 'position: fixed; left: 0; right: 0; bottom: 0; height: 12%; background: #ff00ff; display: none; z-index: 5; align-items: center; padding: 0 16px; box-sizing: border-box';
          own.innerHTML = '<input placeholder="Message" style="font: 28px sans-serif; width: 60%; height: 44px; border: 0; background: #fff; color: #000">';
          document.body.appendChild(own);
          const input = own.querySelector('input');
          const drafts = { 1: '\(pageDrafts[0])', 2: '\(pageDrafts[1])', 3: '' };
          const host = window.__TIGHTBEAM_CHAT_HOST__;
          let state = 0;
          async function poll() {
            try {
              const value = parseInt(await (await fetch('/fixture?w=declined')).text());
              if (value !== state) {
                const from = state;
                state = value;
                if (value in drafts) input.value = drafts[value];
                if (value === 1 && from === 0) {
                  host?.onEvent({ event: 'declined', version: 1, lifetimeId: 'uitest' });
                  setTimeout(() => { own.style.display = 'flex'; }, 300);
                } else if (value === 4) {
                  own.style.display = 'none';
                  host?.onEvent({
                    event: 'ready', version: 1, lifetimeId: 'uitest',
                    sessionKey: new URLSearchParams(location.search).get('session') || 's_uitest',
                    agentDisplayName: '\(UITestChat.agentName)', capabilities: {}
                  });
                }
              }
            } catch (e) {}
            setTimeout(poll, 200);
          }
          poll();
        })();
        </script>
        """
    /// What the page's own composer holds in turn, before it is cleared.
    private static let pageDrafts = ["unsent page draft", "unsent page draft, edited and much longer now"]

    override func setUp() async throws {
        continueAfterFailure = false
        let controls = controls, fixture = fixture
        let chatPage = UITestChat.page.replacingOccurrences(of: "</body>", with: Self.quadrants("chat") + Self.declines + "</body>")
        let page = "<!doctype html><html><head><title>Shared Fixture</title>"
            + "<style>html, body { margin: 0; height: 100%; overflow: hidden }</style></head><body>"
            + Self.quadrants("page") + "</body></html>"
        server = try await PageServer.start(pages: ["/chat": chatPage, "/page": page], routes: [
            "/controls": { PageServer.Response(body: controls.answer($0.query["state"] ?? "")) },
            "/fixture": { PageServer.Response(body: String(fixture.value($0.query["w"] ?? ""))) },
        ])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchEnvironment["TUNER_UITEST_FLOAT_PAGES"] = server.url("/page").absoluteString
        app.launchEnvironment["TUNER_UITEST_SHARED_VIEWER_OFFSET"] = Self.viewerOffset.map { "\($0)" }.joined(separator: ",")
        // The SharePlay stand-in, with the transport's two peers in the app. Its session is there as
        // Tuner launches, which opens the Immersive Space; `enterSharedSpace(joinsAtLaunch: false)`
        // has it started from the Agent Bar Menu instead.
        app.launchEnvironment["TUNER_UITEST_SHAREPLAY"] = "streaming"
        app.launchArguments += UITestChat.seededDefaults()
        app.launchArguments += ["-immersiveChatLayout.v1", "{}", "-immersiveBrowserLayout.v1", "{}"]
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    /// Into the Immersive Space with the chat and the page, in a joined session, and the `chats - 1`
    /// other chats `useChats` seeded. The session is there as Tuner launches, or with `joinsAtLaunch`
    /// false, SharePlay is started from the Agent Bar Menu once Tuner is running. Either way, nothing
    /// is shared yet, and the participants have signaled each other. Gives the page's key.
    private func enterSharedSpace(chats: Int = 1, joinsAtLaunch: Bool = true) throws -> String {
        if !joinsAtLaunch { app.launchEnvironment["TUNER_UITEST_SHAREPLAY"] = "eligible-streaming" }
        app.launch()
        let immersive = app.buttons["Immersive"]
        if joinsAtLaunch {
            wait("the session waiting at launch to open Immersive", timeout: 40) { $0.sharePlay?.hasSuffix("joined") == true }
        } else {
            XCTAssertTrue(immersive.waitForExistence(timeout: 30))
            immersive.tap()
            XCTAssertTrue(immersive.waitForNonExistence(timeout: 20), "The window did not give way to Immersive")
        }
        wait("the chats and the page", timeout: 30) { $0.windowsOpen.count == chats + 1 && $0.windowsOpen[Self.chat] != nil }
        let page = try XCTUnwrap(controls.report?.windowsOpen.keys.first { $0.hasPrefix("browser:") })
        if !joinsAtLaunch {
            // Not offered before a session.
            XCTAssertFalse(try XCTUnwrap(controls.report).buttons.contains { $0.hasPrefix("Share Window") }, "Share offered with no session")
            try openAgentBarMenu()
            try press("SharePlay")
            wait("the session to be joined") { $0.sharePlay?.hasSuffix("joined") == true }
        }
        wait("Share on both windows", timeout: 30) {
            $0.sharedWindows?.canShare == true && $0.buttons.contains("Share Window \(Self.chat)")
                && $0.buttons.contains("Share Window \(page)")
        }
        assertSignaledWithNothingShared(since: 0, what: "joining")
        return page
    }

    /// Nothing is shared or shown, and more signaling than `since` has reached a participant: the
    /// window lists a participant is sent as it joins, empty here. Tuner is still running.
    @discardableResult
    private func assertSignaledWithNothingShared(since: Int, what: String) -> Int {
        wait("the participants to signal each other after \(what), with nothing shared", timeout: 30) { report in
            report.sharePlay?.hasSuffix("joined") == true && report.sharedWindows?.canShare == true
                && report.sharedWindows?.shared.isEmpty == true && report.sharedWindows?.viewers.isEmpty == true
                && Self.signaled(report) > since
        }
        XCTAssertEqual(app.state, .runningForeground, "Tuner stopped running after \(what)")
        let signaled = controls.report.map(Self.signaled) ?? 0
        print("SHARE signaled after \(what): \(signaled); \(controls.report?.windowShare ?? "none")")
        return signaled
    }

    /// Signaling messages that have reached a participant, as the stand-in counts them.
    private static func signaled(_ report: Controls.Report) -> Int {
        guard let share = report.windowShare, let range = share.range(of: #"signaling: \d+ delivered"#, options: .regularExpression)
        else { return 0 }
        return Int(share[range].split(separator: " ")[1]) ?? 0
    }

    /// Tuner keeps running in the joined session for a while, nothing shared.
    private func assertStaysJoined(_ what: String) {
        let end = Date().addingTimeInterval(4)
        while Date() < end {
            XCTAssertEqual(app.state, .runningForeground, "Tuner stopped running \(what)")
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        XCTAssertEqual(controls.report?.sharePlay?.hasSuffix("joined"), true, "The session did not stay joined \(what)")
    }

    /// Tuner launches into a session with nothing shared and keeps running. The other participant
    /// leaves: what this device shared with them stops, and Share goes. Someone joins while Tuner
    /// runs, still with nothing shared: Share comes back, and a window shared and stopped reaches
    /// them and goes. Ending the session takes the rest away.
    func testThePeerLeavingStopsSharingAndSomeoneJoiningCanBeSharedWith() throws {
        let page = try enterSharedSpace()
        assertStaysJoined("in the session it launched into, with nothing shared")
        try press("Share Window \(page)")
        try assertShown(page, kind: "browser", what: "the shared page")
        let id = try XCTUnwrap(shared(page)?.id)
        try press("Simulated Peer Leaves")
        wait("sharing to stop with no one to see it") { report in
            Self.viewer(id, in: report) == nil && report.sharedWindows?.shared.isEmpty == true
                && report.sharedWindows?.canShare == false
                && !report.buttons.contains { $0.hasPrefix("Share Window") || $0.hasPrefix("Stop Sharing Window") }
        }
        shot("peer-left")
        assertStaysGone([id])
        XCTAssertNotNil(controls.report?.windowsOpen[page], "The page closed when the peer left")

        // Someone joins while Tuner runs, with nothing shared.
        let before = controls.report.map(Self.signaled) ?? 0
        try press("Simulated Peer Joins")
        wait("Share back on the page for the one who joined", timeout: 30) { $0.buttons.contains("Share Window \(page)") }
        assertSignaledWithNothingShared(since: before, what: "someone joined")
        assertStaysJoined("after someone joined, with nothing shared")
        shot("peer-joined")

        // Shared with them, and stopped.
        try press("Share Window \(page)")
        try assertShown(page, kind: "browser", what: "the page shared with the one who joined")
        let again = try XCTUnwrap(shared(page)?.id)
        try press("Stop Sharing Window \(page)")
        wait("the page to go from the one who joined") { report in
            Self.shared(page, in: report) == nil && Self.viewer(again, in: report) == nil
                && report.buttons.contains("Share Window \(page)")
        }
        assertStaysGone([again])

        // The session ends.
        try press("End SharePlay Session")
        wait("the session to end, and Share with it") { report in
            report.sharePlay == "none" && report.sharedWindows?.canShare == false
                && report.sharedWindows?.shared.isEmpty == true && report.sharedWindows?.viewers.isEmpty == true
                && !report.buttons.contains { $0.hasPrefix("Share Window") || $0.hasPrefix("Simulated Peer") }
        }
        XCTAssertEqual(app.state, .runningForeground, "Tuner stopped running as the session ended")
        shot("joined-peer-session-ended")
    }

    /// SharePlay started from the Agent Bar Menu while Tuner runs joins with nothing shared, and Tuner
    /// keeps running. Leaving the Immersive Space with a window shared stops sharing it; the session
    /// stays, and back in the space the window is offered to share again, and shares.
    func testLeavingImmersiveWhileSharingStopsIt() throws {
        _ = try enterSharedSpace(joinsAtLaunch: false)
        assertStaysJoined("in the session joined while running, with nothing shared")
        try press("Share Window \(Self.chat)")
        try assertShown(Self.chat, kind: "chat", what: "the shared chat")
        let id = try XCTUnwrap(shared(Self.chat)?.id)

        try openAgentBarMenu()
        wait("the menu") { $0.buttons.contains("Exit Immersive") }
        // Nothing is left in Immersive to say it was done; the window coming back does.
        _ = controls.next(press: "Exit Immersive")
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 30), "Exit Immersive did not bring the window back")
        controls.startOver()
        sleep(3)

        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20), "The window did not give way to Immersive")
        wait("the same session, with nothing shared or shown", timeout: 30) { report in
            report.sharePlay?.hasSuffix("joined") == true && report.windowsOpen[Self.chat] != nil
                && report.sharedWindows?.shared.isEmpty == true && report.sharedWindows?.viewers.isEmpty == true
                && report.buttons.contains("Share Window \(Self.chat)")
                && !report.buttons.contains { $0.hasPrefix("Stop Sharing Window") }
        }
        shot("back-in-immersive")
        assertStaysGone([id])

        try press("Share Window \(Self.chat)")
        try assertShown(Self.chat, kind: "chat", what: "the chat shared again after leaving")
        shot("shared-again")
    }

    /// While Chat shows its own composer in the page, the shared chat keeps streaming, Chat's composer
    /// and its draft in it as the page draws them: the draft as it is edited and cleared, and the
    /// conversation as it changes, with no input bar of Tuner's over it. When Chat hands the composer
    /// back to Tuner, the frames have Tuner's bar again.
    func testAChatKeepsStreamingWhileChatShowsItsOwnComposer() throws {
        _ = try enterSharedSpace()
        try press("Share Window \(Self.chat)")
        try assertShown(Self.chat, kind: "chat", what: "the shared chat")
        let id = try XCTUnwrap(shared(Self.chat)?.id)
        let hosted = try XCTUnwrap(viewer(id)?.signature)
        XCTAssertFalse(Self.showsMagenta(hosted.bottom ?? []), "Chat's own composer showed with Tuner's")

        fixture.advance("declined")
        wait("Chat to keep its own composer") { !$0.buttons.contains("Open composer attachments") }
        _ = try assertBar(Self.chat, "Chat's own composer with its draft", changedFrom: hosted, magenta: true)
        shot("own-composer-draft")

        try assertFollowsChange(of: Self.chat, fixture: "chat")
        let changed = try XCTUnwrap(viewer(id)?.signature)
        XCTAssertTrue(Self.showsMagenta(changed.bottom ?? []), "Chat's own composer went with the conversation's change")
        shot("own-composer-conversation-changed")

        fixture.advance("declined")
        let edited = try assertBar(Self.chat, "the page draft edited", changedFrom: changed, magenta: true)
        shot("own-composer-edited")
        fixture.advance("declined")
        let cleared = try assertBar(Self.chat, "the page draft cleared", changedFrom: edited, magenta: true)
        shot("own-composer-cleared")

        fixture.advance("declined")
        wait("Tuner's composer back") { $0.buttons.contains("Open composer attachments") }
        _ = try assertBar(Self.chat, "Tuner's input bar back", changedFrom: cleared, magenta: false)
        shot("host-composer-back")
    }

    /// A draft in another chat stays in that chat: the shared chat, its own composer empty, shows only
    /// its placeholder, and the other chat, shared too, shows its draft in its own window.
    func testAnotherChatsDraftStaysOutOfTheSharedChat() throws {
        let other = "s_uitest2", otherDraft = "WWMMWWMM other window draft stays in that window"
        useChats(["Second Shared Agent"], drafts: [other: otherDraft])
        _ = try enterSharedSpace(chats: 2)
        wait("Share on the other chat") { $0.buttons.contains("Share Window \(other)") }

        try press("Share Window \(Self.chat)")
        try assertShown(Self.chat, kind: "chat", what: "the shared chat")
        let mine = try XCTUnwrap(viewer(try XCTUnwrap(shared(Self.chat)?.id))?.signature?.bottomLight)
        try press("Share Window \(other)")
        try assertShown(other, kind: "chat", what: "the other chat, shared too")
        shot("other-draft-own-window")
        let report = try XCTUnwrap(controls.report)
        let theirs = try XCTUnwrap(Self.viewer(try XCTUnwrap(Self.shared(other, in: report)?.id), in: report)?.signature?.bottomLight)
        let mineNow = try XCTUnwrap(Self.viewer(try XCTUnwrap(Self.shared(Self.chat, in: report)?.id), in: report)?.signature?.bottomLight)
        print("SHARE other draft text: shared chat before \(mine), with the other shared \(mineNow), other chat \(theirs)")
        // Past its placeholder, the shared chat's empty bar holds no text; the other chat's draft runs on there.
        XCTAssertLessThan(Self.most(mine, Self.pastPlaceholder), 6, "The shared chat's empty bar held text")
        XCTAssertLessThan(Self.most(mineNow, Self.pastPlaceholder), 6, "The other chat's draft showed in the shared chat")
        XCTAssertGreaterThan(Self.most(theirs, Self.pastPlaceholder), 15, "The other chat's draft is not in its own shared window")
    }

    /// Seeds `names` as more chats, which float with the first, and `drafts` in their composers.
    private func useChats(_ names: [String], drafts: [String: String]) {
        var arguments = app.launchArguments
        let seeded = UITestChat.seededDefaults(extraAgentNames: names)
        for key in ["-rosterSnapshot.v1", "-composerDrafts"] {
            guard let at = arguments.firstIndex(of: key), let from = seeded.firstIndex(of: key) else { continue }
            arguments[at + 1] = seeded[from + 1]
        }
        if let at = arguments.firstIndex(of: "-composerDrafts") {
            let data = try! JSONSerialization.data(withJSONObject: drafts)
            arguments[at + 1] = "<" + data.map { String(format: "%02x", $0) }.joined() + ">"
        }
        app.launchArguments = arguments
    }

    /// Any of the colors near the magenta of Chat's own composer in the fixture.
    private static func showsMagenta(_ colors: [[Int]]) -> Bool {
        colors.contains { $0.count == 3 && $0[0] > 180 && $0[1] < 110 && $0[2] > 180 }
    }

    func testSharedChatAndPageStreamLiveAndGoAwayOnStopCloseAndLeave() throws {
        let page = try enterSharedSpace()

        // The chat: its live pixels, where it is and how big.
        try press("Share Window \(Self.chat)")
        try assertShown(Self.chat, kind: "chat", what: "the shared chat")
        shot("chat-shared")
        try assertFollowsChange(of: Self.chat, fixture: "chat")
        shot("chat-changed")
        try assertDraftShown()

        // Moved and resized, the window shown follows.
        let before = try XCTUnwrap(shared(Self.chat)?.placement)
        try perform(controls.next(resize: .init(window: Self.chat, width: 560, height: 640)), "The chat could not be resized")
        try perform(controls.next(place: .init(window: Self.chat, x: -0.35, y: -0.05, z: -1.15)), "The chat could not be moved")
        wait("the shared chat's new place and size", timeout: 20) { report in
            guard let sent = Self.shared(Self.chat, in: report), let shown = Self.viewer(sent.id, in: report) else { return false }
            return Self.distance(sent.placement, before, 0..<3) > 0.05 && abs(sent.placement[7] - before[7]) > 0.02
                && Self.placementsMatch(sent.placement, shown.placement)
        }
        print("SHARE chat moved: \(String(describing: shared(Self.chat)?.placement))")
        shot("chat-moved")

        // The page as well, at once.
        try press("Share Window \(page)")
        try assertShown(page, kind: "browser", what: "the shared page")
        try assertFollowsChange(of: page, fixture: "page")
        shot("both-shared")
        print("SHARE transport: \(controls.report?.windowShare ?? "none")")
        try assertShown(Self.chat, kind: "chat", what: "the chat beside the page")

        // Stopping the chat takes it away and leaves the page.
        let chatID = try XCTUnwrap(shared(Self.chat)?.id)
        try press("Stop Sharing Window \(Self.chat)")
        wait("the chat to go") { report in
            Self.shared(Self.chat, in: report) == nil && Self.viewer(chatID, in: report) == nil
                && report.buttons.contains("Share Window \(Self.chat)")
        }
        XCTAssertNotNil(shared(page), "Stopping the chat stopped the page")

        // Closing the page takes it away.
        let pageID = try XCTUnwrap(shared(page)?.id)
        try press("Close Browser")
        wait("the page to go") { report in
            report.windowsOpen[page] == nil && Self.shared(page, in: report) == nil && Self.viewer(pageID, in: report) == nil
        }
        shot("stopped-and-closed")
        assertStaysGone([chatID, pageID])

        // Leaving the session takes away what is shared and shown, and Share with it.
        try press("Share Window \(Self.chat)")
        try assertShown(Self.chat, kind: "chat", what: "the chat shared again")
        let again = try XCTUnwrap(shared(Self.chat)?.id)
        try press("End SharePlay Session")
        wait("the session to end, and everything shared with it") { report in
            report.sharePlay == "none" && report.sharedWindows?.canShare == false
                && report.sharedWindows?.shared.isEmpty == true && report.sharedWindows?.viewers.isEmpty == true
                && !report.buttons.contains { $0.hasPrefix("Share Window") || $0.hasPrefix("Stop Sharing Window") }
        }
        shot("left")
        assertStaysGone([again])
    }

    // MARK: - Checks

    /// The window is being sent, and the other peer shows it: decoded frames in the shown window's
    /// texture, not blank, the colors sent, where it is sent from and its size.
    private func assertShown(_ key: String, kind: String, what: String) throws {
        wait(what, timeout: 45) { report in
            guard let sent = Self.shared(key, in: report), sent.kind == kind, sent.frames > 5,
                  let shown = Self.viewer(sent.id, in: report), shown.frames > 5, shown.isInSpace, shown.showsTexture,
                  let sentLook = sent.signature, let shownLook = shown.signature else { return false }
            return Self.isNotBlank(shownLook) && Self.difference(sentLook, shownLook) < 18
                && Self.placementsMatch(sent.placement, shown.placement)
        }
        let report = try XCTUnwrap(controls.report)
        let sent = try XCTUnwrap(Self.shared(key, in: report))
        let shown = try XCTUnwrap(Self.viewer(sent.id, in: report))
        print("SHARE \(what): sent \(sent.frames) frames \(sent.signature.map { "\($0.width)x\($0.height)" } ?? "-"), "
              + "main actor \(String(format: "%.2f", sent.mainActorMilliseconds)) ms; shown \(shown.frames) frames "
              + "\(shown.frameSize), difference \(String(format: "%.1f", Self.difference(sent.signature!, shown.signature!))); "
              + "placement \(sent.placement) shown \(shown.placement)")
        print("SHARE \(what) sent colors: \(sent.signature!.colors)")
        print("SHARE \(what) shown colors: \(shown.signature!.colors)")
    }

    /// The window's content changes, and what is shown changes with it.
    private func assertFollowsChange(of key: String, fixture name: String) throws {
        let sent = try XCTUnwrap(shared(key))
        let earlier = try XCTUnwrap(viewer(sent.id)?.signature)
        let frames = try XCTUnwrap(viewer(sent.id)?.frames)
        fixture.advance(name)
        wait("\(key) to show its new content", timeout: 30) { report in
            guard let sent = Self.shared(key, in: report), let shown = Self.viewer(sent.id, in: report),
                  let sentLook = sent.signature, let shownLook = shown.signature else { return false }
            return shown.frames > frames && Self.difference(earlier, shownLook) > 40 && Self.difference(sentLook, shownLook) < 18
        }
        print("SHARE \(key) changed: shown colors \(viewer(sent.id)?.signature?.colors ?? [])")
    }

    /// The chat's unsent draft is in what the others see, in the window's input bar, as it is typed
    /// and edited, and the placeholder comes back when the composer empties as the draft is sent.
    private func assertDraftShown() throws {
        let id = try XCTUnwrap(shared(Self.chat)?.id)
        let empty = try XCTUnwrap(viewer(id)?.signature)
        XCTAssertLessThan(Self.most(empty.bottomLight ?? [255]), 6, "The empty input bar showed text")
        let draft = "meet me where we went", more = " when we were home"
        try typeIn("Message", "")
        typeFirst(String(draft.prefix(1)), "Message") { controls.report?.fields["Message"]?.lowercased() == String(draft.prefix(1)) }
        type(String(draft.dropFirst()))
        wait("the draft typed, not sent") { $0.fields["Message"]?.lowercased() == draft }
        let typed = try assertBar(Self.chat, "the draft in the shown input bar", changedFrom: empty, magenta: false)
        shot("draft-shown")
        type(more)
        wait("the draft edited") { $0.fields["Message"]?.lowercased() == draft + more }
        let edited = try assertBar(Self.chat, "the edited draft in the shown input bar", changedFrom: typed, magenta: false)
        shot("draft-edited")
        // Sending empties the composer. Delete and Command keys do not reach it from the test in
        // Immersive, nor Return alone after a pause; typed with more words, as Scene tests send, it does.
        type(" again\n")
        wait("the draft sent, the composer empty") { ($0.fields["Message"] ?? "").isEmpty }
        let frames = try XCTUnwrap(viewer(id)?.frames)
        wait("the placeholder back in the shown input bar, no text", timeout: 20) { report in
            guard let sent = Self.shared(Self.chat, in: report), let shown = Self.viewer(sent.id, in: report),
                  let sentText = sent.signature?.bottomLight, let shownText = shown.signature?.bottomLight else { return false }
            return shown.frames > frames + 2 && Self.most(sentText) < 6 && Self.most(shownText) < 6
        }
        let cleared = try XCTUnwrap(viewer(id)?.signature)
        print("SHARE draft text: empty \(empty.bottomLight ?? []) typed \(typed.bottomLight ?? []) "
              + "edited \(edited.bottomLight ?? []) cleared \(cleared.bottomLight ?? [])")
        XCTAssertNotNil(shared(Self.chat), "Typing in the composer stopped sharing")
        shot("draft-sent-cleared")
    }

    /// The shared window's input bar, as the other peer shows it, changes from `earlier` and matches
    /// what was sent; with Chat's own composer (`magenta`) or Tuner's. Text is told by how much of
    /// each narrow column along the bottom is near white. Gives what is shown.
    private func assertBar(
        _ key: String, _ what: String, changedFrom earlier: Controls.SharedWindows.Signature, magenta: Bool
    ) throws -> Controls.SharedWindows.Signature {
        let frames = try XCTUnwrap(shared(key).flatMap { viewer($0.id) }?.frames)
        let before = earlier.bottomLight ?? []
        wait(what, timeout: 20) { report in
            guard let sent = Self.shared(key, in: report), let shown = Self.viewer(sent.id, in: report),
                  let sentText = sent.signature?.bottomLight, let shownText = shown.signature?.bottomLight,
                  let shownColors = shown.signature?.bottom else { return false }
            return shown.frames > frames + 2 && Self.columnDifference(before, shownText) > 15
                && Self.columnDifference(sentText, shownText) < Self.columnDifference(before, shownText) / 2
                && Self.showsMagenta(shownColors) == magenta
        }
        let report = try XCTUnwrap(controls.report)
        let sent = try XCTUnwrap(Self.shared(key, in: report))
        let shown = try XCTUnwrap(Self.viewer(sent.id, in: report)?.signature)
        let shownText = shown.bottomLight ?? []
        print("SHARE \(what): sent \(sent.frames) frames, text changed \(Self.columnDifference(before, shownText)), "
              + "sent against shown \(Self.columnDifference(sent.signature?.bottomLight ?? [], shownText)); "
              + "sent \(sent.signature?.bottomLight ?? []) shown \(shownText)")
        return shown
    }

    /// Nothing shared or shown comes back after it has gone, from frames still on their way.
    private func assertStaysGone(_ ids: [String]) {
        let end = Date().addingTimeInterval(3)
        while Date() < end {
            if let report = controls.report {
                for id in ids {
                    XCTAssertNil(Self.viewer(id, in: report), "A shared window came back after it had gone")
                    XCTAssertFalse(report.sharedWindows?.shared.values.contains { $0.id == id } ?? false, "Sharing came back")
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
    }

    private func shot(_ name: String) {
        print("SHARE_SHOT \(name)")
        sleep(2)
    }

    private func shared(_ key: String) -> Controls.SharedWindows.Shared? { controls.report.flatMap { Self.shared(key, in: $0) } }
    private func viewer(_ id: String) -> Controls.SharedWindows.Viewer? { controls.report.flatMap { Self.viewer(id, in: $0) } }

    private static func shared(_ key: String, in report: Controls.Report) -> Controls.SharedWindows.Shared? {
        report.sharedWindows?.shared[key]
    }

    private static func viewer(_ id: String, in report: Controls.Report) -> Controls.SharedWindows.Viewer? {
        report.sharedWindows?.viewers.first { $0.id == id }
    }

    /// Mean difference of the cells' colors, 0–255.
    private static func difference(_ a: Controls.SharedWindows.Signature, _ b: Controls.SharedWindows.Signature) -> Double {
        guard a.colors.count == b.colors.count, !a.colors.isEmpty else { return 255 }
        let total = zip(a.colors, b.colors).reduce(0) { sum, pair in
            sum + zip(pair.0, pair.1).reduce(0) { $0 + abs($1.0 - $1.1) }
        }
        return Double(total) / Double(a.colors.count * 3)
    }

    /// The input bar's columns past a placeholder's end.
    private static let pastPlaceholder = 7..<23

    /// The most any column differs from the other's, 0–1000.
    private static func columnDifference(_ a: [Int], _ b: [Int]) -> Int {
        guard a.count == b.count, !a.isEmpty else { return 1000 }
        return zip(a, b).map { abs($0 - $1) }.max() ?? 1000
    }

    /// The most of any column in `columns`, 0–1000.
    private static func most(_ columns: [Int], _ range: Range<Int>? = nil) -> Int {
        guard !columns.isEmpty else { return 1000 }
        return (range ?? 0..<columns.count).clamped(to: 0..<columns.count).map { columns[$0] }.max() ?? 1000
    }

    /// Several colors, not one flat color or the backdrop.
    private static func isNotBlank(_ signature: Controls.SharedWindows.Signature) -> Bool {
        let distinct = Set(signature.colors.map { $0.map { $0 / 32 } })
        let bright = signature.colors.filter { ($0.max() ?? 0) - ($0.min() ?? 0) > 80 }
        return distinct.count >= 3 && bright.count >= 4
    }

    /// Shown where it is sent from, under the viewers' root, and the size it is sent.
    private static func placementsMatch(_ sent: [Float], _ shown: [Float]) -> Bool {
        guard sent.count == 9, shown.count == 9 else { return false }
        let rotation = abs(zip(sent[3..<7], shown[3..<7]).reduce(0) { $0 + $1.0 * $1.1 })
        return distance(sent, shown, 0..<3) < 0.002 && rotation > 0.9999 && distance(sent, shown, 7..<9) < 0.002
    }

    private static func distance(_ a: [Float], _ b: [Float], _ range: Range<Int>) -> Float {
        sqrt(range.reduce(0) { $0 + (a[$1] - b[$1]) * (a[$1] - b[$1]) })
    }
}
