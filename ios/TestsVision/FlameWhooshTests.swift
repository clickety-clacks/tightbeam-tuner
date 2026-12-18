import AVFoundation
import Foundation
import RealityKit
import XCTest
@testable import TightbeamTunerVision

/// A chat window catching fire whooshes once, from that window's own entity.
@MainActor
final class FlameWhooshTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suite = "FlameWhooshTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() async throws {
        defaults?.removePersistentDomain(forName: suite)
    }

    private func makeModel(agentIDs: [String]) throws -> VisionAppModel {
        let store = TunerStore(defaults: defaults)
        let feed = RepliedFeed(defaults: defaults)
        var connection = Connection()
        connection.chatServer = "https://chat.example.test"
        connection.gateway = "https://gateway.example.test"
        connection.sshHost = "server.example.test"
        connection.sshUser = "tester"
        connection.tightbeamUser = "tester"
        store.connection = connection
        feed.activateConnection(connection)
        store.agents = try agentIDs.map { id in
            let payload = ["sessionKey": id, "displayName": id, "state": "active"]
            return try JSONDecoder().decode(Agent.self, from: JSONSerialization.data(withJSONObject: payload))
        }
        return VisionAppModel(store: store, repliedFeed: feed, defaults: defaults)
    }

    private func reply(to agentID: String, prompt: String, seq: Int, in model: VisionAppModel) throws {
        for json in [
            #"{"seq":\#(seq),"sessionKey":"\#(agentID)","role":"user","clientMessageId":"\#(prompt)"}"#,
            #"{"seq":\#(seq + 1),"sessionKey":"\#(agentID)","role":"assistant","turnIncludesHuman":true}"#,
        ] {
            let message = try JSONDecoder().decode(RepliedMessage.self, from: Data(json.utf8))
            model.repliedFeed.apply(.message(message), userID: "tester")
        }
    }

    /// Drives the windows' flames as the Immersive Space sees them, through each way a flame can
    /// change, and checks which window entities the whoosh played from.
    func testIgnitionWhooshesExactlyOnceFromTheIgnitingWindowsEntity() throws {
        let model = try makeModel(agentIDs: ["agent:a", "agent:b", "agent:c"])
        model.openAgent(id: "agent:a")
        model.openAgent(id: "agent:b")

        // One window in front of the user and one behind.
        let front = Entity()
        front.name = "chat-panel-agent:a"
        front.position = [0, 1.5, -1]
        let behind = Entity()
        behind.name = "chat-panel-agent:b"
        behind.position = [0, 1.5, 1]
        var windows = ["agent:a": front, "agent:b": behind]

        var played: [Entity] = []
        let whoosh = FlameWhoosh(player: { played.append($0) })
        var states = model.openChatFlameStates
        func step(_ change: () throws -> Void) rethrows -> [Entity] {
            played = []
            try change()
            let next = model.openChatFlameStates
            whoosh.soundIgnitions(from: states, to: next, windows: windows)
            states = next
            return played
        }

        XCTAssertEqual(states, ["agent:a": .none, "agent:b": .none])

        // The window behind catches fire: one whoosh, from it alone.
        var sounded = step { model.repliedFeed.observePromptStatus(.accepted, sessionKey: "agent:b", correlationID: "b1") }
        XCTAssertEqual(sounded.count, 1)
        XCTAssertTrue(sounded.first === behind)

        // Reading the flames again changes nothing, so nothing sounds.
        XCTAssertTrue(step {}.isEmpty)

        // A working flame turning green as the agent answers sounds again, from that window.
        sounded = try step { try reply(to: "agent:b", prompt: "b1", seq: 1, in: model) }
        XCTAssertEqual(sounded.count, 1)
        XCTAssertTrue(sounded.first === behind)
        XCTAssertEqual(states["agent:b"], .answered)

        // Going out is silent.
        XCTAssertTrue(step { model.recordWindowInteraction(for: "agent:b") }.isEmpty)
        XCTAssertEqual(states["agent:b"], ChatFlameState.none)

        // Both catch fire together: one whoosh from each, each from its own window.
        sounded = step {
            model.repliedFeed.observePromptStatus(.accepted, sessionKey: "agent:a", correlationID: "a1")
            model.repliedFeed.observePromptStatus(.accepted, sessionKey: "agent:b", correlationID: "b2")
        }
        XCTAssertEqual(sounded.count, 2)
        XCTAssertTrue(sounded.contains { $0 === front })
        XCTAssertTrue(sounded.contains { $0 === behind })

        // A second prompt to a window already burning does not light it again.
        XCTAssertTrue(step { model.repliedFeed.observePromptStatus(.accepted, sessionKey: "agent:a", correlationID: "a2") }.isEmpty)

        // A window that opens already burning appears alight, as its halo does, without a whoosh.
        model.repliedFeed.observePromptStatus(.accepted, sessionKey: "agent:c", correlationID: "c1")
        let third = Entity()
        windows["agent:c"] = third
        XCTAssertTrue(step { model.openAgent(id: "agent:c") }.isEmpty)
        XCTAssertEqual(states["agent:c"], .working)
    }

    /// A green flame lighting a window that was not burning, as when a reply arrives from
    /// elsewhere, is a fire too; and a working flame turning green sounds as well.
    func testAnyFlameAppearingFromNothingIsAnIgnition() {
        XCTAssertTrue(FlameWhoosh.ignites(from: .none, to: .working))
        XCTAssertTrue(FlameWhoosh.ignites(from: .none, to: .answered))
        XCTAssertTrue(FlameWhoosh.ignites(from: .working, to: .answered))
        XCTAssertFalse(FlameWhoosh.ignites(from: .answered, to: .working))
        XCTAssertFalse(FlameWhoosh.ignites(from: .working, to: .none))
        XCTAssertFalse(FlameWhoosh.ignites(from: .none, to: .none))
        XCTAssertEqual(
            FlameWhoosh.ignitedWindows(
                from: ["a": .none, "b": .working, "c": .none],
                to: ["a": .answered, "b": .answered, "c": .none, "d": .working]
            ),
            ["a", "b"]
        )
    }

    /// The real whoosh plays from the window's entity itself, as a spatial point source.
    func testWhooshPlaysAsASpatialSourceOnTheWindowEntity() async throws {
        let window = Entity()
        window.name = "chat-panel-agent:behind"
        window.position = [0, 1.5, 1]

        let played = await FlameWhoosh().playFromEntity(window)
        let playback = try XCTUnwrap(played)
        XCTAssertTrue(playback.entity === window)
        XCTAssertTrue(window.components.has(SpatialAudioComponent.self))
        playback.stop()
    }

    /// The shipped sound is a one-second mono clip, as spatial audio needs.
    func testWhooshSoundIsAShortMonoClipInTheApp() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "FlameWhoosh", withExtension: "wav"))
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.fileFormat.channelCount, 1)
        let seconds = Double(file.length) / file.fileFormat.sampleRate
        XCTAssertEqual(seconds, 1.0, accuracy: 0.01)
    }
}
