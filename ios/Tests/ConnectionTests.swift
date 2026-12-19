import XCTest
@testable import TightbeamTuner

final class ConnectionTests: XCTestCase {
    /// What build 115 saved for a connected device, as it wrote it, with the fields this build dropped.
    private static let savedByBuild115 = #"{"chatServer":"https:\/\/chat.example.test","gateway":"http:\/\/gateway.example.test:11373","sshHost":"host.example.test","sshHostKey":"ssh-ed25519 AAAA","sshPort":22,"sshUser":"tuner","tightbeamPath":"tightbeam","tightbeamUser":"someone else"}"#

    /// An update keeps the connection, with its user, the agent list, Recent and Replies.
    @MainActor
    func testConnectionSavedByAnEarlierBuildKeepsEverything() throws {
        let suiteName = "TunerUpdateTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(Data(Self.savedByBuild115.utf8), forKey: "connection.v1")
        defaults.set(["s_1"], forKey: "recentAgents.v1")
        defaults.set(Data(#"{"schemaVersion":1,"connection":\#(Self.savedByBuild115),"agents":[{"sessionKey":"s_1","displayName":"One","state":"active","currentParent":"s_0","account":{"id":"a","pinned":true}}]}"#.utf8),
                     forKey: "rosterSnapshot.v1")
        // Replies' own record is written here by this build, then given the connection as build 115 saved it.
        let connection = try JSONDecoder().decode(Connection.self, from: Data(Self.savedByBuild115.utf8))
        let before = RepliedFeed(defaults: defaults)
        before.activateConnection(connection)
        before.observePromptStatus(.accepted, sessionKey: "s_1", correlationID: "prompt")
        var replies = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(defaults.data(forKey: "repliedStateSnapshot.v1"))) as? [String: Any])
        replies["connection"] = try JSONSerialization.jsonObject(with: Data(Self.savedByBuild115.utf8))
        defaults.set(try JSONSerialization.data(withJSONObject: replies), forKey: "repliedStateSnapshot.v1")

