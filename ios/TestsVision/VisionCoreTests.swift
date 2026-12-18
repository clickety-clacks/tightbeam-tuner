import Foundation
import Observation
import os
import SwiftUI
import WebKit
import XCTest
@testable import TightbeamTunerVision

@MainActor
final class VisionCoreTests: XCTestCase {
    private func makeDefaults() throws -> (UserDefaults, String) {
        let suite = "TunerVisionTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (defaults, suite)
    }

    private func makeConnection() -> Connection {
        var connection = Connection()
        connection.chatServer = "https://chat.example.test"
        connection.gateway = "https://gateway.example.test"
        connection.sshHost = "server.example.test"
        connection.sshUser = "tester"
        connection.tightbeamUser = "tester"
        return connection
    }

    private func decodeAgent(
        id: String,
        name: String,
        state: String = "active",
        archetype: String? = nil,
        harness: String? = nil,
        model: String? = nil,
        effort: String? = nil
    ) throws -> Agent {
        var payload: [String: Any] = [
            "sessionKey": id,
            "displayName": name,
            "state": state
        ]
        if let archetype { payload["archetype"] = archetype }
        if let harness { payload["harness"] = harness }
        if let model { payload["model"] = model }
        if let effort { payload["effort"] = effort }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try JSONDecoder().decode(Agent.self, from: data)
    }

    private func decodeMessage(_ json: String) throws -> RepliedMessage {
        try JSONDecoder().decode(RepliedMessage.self, from: Data(json.utf8))
    }

    func testSpotlightSearchMatchesWordsAcrossNameAndArchetypeAndRanksExactThenPrefixThenAlpha() throws {
        let agents = [
            try decodeAgent(id: "s_1", name: "Spatial Tuner", archetype: "coder"),
            try decodeAgent(id: "s_2", name: "Tuner", archetype: "exec"),
            try decodeAgent(id: "s_3", name: "Tuner Core", archetype: "coder"),
            try decodeAgent(id: "s_4", name: "Alpha Reviewer", archetype: "tuner"),
            try decodeAgent(id: "s_5", name: "Tuner Retired", state: "retired", archetype: "coder")
        ]

        XCTAssertTrue(SpotlightAgentSearch.matching(agents, query: "").isEmpty)
        XCTAssertTrue(SpotlightAgentSearch.matching(agents, query: "   \n  ").isEmpty)

        // Exact name match ("Tuner") -> prefix match ("Tuner Core") -> remaining alphabetically ("Alpha Reviewer", "Spatial Tuner"); retired excluded.
        let singleWord = SpotlightAgentSearch.matching(agents, query: "tuner")
        XCTAssertEqual(singleWord.map(\.id), ["s_2", "s_3", "s_4", "s_1"])

        // Multi-word matches across both name and archetype.
        let multiWord = SpotlightAgentSearch.matching(agents, query: "tuner coder")
        XCTAssertEqual(multiWord.map(\.id), ["s_1", "s_3"])

        let caseInsensitive = SpotlightAgentSearch.matching(agents, query: "EXEC TUNER")
        XCTAssertEqual(caseInsensitive.map(\.id), ["s_2"])
    }

    /// Typing the start of "https" must not bring up every page ever visited.
    @MainActor
    func testHistoryMatchesTheAddressWithoutItsScheme() throws {
        let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let history = BrowserHistory(fileURL: file)
        let page = try XCTUnwrap(URL(string: "https://example.com/docs"))
        history.record(page, title: "Manual")

        for query in ["h", "https", "https://"] { XCTAssertTrue(history.matching(query).isEmpty, query) }
        for query in ["exam", "docs manual", "https://exam"] {
            XCTAssertEqual(history.matching(query).map(\.url), [page], query)
        }
    }

