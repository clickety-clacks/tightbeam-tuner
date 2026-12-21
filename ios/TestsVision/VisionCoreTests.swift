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

    func testSceneChatActivityKeepsEventsAcrossSamplesAndBridgeRebinding() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let feed = RepliedFeed(defaults: defaults)
        let model = VisionAppModel(store: TunerStore(defaults: defaults), repliedFeed: feed, defaults: defaults)
        feed.activateConnection(makeConnection())
        let key = "agent:telemetry"
        model.openChatIDs = [key]
        let url = try XCTUnwrap(URL(string: "http://localhost/chat"))
        func bridge(_ lifetime: String) -> ChatHostBridge {
            let bridge = ChatHostBridge(chatURL: url, outgoingObserver: {
                feed.observePromptStatus($0.status, sessionKey: $0.sessionKey, correlationID: $0.correlationId)
            })
            bridge.promptSubmitted = { feed.observeNativeSubmission(to: $0) }
            bridge.handle(type: "ready", event: ["version": 1, "sessionKey": key, "lifetimeId": lifetime])
            return bridge
        }
        func activity() throws -> SceneWindowActivity {
            try XCTUnwrap(model.sceneWindowActivitySnapshot().values[key])
        }
        func message(_ seq: Int, _ role: String, prompt: String? = nil) throws {
            var row: [String: Any] = ["seq": seq, "sessionKey": key, "role": role, "turnIncludesHuman": true]
            row["clientMessageId"] = prompt
            let payload = try JSONSerialization.data(withJSONObject: row)
            feed.apply(.message(try JSONDecoder().decode(RepliedMessage.self, from: payload)), userID: "fixture")
        }
        func accept(_ bridge: ChatHostBridge, lifetime: String, id: String, seq: Int) throws {
            try message(seq, "user", prompt: id)
            bridge.handle(type: "accepted", event: ["correlationId": id, "lifetimeId": lifetime, "attempt": 1])
            bridge.handle(type: "delivered", event: ["correlationId": id, "lifetimeId": lifetime, "attempt": 1])
        }

        let first = bridge("first")
        model.bindSceneChat(first, window: key)
        XCTAssertEqual(try activity().mode, "idle")
        var delivered = SceneWindowActivityDelivery()
        let initial = model.sceneWindowActivitySnapshot()
        XCTAssertNotNil(delivered.delta(for: initial))
        for _ in 0..<20 {
            let unchanged = model.sceneWindowActivitySnapshot()
            XCTAssertEqual(unchanged.revision, initial.revision)
            XCTAssertNil(delivered.delta(for: unchanged))
        }
        first.send("first prompt")
        XCTAssertEqual(try activity().mode, "sending")
        XCTAssertEqual(try activity().submissionSequence, 1)
        let firstID = try XCTUnwrap(first.outgoing?.correlationId)
        try accept(first, lifetime: "first", id: firstID, seq: 11)
        XCTAssertEqual(try activity().mode, "awaitingReply")

        // The reply feed receives background messages even when this window isn't the shown chat.
        feed.updateShownSessionKey("agent:other")
        try message(12, "assistant")
        XCTAssertEqual(try activity().mode, "unread")
        XCTAssertEqual(try activity().replySequence, 12)
        XCTAssertEqual(try activity().unread, true)
        feed.markOpened(key)

        let second = bridge("second")
        model.bindSceneChat(second, window: key)
        model.unbindSceneChat(first, window: key)
        first.pageEnded()
        XCTAssertEqual(try activity().mode, "idle")
        second.send("second prompt")
        let secondID = try XCTUnwrap(second.outgoing?.correlationId)
        try accept(second, lifetime: "second", id: secondID, seq: 13)
        try message(14, "assistant")
        feed.markOpened(key)
        // A scene sampling only now still sees both new event markers.
        let sampled = try activity()
        XCTAssertEqual(sampled.mode, "idle")
        XCTAssertEqual(sampled.submissionSequence, 2)
        XCTAssertEqual(sampled.promptSequence, 13)
        XCTAssertEqual(sampled.replySequence, 14)
        let newest = model.sceneWindowActivitySnapshot()
        let skippedDelta = try XCTUnwrap(delivered.delta(for: newest))
        let updates = try JSONDecoder().decode([String: SceneWindowActivity].self, from: skippedDelta)
        XCTAssertEqual(updates, [key: sampled])
        XCTAssertNil(delivered.delta(for: newest))
        var reloaded = SceneWindowActivityDelivery()
        let reloadedDelta = try XCTUnwrap(reloaded.delta(for: newest))
        XCTAssertEqual(try JSONDecoder().decode([String: SceneWindowActivity].self, from: reloadedDelta), updates)
        try message(12, "assistant")
        XCTAssertEqual(try activity().replySequence, 14)
        XCTAssertNil(delivered.delta(for: model.sceneWindowActivitySnapshot()))
        second.handle(type: "connection", event: ["version": 1, "lifetimeId": "second", "state": "disconnected"])
        XCTAssertEqual(try activity().mode, "disconnected")
        second.pageEnded()
        XCTAssertEqual(try activity().mode, "error")
        model.closeChatWindow(for: key)
        let closed = model.sceneWindowActivitySnapshot()
        XCTAssertNil(closed.values[key])
        let removal = try XCTUnwrap(delivered.delta(for: closed))
        XCTAssertTrue((try JSONSerialization.jsonObject(with: removal) as? [String: Any])?[key] is NSNull)
        model.openChatIDs = [key]
        XCTAssertEqual(try activity().mode, "unknown")
        XCTAssertEqual(try activity().replySequence, 14)
        var reconnection = makeConnection()
        reconnection.tightbeamUser = "other"
        feed.activateConnection(reconnection)
        let reset = try activity()
        XCTAssertNil(reset.promptSequence)
        XCTAssertNil(reset.replySequence)
        XCTAssertNil(reset.submissionSequence)
    }

    /// Entering Immersive floats the chat on the right beside those left there before; leaving
    /// brings back one window showing what was used last in Immersive.
    func testOneWindowAndImmersiveTradeTheChatInUse() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = TunerStore(defaults: defaults)
        store.connection = makeConnection()
        let agentA = try decodeAgent(id: "agent:a", name: "Agent A")
        let agentB = try decodeAgent(id: "agent:b", name: "Agent B")
        let agentC = try decodeAgent(id: "agent:c", name: "Agent C")
        store.agents = [agentA, agentB, agentC]
        let model = VisionAppModel(store: store, repliedFeed: RepliedFeed(defaults: defaults), defaults: defaults)

        // Choosing chats outside Immersive floats nothing.
        model.chooseChat(agentA.id)
        XCTAssertTrue(model.openWindowKeys.isEmpty)
        XCTAssertFalse(model.takeWindowReturn(from: model.immersiveVisit), "No visit to come back from")

        XCTAssertTrue(model.didEnterImmersive(visit: try XCTUnwrap(model.prepareToEnterImmersive()), opened: true))
        XCTAssertEqual(model.openChatIDs, [agentA.id])
        model.openAgent(agentB)
        model.openAgent(agentC)
        model.recordWindowInteraction(for: agentB.id)

        // The window comes back once, showing the chat used last.
        XCTAssertTrue(model.takeWindowReturn(from: model.immersiveVisit))
        XCTAssertFalse(model.takeWindowReturn(from: model.immersiveVisit))
        XCTAssertFalse(model.isImmersiveActive)
        XCTAssertEqual(store.selectedID, agentB.id)

        // Choosing another chat outside closes nothing in Immersive, and it joins them, in front.
        store.selectedID = agentA.id
        model.closeChatWindow(for: agentA.id)
        XCTAssertTrue(model.didEnterImmersive(visit: try XCTUnwrap(model.prepareToEnterImmersive()), opened: true))
        XCTAssertEqual(Set(model.openChatIDs), [agentA.id, agentB.id, agentC.id])
        XCTAssertEqual(model.openWindowKeysByRecentUse.first, agentA.id)

        // The first visit's late end leaves the second one alone.
        XCTAssertFalse(model.takeWindowReturn(from: model.immersiveVisit - 1))
        XCTAssertTrue(model.isImmersiveActive)

        // With nothing left open, the chat chosen before stays.
        for id in model.openChatIDs { model.closeChatWindow(for: id) }
        XCTAssertTrue(model.takeWindowReturn(from: model.immersiveVisit))
        XCTAssertEqual(store.selectedID, agentA.id)

        // A visit that ends while the space is still opening, as when the Digital Crown is pressed
        // then, leaves the window open however late the system says the space opened.
        let cut = try XCTUnwrap(model.prepareToEnterImmersive())
        model.isImmersiveActive = true
        XCTAssertFalse(model.takeWindowReturn(from: cut), "The window never closed")
        XCTAssertFalse(model.didEnterImmersive(visit: cut, opened: true))
        XCTAssertFalse(model.isImmersiveActive)
        XCTAssertFalse(model.isWindowClosedForImmersive)

        // The button works again as that visit ends, and a late answer about it leaves the next alone.
        let late = try XCTUnwrap(model.prepareToEnterImmersive())
        XCTAssertFalse(model.takeWindowReturn(from: late))
        XCTAssertFalse(model.isOpeningImmersive)
        let next = try XCTUnwrap(model.prepareToEnterImmersive())
        XCTAssertFalse(model.didEnterImmersive(visit: late, opened: true))
        XCTAssertTrue(model.isOpeningImmersive)
        XCTAssertFalse(model.takeWindowReturn(from: next))

        // Neither does a space that did not open, and the button works again.
        XCTAssertFalse(model.didEnterImmersive(visit: try XCTUnwrap(model.prepareToEnterImmersive()), opened: false))
        XCTAssertFalse(model.isImmersiveActive)

        // A second tap while the space is opening, before or after it is there, changes nothing.
        let visit = try XCTUnwrap(model.prepareToEnterImmersive())
        XCTAssertNil(model.prepareToEnterImmersive())
        model.isImmersiveActive = true
        XCTAssertNil(model.prepareToEnterImmersive())
        XCTAssertTrue(model.didEnterImmersive(visit: visit, opened: true))
        XCTAssertNil(model.prepareToEnterImmersive())
        XCTAssertTrue(model.isWindowClosedForImmersive)

        // An agent opened and closed there does not replace the chat the window had.
        model.openAgent(agentB)
        for id in model.openChatIDs { model.closeChatWindow(for: id) }
        XCTAssertTrue(model.takeWindowReturn(from: visit))
        XCTAssertEqual(store.selectedID, agentA.id)

        // Nor a page it had, and no agent is left chosen in the list, where choosing it again
        // would do nothing.
        let page = model.openBrowser(try XCTUnwrap(URL(string: "https://example.com")))
        XCTAssertTrue(model.didEnterImmersive(visit: try XCTUnwrap(model.prepareToEnterImmersive()), opened: true))
        model.openAgent(agentB)
        for id in model.openChatIDs { model.closeChatWindow(for: id) }
        model.closeBrowser(page.windowKey)
        XCTAssertTrue(model.takeWindowReturn(from: model.immersiveVisit))
        XCTAssertEqual(model.shownPage, page)
        XCTAssertNil(store.selectedID)
    }

    /// Quitting Tuner in the Immersive Space can end the space first. The window never comes back
    /// then, so the next launch still goes back in; after leaving with the window back, it does not.
    /// A UI test can only end the app at once.
    func testQuittingInImmersiveGoesBackIntoIt() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        func launch() -> VisionAppModel {
            VisionAppModel(store: TunerStore(defaults: defaults), repliedFeed: RepliedFeed(defaults: defaults), defaults: defaults)
        }
        func saved() async { for _ in 0..<10 { await Task.yield() } }

        var model = launch()
        XCTAssertFalse(model.windowAppeared(), "A first launch")
        XCTAssertTrue(model.didEnterImmersive(visit: try XCTUnwrap(model.prepareToEnterImmersive()), opened: true))
        let page = model.openBrowser(try XCTUnwrap(URL(string: "https://example.com")))
        XCTAssertTrue(model.takeWindowReturn(from: model.immersiveVisit))
        await saved()

        model = launch()
        XCTAssertTrue(model.windowAppeared(), "Quit in Immersive")
        XCTAssertEqual(model.openBrowsers, [page])
        let resumed = try XCTUnwrap(model.prepareToEnterImmersive(resuming: true))
        XCTAssertFalse(model.windowAppeared(), "Only once")
        XCTAssertTrue(model.didEnterImmersive(visit: resumed, opened: true))
        XCTAssertTrue(model.takeWindowReturn(from: model.immersiveVisit))
        XCTAssertFalse(model.windowAppeared())
        await saved()

        model = launch()
        XCTAssertFalse(model.windowAppeared(), "Quit outside")
        XCTAssertEqual(model.openBrowsers, [page])
        XCTAssertEqual(model.shownPage, page)

        // Going back in is refused: the window stays, with everything still open for Immersive, and
        // the next launch stays outside.
        XCTAssertTrue(model.didEnterImmersive(visit: try XCTUnwrap(model.prepareToEnterImmersive()), opened: true))
        await saved()
        model = launch()
        XCTAssertTrue(model.windowAppeared(), "Quit in Immersive")
        XCTAssertFalse(model.didEnterImmersive(visit: try XCTUnwrap(model.prepareToEnterImmersive(resuming: true)), opened: false))
        XCTAssertFalse(model.isWindowClosedForImmersive)
        XCTAssertFalse(model.isOpeningImmersive)
        XCTAssertEqual(model.openBrowsers, [page])
        XCTAssertEqual(model.shownPage, page)
        await saved()
        model = launch()
        XCTAssertFalse(model.windowAppeared(), "Was refused")
        XCTAssertEqual(model.openBrowsers, [page])
    }

    /// The window is in front for a moment on the way back into the Immersive Space. Replies that came
    /// while Tuner was closed arrive then, and its chat's are not read: they show a green flame. If
    /// the space does not open, the window shows its chat as usual and reads its replies.
    func testRepliesStayUnreadOnTheWayBackIntoImmersive() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var connection = Connection()
        connection.chatServer = "https://chat.example.test"
        connection.gateway = "https://gateway.example.test"
        let agent = try JSONDecoder().decode(Agent.self, from: Data(#"{"sessionKey":"agent:a","displayName":"A","state":"active"}"#.utf8))
        func launch() -> VisionAppModel {
            let store = TunerStore(defaults: defaults)
            store.connection = connection
            store.agents = [agent]
            return VisionAppModel(store: store, repliedFeed: RepliedFeed(defaults: defaults), defaults: defaults)
        }
        // The window, in front, tells the feed which chat it shows, and then a reply arrives.
        func reply(in model: VisionAppModel) throws -> ChatFlameState {
            model.repliedFeed.updateShownSessionKey(model.shownChatID(windowInFront: true))
            for json in [
                #"{"seq":1,"sessionKey":"agent:a","role":"user","clientMessageId":"p"}"#,
                #"{"seq":2,"sessionKey":"agent:a","role":"assistant","turnIncludesHuman":true}"#,
            ] {
                model.repliedFeed.apply(.message(try JSONDecoder().decode(RepliedMessage.self, from: Data(json.utf8))), userID: "tester")
            }
            return model.flameState(for: agent.id)
        }

        let first = launch()
        first.store.selectedID = agent.id
        XCTAssertEqual(first.shownChatID(windowInFront: true), agent.id)
        XCTAssertTrue(first.didEnterImmersive(visit: try XCTUnwrap(first.prepareToEnterImmersive()), opened: true))
        for _ in 0..<10 { await Task.yield() }

        let due = launch()
        XCTAssertEqual(due.store.selectedID, agent.id)
        XCTAssertEqual(try reply(in: due), .answered, "A return is due")

        let opening = launch()
        XCTAssertTrue(opening.windowAppeared())
        let visit = try XCTUnwrap(opening.prepareToEnterImmersive(resuming: true))
        XCTAssertEqual(try reply(in: opening), .answered, "Immersive is opening")
        XCTAssertFalse(opening.didEnterImmersive(visit: visit, opened: false))
        XCTAssertEqual(opening.shownChatID(windowInFront: true), agent.id)

        let refused = launch()
        XCTAssertTrue(refused.windowAppeared())
        XCTAssertFalse(refused.didEnterImmersive(visit: try XCTUnwrap(refused.prepareToEnterImmersive(resuming: true)), opened: false))
        XCTAssertEqual(try reply(in: refused), .none, "The window shows the chat")
    }

    /// Chats of the old server cannot open on a new one, so they are gone, also after a relaunch. A
    /// change to how the same server is reached keeps them.
    func testChangingTheServerClosesItsFloatingChats() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        func launch() -> VisionAppModel {
            VisionAppModel(store: TunerStore(defaults: defaults), repliedFeed: RepliedFeed(defaults: defaults), defaults: defaults)
        }
        var model = launch()
        model.isImmersiveActive = true
        model.openAgent(id: "agent:a")
        model.openAgent(id: "agent:b")
        let page = model.openBrowser(try XCTUnwrap(URL(string: "https://example.com")))

        var old = Connection()
        old.gateway = "https://old.example.com"
        var new = old
        model.connectionChanged(from: old, to: new)
        XCTAssertEqual(model.openChatIDs, ["agent:a", "agent:b"])

        new.gateway = "https://new.example.com"
        model.connectionChanged(from: old, to: new)
        XCTAssertEqual(model.openChatIDs, [])
        XCTAssertEqual(model.openBrowsers, [page])
        for _ in 0..<10 { await Task.yield() }
        model = launch()
        XCTAssertEqual(model.openChatIDs, [])
        XCTAssertEqual(model.openBrowsers, [page])
    }

    /// A typed address shows on the right outside Immersive, becomes a panel on entering, and comes
    /// back on the right with its history when it was used last.
    func testPageMovesBetweenTheWindowAndImmersive() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TunerStore(defaults: defaults)
        store.connection = makeConnection()
        let agent = try decodeAgent(id: "agent:a", name: "Agent A")
        store.agents = [agent]
        let model = VisionAppModel(store: store, repliedFeed: RepliedFeed(defaults: defaults), defaults: defaults)
        store.selectedID = agent.id

        let first = model.openBrowser(try XCTUnwrap(URL(string: "https://example.com/one")))
        XCTAssertEqual(model.shownPage?.id, first.id)
        XCTAssertNil(store.selectedID)
        XCTAssertTrue(model.openBrowsers.isEmpty)

        // A second address takes its place on the right, and both stay open.
        let page = model.browserPage(for: first)
        let second = model.openBrowser(try XCTUnwrap(URL(string: "https://example.com/two")))
        XCTAssertTrue(model.browserPage(for: first) === page)
        XCTAssertEqual(model.listedPages.map(\.request.id), [first.id, second.id])

        let shown = model.browserPage(for: second)
        XCTAssertTrue(model.didEnterImmersive(visit: try XCTUnwrap(model.prepareToEnterImmersive()), opened: true))
        XCTAssertEqual(model.openBrowsers.map(\.id), [second.id])
        XCTAssertTrue(model.browserPage(for: second) === shown)

        XCTAssertTrue(model.takeWindowReturn(from: model.immersiveVisit))
        XCTAssertEqual(model.shownPage?.id, second.id)
        XCTAssertTrue(model.browserPage(for: second) === shown)

        // Choosing a chat takes the right side back; the pages stay open.
        // The choice also puts the agent first in Recent and reads its reply.
        let other = try decodeAgent(id: "agent:b", name: "Agent B")
        store.agents.append(other)
        store.select(other)
        store.selectedID = nil
        let prompt = try decodeMessage(#"{"seq":9,"sessionKey":"agent:a","role":"user","clientMessageId":"p1"}"#)
        let reply = try decodeMessage(#"{"seq":10,"sessionKey":"agent:a","role":"assistant","turnIncludesHuman":true}"#)
        model.repliedFeed.apply(.message(prompt), userID: "tester")
        model.repliedFeed.apply(.message(reply), userID: "tester")
        XCTAssertTrue(model.repliedFeed.state.hasUnreadReply(agent.id))
        model.chooseChat(agent.id)
        XCTAssertNil(model.shownPage)
        XCTAssertEqual(store.selectedID, agent.id)
        XCTAssertEqual(store.recentIDs, [agent.id, other.id])
        XCTAssertFalse(model.repliedFeed.state.hasUnreadReply(agent.id))
        XCTAssertTrue(model.browserPage(for: second) === shown)
        model.closeBrowser(second.windowKey)
        XCTAssertTrue(model.openBrowsers.isEmpty)
        XCTAssertEqual(model.listedPages.map(\.request.id), [first.id, second.id])
        model.closeWindowPage(second.windowKey)
        XCTAssertEqual(model.listedPages.map(\.request.id), [first.id])
        XCTAssertFalse(model.browserPage(for: second) === shown)
    }

    /// The pages open in the window come back, each with its zoom, and so does the one page an
    /// earlier build saved.
    func testWindowPagesComeBackAlsoFromAnEarlierBuild() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        func launch() -> VisionAppModel {
            VisionAppModel(store: TunerStore(defaults: defaults), repliedFeed: RepliedFeed(defaults: defaults), defaults: defaults)
        }
        // As build 122 saved it.
        let id = UUID()
        defaults.set(Data(#"""
            {"chats":[],"chatNames":{},"pages":[],"useOrder":[],"isImmersive":false,
             "shownPage":{"request":{"id":"\#(id.uuidString)","url":"https://example.com/opened"},"url":"https://example.com/followed"}}
            """#.utf8), forKey: "openEnvironment.v1")
        var model = launch()
        XCTAssertEqual(model.shownPage?.id, id)
        XCTAssertEqual(model.listedPages.map(\.url.path), ["/followed"])

        let second = model.openBrowser(try XCTUnwrap(URL(string: "https://example.com/two")))
        model.browserPage(for: second).changeZoom(.zoomIn)
        model.showPage(try XCTUnwrap(model.windowPages.first))
        model.noteChatUse("any")
        model = launch()
        XCTAssertEqual(model.shownPage?.id, id)
        XCTAssertEqual(model.listedPages.map(\.url.path), ["/followed", "/two"])
        XCTAssertEqual(model.browserPage(for: second).zoom, 1.05)
        XCTAssertTrue(model.openBrowsers.isEmpty)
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
        func shownZooms() -> [Double] { pages.map(shownZoom) }
        XCTAssertEqual(shownZooms(), [1, 1])

        ChatWebView.Coordinator.changePageZoom(.zoomIn)
        XCTAssertEqual(shownZooms(), [1.05, 1.05])
        ChatWebView.Coordinator.changePageZoom(.zoomOut)
        ChatWebView.Coordinator.changePageZoom(.zoomOut)
        XCTAssertEqual(shownZooms(), [0.95, 0.95])
        ChatWebView.Coordinator.changePageZoom(.actualSize)
        XCTAssertEqual(shownZooms(), [1, 1])

        // The steps stop at the pinch's range.
        for _ in 0..<30 { ChatWebView.Coordinator.changePageZoom(.zoomIn) }
        XCTAssertEqual(shownZooms(), [2, 2])
        for _ in 0..<30 { ChatWebView.Coordinator.changePageZoom(.zoomOut) }
        XCTAssertEqual(shownZooms(), [0.7, 0.7])

        // A chat opened later starts at the kept size.
        let url = try XCTUnwrap(URL(string: "https://chat.example.test/three"))
        let bridge = ChatHostBridge(chatURL: url)
        let window = try makeWindow()
        window.rootViewController = UIHostingController(rootView: ChatWebView(url: url, reloadToken: 0, bridge: bridge))
        window.isHidden = false
        try await waitUntil { bridge.webView != nil }
        XCTAssertEqual(shownZoom(try XCTUnwrap(bridge.webView)), 0.7)
        windows.forEach { $0.rootViewController = UIViewController() }
        window.rootViewController = UIViewController()
    }

    /// How many times its usual size a chat page is drawn.
    private func shownZoom(_ page: WKWebView) -> Double {
        page.superview?.superview?.layoutIfNeeded()
        return page.convert(CGRect(x: 0, y: 0, width: 100, height: 100), to: nil).width / 100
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