        let store = TunerStore(defaults: defaults)
        XCTAssertTrue(store.connection.isComplete)
        XCTAssertEqual(store.connection.server?.user, "someone else")
        XCTAssertNil(store.connection.server?.key)
        XCTAssertEqual(store.agents.map(\.id), ["s_1"])
        XCTAssertEqual(store.agents.first?.parent, "s_0")
        XCTAssertEqual(store.agents.first?.pinnedAccountID, "a")
        XCTAssertEqual(store.recentAgents.map(\.id), ["s_1"])
        let feed = RepliedFeed(defaults: defaults)
        feed.activateConnection(store.connection)
        XCTAssertEqual(feed.state.rowIndicator(for: "s_1"), .waiting)
    }

    func testSetupCodeReadsWhatTheServerPrints() {
        func code(_ json: String) -> SetupCode? {
            SetupCode(" \n" + Data(json.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") + "\n")
        }
        XCTAssertEqual(code(#"{"v":1,"server":"https://chat.example","key":"k?>~","later":true}"#)?.key, "k?>~")
        XCTAssertEqual(code(#"{"v":1,"server":"https://chat.example"}"#)?.server.absoluteString, "https://chat.example")
        XCTAssertNil(code(#"{"v":1,"server":"https://chat.example"}"#)?.key)
        XCTAssertNil(code(#"{"v":1,"server":"http://chat.example"}"#))
        XCTAssertNil(code(#"{"v":2,"server":"https://chat.example"}"#))
        XCTAssertNil(SetupCode("https://chat.example"))
    }

    func testChatURLPreservesOpaqueSessionKey() throws {
        let agent = try JSONDecoder().decode(Agent.self, from: Data(#"{"sessionKey":"agent:one s_1 2","displayName":"One","state":"active"}"#.utf8))
        var connection = Connection()
        connection.chatServer = "https://chat.example.test"
        connection.gateway = "https://gateway.example.test"
        let url = try XCTUnwrap(connection.chatURL(for: agent))
        let values = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(values.first { $0.name == "session" }?.value, agent.id)
        XCTAssertEqual(values.first { $0.name == "gateway" }?.value, connection.gateway)
    }

    func testHTTPGatewayFromChatIsAcceptedButChatRequiresHTTPS() throws {
        var connection = Connection()
        connection.chatServer = "https://chat.example.test"
        connection.gateway = "http://gateway.example.test:11373"
        connection.tightbeamUser = "user"
        XCTAssertTrue(connection.isComplete)

        connection.chatServer = "http://chat.example.test"
        XCTAssertFalse(connection.isComplete)
    }

    @MainActor
    func testRosterEventsUpdateSpawnedChangedAndRetiredRowsWithoutRefresh() throws {
        let suiteName = "TunerRosterEvents-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = TunerStore(defaults: defaults)
        store.agents = try JSONDecoder().decode(Roster.self, from: Data(#"{"agents":[{"sessionKey":"agent:existing","displayName":"Existing","archetype":"Coder","harness":"codex","model":"gpt-6"},{"sessionKey":"agent:retire","displayName":"Retire me"}]}"#.utf8)).agents
        store.selectedID = "agent:retire"

        store.applyRosterEvent(try rosterEvent(#"""
        {"type":"change","class":"session.spawned","payload":{"sessionKey":"agent:new","displayName":"New","state":"active","archetype":"Coder","harness":"codex","model":"gpt-6","thinkingLevel":"high"}}
        """#))
        XCTAssertEqual(store.agents.map(\.id), ["agent:existing", "agent:retire", "agent:new"])
        let spawned = try XCTUnwrap(store.agents.first { $0.id == "agent:new" })
        XCTAssertEqual(spawned.effort, "high")
        XCTAssertEqual(spawned.rowDescription, "Coder • gpt-6 high")

        store.applyRosterEvent(try rosterEvent(#"""
        {"type":"change","class":"session.updated","payload":{"sessionKey":"agent:new","displayName":"Renamed","state":"active","archetype":"Reviewer","harness":"codex","model":"gpt-6.1","thinkingLevel":"medium"}}
        """#))
        let renamed = try XCTUnwrap(store.agents.first { $0.id == "agent:new" })
        XCTAssertEqual(renamed.name, "Renamed")
        XCTAssertEqual(renamed.archetype, "Reviewer")
        XCTAssertEqual(renamed.model, "gpt-6.1")
        XCTAssertEqual(renamed.effort, "medium")
        XCTAssertEqual(renamed.rowDescription, "Reviewer • gpt-6.1 medium")

        store.applyRosterEvent(try rosterEvent(#"""
        {"type":"change","class":"session.harness_changed","payload":{"sessionKey":"agent:new","displayName":"Renamed","state":"active","archetype":"Reviewer","harness":"claude","model":"gpt-6.1","thinkingLevel":"low"}}
        """#))
        let harnessChanged = try XCTUnwrap(store.agents.first { $0.id == "agent:new" })
        XCTAssertEqual(harnessChanged.harness, "claude")
        XCTAssertEqual(harnessChanged.effort, "low")
        XCTAssertEqual(harnessChanged.rowDescription, "Reviewer • gpt-6.1 low")

        store.applyRosterEvent(try rosterEvent(#"{"type":"change","class":"session.updated","payload":{"sessionKey":"agent:new","displayName":"Renamed","state":"paused","archetype":"Reviewer","harness":"claude","model":"gpt-6.1"}}"#))
        XCTAssertFalse(store.agents.contains { $0.id == "agent:new" })

        store.applyRosterEvent(try rosterEvent(#"{"type":"change","class":"session.retired","refs":{"sessionKey":"agent:retire"},"payload":{"sessionKey":"agent:retire","state":"retired"}}"#))
        XCTAssertNil(store.selectedID)
        XCTAssertFalse(store.agents.contains { $0.id == "agent:retire" })
        XCTAssertFalse(store.isLoading)
    }

    @MainActor
    func testRemovingRecentPersistsWithoutChangingSelection() throws {
        let suiteName = "TunerRecentTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(["alpha", "beta"], forKey: "recentAgents.v1")

        let store = TunerStore(defaults: defaults)
        store.selectedID = "alpha"
        store.removeRecent("alpha")

        XCTAssertEqual(store.recentIDs, ["beta"])
        XCTAssertEqual(store.selectedID, "alpha")
        XCTAssertEqual(TunerStore(defaults: defaults).recentIDs, ["beta"])
    }

    private func rosterEvent(_ json: String) throws -> RepliedFrame {
        let frame = RepliedFrame.decode(Data(json.utf8))
        guard frame.changesRoster else { throw NSError(domain: "ConnectionTests", code: 1) }
        return frame
    }
}