    func testImmersiveHUDRowDetailsListArchetypeHarnessModelAndThinkingLevel() throws {
        let full = try decodeAgent(id: "a", name: "A", archetype: "coder", harness: "claude", model: "opus", effort: "high")
        XCTAssertEqual(full.immersiveHUDDetails, "coder • claude • opus • high")
        let partial = try decodeAgent(id: "b", name: "B", archetype: " ", harness: "codex", effort: "low")
        XCTAssertEqual(partial.immersiveHUDDetails, "codex • low")
        XCTAssertNil(try decodeAgent(id: "c", name: "C").immersiveHUDDetails)
    }

    func testRepliesOnlyListKeepsOpenWindowsVisibleAndExcludesIdleRecentAgents() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = TunerStore(defaults: defaults)
        let feed = RepliedFeed(defaults: defaults)
        let connection = makeConnection()
        store.connection = connection
        feed.activateConnection(connection)

        let idleAgent = try decodeAgent(id: "agent:idle", name: "Idle Agent", archetype: "coder")
        let openAgent = try decodeAgent(id: "agent:open", name: "Open Agent", archetype: "coder")
        store.agents = [idleAgent, openAgent]

        let model = VisionAppModel(store: store, repliedFeed: feed, defaults: defaults)

        // Opening agents does not add idle agents to Replies (no Recent section).
        model.openAgent(idleAgent)
        model.openAgent(openAgent)
        model.markSharedWindowOpened(openAgent.id)
        XCTAssertNil(model.repliedFeed.shownSessionKey)
        XCTAssertTrue(model.repliesAgents.isEmpty)

        // Prompt submitted for an already-open window keeps it visible in Replies while waiting.
        model.repliedFeed.observePromptStatus(.accepted, sessionKey: openAgent.id, correlationID: "p1")
        XCTAssertEqual(model.repliesAgents.map(\.id), [openAgent.id])
        XCTAssertEqual(model.repliedFeed.state.rowIndicator(for: openAgent.id), .waiting)

        // Assistant reply arrives while the window is open: still visible in Replies!
        let prompt = try decodeMessage(#"{"seq":9,"sessionKey":"agent:open","role":"user","clientMessageId":"p1"}"#)
        model.repliedFeed.apply(.message(prompt), userID: "tester")
        let reply = try decodeMessage(#"{"seq":10,"sessionKey":"agent:open","role":"assistant","turnIncludesHuman":true}"#)
        model.repliedFeed.apply(.message(reply), userID: "tester")
        XCTAssertEqual(model.repliesAgents.map(\.id), [openAgent.id])
        XCTAssertEqual(model.repliedFeed.state.rowIndicator(for: openAgent.id), .reply)

        // Chat URL remains valid even if the agent is removed/retired from the roster.
        store.agents.removeAll { $0.id == openAgent.id }
        let url = try XCTUnwrap(model.chatURL(for: openAgent.id))
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.first(where: { $0.name == "session" })?.value, openAgent.id)
    }

    func testFlameStateLifecycleWorkingAnsweredInteractionAndNextPrompt() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = TunerStore(defaults: defaults)
        let feed = RepliedFeed(defaults: defaults)
        let connection = makeConnection()
        store.connection = connection
        feed.activateConnection(connection)

        let agent = try decodeAgent(id: "agent:flame", name: "Flame Agent", archetype: "coder")
        store.agents = [agent]

        let model = VisionAppModel(store: store, repliedFeed: feed, defaults: defaults)
        model.openAgent(agent)

        // 1. Starts with no flame.
        XCTAssertEqual(model.flameState(for: agent.id), .none)

        // 2. Prompt accepted -> yellow working flame.
        model.repliedFeed.observePromptStatus(.accepted, sessionKey: agent.id, correlationID: "c_1")
        XCTAssertEqual(model.flameState(for: agent.id), .working)

        // 3. Assistant replies -> green answered flame.
        let userMsg1 = try decodeMessage(#"{"seq":1,"sessionKey":"agent:flame","role":"user","clientMessageId":"c_1"}"#)
        let reply1 = try decodeMessage(#"{"seq":2,"sessionKey":"agent:flame","role":"assistant","turnIncludesHuman":true}"#)
        model.repliedFeed.apply(.message(userMsg1), userID: "tester")
        model.repliedFeed.apply(.message(reply1), userID: "tester")
        XCTAssertEqual(model.flameState(for: agent.id), .answered)

        // 4. User interacts with the chat window -> green flame clears to .none.
        model.recordWindowInteraction(for: agent.id)
        XCTAssertEqual(model.flameState(for: agent.id), .none)
        XCTAssertTrue(model.repliesAgents.isEmpty)

        // 5. User submits a follow-up prompt -> yellow working flame returns.
        model.repliedFeed.observePromptStatus(.accepted, sessionKey: agent.id, correlationID: "c_2")
        XCTAssertEqual(model.flameState(for: agent.id), .working)

        // 6. If that prompt fails -> flame clears back to .none.
        model.repliedFeed.observePromptStatus(.failed("network"), sessionKey: agent.id, correlationID: "c_2")
        XCTAssertEqual(model.flameState(for: agent.id), .none)
    }

    func testSharedAndImmersiveWindowTrackingPreservesOpenChatsAcrossTransition() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = TunerStore(defaults: defaults)
        let feed = RepliedFeed(defaults: defaults)
        let agentA = try decodeAgent(id: "agent:a", name: "Agent A")
        let agentB = try decodeAgent(id: "agent:b", name: "Agent B")
        store.agents = [agentA, agentB]

        let model = VisionAppModel(store: store, repliedFeed: feed, defaults: defaults)
        model.openAgent(agentA)
        model.openAgent(agentB)
        model.openAgent(agentA) // duplicate open keeps single entry
        XCTAssertEqual(model.openChatIDs, ["agent:a", "agent:b"])
        XCTAssertEqual(model.pendingFocusAgentID, "agent:a")

        // Immersive puts the chat used last in front, whichever was opened last.
        XCTAssertEqual(model.openChatIDsByRecentUse, ["agent:a", "agent:b"])
        model.recordWindowInteraction(for: "agent:b")
        XCTAssertEqual(model.openChatIDsByRecentUse, ["agent:b", "agent:a"])

        // Entering Immersive suppresses shared window disappearance from wiping openChatIDs.
        model.beginEnteringImmersive()
        XCTAssertFalse(model.takeSharedWindowRestore())
        model.finishEnteringImmersive()
        model.markSharedWindowClosed("agent:a")
        model.markSharedWindowClosed("agent:b")
        XCTAssertEqual(model.openChatIDs, ["agent:a", "agent:b"])

        // Closing explicitly inside Immersive removes the window.
        model.closeChatWindow(for: "agent:b")
        XCTAssertEqual(model.openChatIDs, ["agent:a"])

        // The Shared Space windows are restored once per visit, however the space ended.
        XCTAssertNil(model.takeNextChatToRestore())
        XCTAssertTrue(model.takeSharedWindowRestore())
        XCTAssertFalse(model.takeSharedWindowRestore())
        XCTAssertEqual(model.takeNextChatToRestore(), "agent:a")
        XCTAssertNil(model.takeNextChatToRestore())

        // Exiting Immersive restores normal Shared Space close tracking.
        model.beginExitingImmersive()
        model.finishExitingImmersive(model.immersiveVisit)
        model.markSharedWindowClosed("agent:a")
        XCTAssertTrue(model.openChatIDs.isEmpty)
    }

    func testInteractionLeavesReplyStateAloneUnlessAReplyIsUnread() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let feed = RepliedFeed(defaults: defaults)
        feed.activateConnection(makeConnection())
        let model = VisionAppModel(store: TunerStore(defaults: defaults), repliedFeed: feed, defaults: defaults)

        func interactionRedraws() -> Bool {
            let changed = OSAllocatedUnfairLock(initialState: false)
            withObservationTracking { _ = feed.state } onChange: { changed.withLock { $0 = true } }
            model.recordWindowInteraction(for: "agent:a")
            return changed.withLock { $0 }
        }

        XCTAssertFalse(interactionRedraws())

        // A reply that arrives while another prompt is pending is still read by interacting.
        feed.observePromptStatus(.accepted, sessionKey: "agent:a", correlationID: "p1")
        XCTAssertFalse(interactionRedraws())
        feed.apply(.message(try decodeMessage(#"{"seq":5,"sessionKey":"agent:a","role":"user","clientMessageId":"p1"}"#)), userID: "tester")
        feed.apply(.message(try decodeMessage(#"{"seq":4,"sessionKey":"agent:a","role":"assistant","turnIncludesHuman":true}"#)), userID: "tester")
        XCTAssertEqual(model.flameState(for: "agent:a"), .working)
        XCTAssertTrue(interactionRedraws())
        XCTAssertFalse(interactionRedraws())
        feed.observePromptStatus(.failed("network"), sessionKey: "agent:a", correlationID: "p1")
        XCTAssertEqual(model.flameState(for: "agent:a"), .none)
    }

    func testChatPageIsReleasedWhenItsViewGoesAway() async throws {
        let url = try XCTUnwrap(URL(string: "https://chat.example.test/"))
        let bridge = ChatHostBridge(chatURL: url)
        let window = try makeWindow()
        window.rootViewController = UIHostingController(rootView: ChatWebView(url: url, reloadToken: 0, bridge: bridge))
        window.isHidden = false
        try await waitUntil { bridge.webView != nil }

        window.rootViewController = UIViewController()
        try await waitUntil { bridge.webView == nil }
    }

    /// Command-plus, Command-minus and Command-0 change the zoom of every open chat page together
    /// and keep it for pages opened later. The visionOS simulator drops the Command key, so the
    /// keys themselves are tested on iPad (ChatZoomKeyUITests).
    func testKeyboardZoomReachesEveryOpenChatPageAndIsKept() async throws {
        UserDefaults.standard.removeObject(forKey: "chatPageZoom")
        defer { UserDefaults.standard.removeObject(forKey: "chatPageZoom") }
        var pages: [WKWebView] = []
        var windows: [UIWindow] = []
        for name in ["one", "two"] {
            let url = try XCTUnwrap(URL(string: "https://chat.example.test/\(name)"))
            let bridge = ChatHostBridge(chatURL: url)
            let window = try makeWindow()
            window.rootViewController = UIHostingController(rootView: ChatWebView(url: url, reloadToken: 0, bridge: bridge))
            window.isHidden = false
            windows.append(window)
            try await waitUntil { bridge.webView != nil }
            pages.append(try XCTUnwrap(bridge.webView))
        }
        XCTAssertEqual(pages.map(\.pageZoom), [1, 1])

        ChatWebView.Coordinator.changePageZoom(.zoomIn)
        XCTAssertEqual(pages.map(\.pageZoom), [1.05, 1.05])
        ChatWebView.Coordinator.changePageZoom(.zoomOut)
        ChatWebView.Coordinator.changePageZoom(.zoomOut)
        XCTAssertEqual(pages.map(\.pageZoom), [0.95, 0.95])
        ChatWebView.Coordinator.changePageZoom(.actualSize)
        XCTAssertEqual(pages.map(\.pageZoom), [1, 1])

        // The steps stop at the pinch's range.
        for _ in 0..<30 { ChatWebView.Coordinator.changePageZoom(.zoomIn) }
        XCTAssertEqual(pages.map(\.pageZoom), [2, 2])
        for _ in 0..<30 { ChatWebView.Coordinator.changePageZoom(.zoomOut) }
        XCTAssertEqual(pages.map(\.pageZoom), [0.7, 0.7])

        // A chat opened later starts at the kept size.
        let url = try XCTUnwrap(URL(string: "https://chat.example.test/three"))
        let bridge = ChatHostBridge(chatURL: url)
        let window = try makeWindow()
        window.rootViewController = UIHostingController(rootView: ChatWebView(url: url, reloadToken: 0, bridge: bridge))
        window.isHidden = false
        try await waitUntil { bridge.webView != nil }
        XCTAssertEqual(bridge.webView?.pageZoom, 0.7)
        windows.forEach { $0.rootViewController = UIViewController() }
        window.rootViewController = UIViewController()
    }

    func testPageHoldsChatsOwnReadUntilTheChatIsUsed() async throws {
        let url = try XCTUnwrap(URL(string: "https://chat.example.test/"))
        let bridge = ChatHostBridge(chatURL: url)
        let window = try makeWindow()
        window.rootViewController = UIHostingController(
            rootView: ChatWebView(url: url, reloadToken: 0, bridge: bridge, onUserInteraction: {}))
        window.isHidden = false
        try await waitUntil { bridge.webView != nil }
        let page = try XCTUnwrap(bridge.webView)
        page.stopLoading()
        page.loadHTMLString("<p id=loaded>Chat</p>", baseURL: url)
        try await waitUntil { await Self.value("!!document.getElementById('loaded')", in: page) }

        _ = try await page.evaluateJavaScript("""
            window.settled = {};
            for (const verb of ['post', 'read-marker-set']) {
              const note = () => { window.settled[verb] = true; };
              fetch('data:,', { method: 'POST', body: JSON.stringify({ verb }) }).then(note, note);
            }
            true
            """)
        try await waitUntil { await Self.value("!!settled['post']", in: page) }
        try await Task.sleep(for: .milliseconds(300))
        let sentEarly = await Self.value("!!settled['read-marker-set']", in: page)
        XCTAssertFalse(sentEarly)

        _ = try? await page.evaluateJavaScript(ChatWebView.releaseReadsScript)
        try await waitUntil { await Self.value("!!settled['read-marker-set']", in: page) }
    }

    /// A Shared Space browser window that goes to the background and comes back shows the same
    /// page its controls drive: the page the model hands to the window bar and the Immersive panel.
    func testBrowserWindowKeepsItsPageThroughTheBackground() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = VisionAppModel(store: TunerStore(defaults: defaults), repliedFeed: RepliedFeed(defaults: defaults),
                                   defaults: defaults)
        let request = model.openBrowser(try XCTUnwrap(URL(string: "https://browser.example.test/")))
        func scene(_ phase: ScenePhase) -> some View {
            VisionBrowserSceneView(model: model, request: request).environment(\.scenePhase, phase)
        }
        let window = try makeWindow()
        let host = UIHostingController(rootView: scene(.active))
        window.rootViewController = host
        window.isHidden = false
        defer { window.rootViewController = UIViewController() }
        func shownWebView() -> WKWebView? {
            func find(_ view: UIView) -> WKWebView? {
                (view as? WKWebView) ?? view.subviews.lazy.compactMap(find).first
            }
            return find(window)
        }
        try await waitUntil { shownWebView() != nil }
        let shown = try XCTUnwrap(shownWebView())
        XCTAssertTrue(shown === model.browserPage(for: request).webView)

        // In the background the window counts as closed, as chat windows do.
        host.rootView = scene(.background)
        try await waitUntil { model.openBrowsers.isEmpty }

        host.rootView = scene(.active)
        try await waitUntil { model.openBrowsers.map(\.id) == [request.id] }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(shownWebView() === shown, "The window kept its page")
        XCTAssertTrue(model.browserPage(for: request).webView === shown,
                      "The page the window bar and Immersive panel use is the page on screen")
    }

    private static func value(_ script: String, in page: WKWebView) async -> Bool {
        (try? await page.evaluateJavaScript(script)) as? Bool ?? false
    }

    private func makeWindow() throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        return UIWindow(windowScene: scene)
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<100 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("Timed out")
    }
}
