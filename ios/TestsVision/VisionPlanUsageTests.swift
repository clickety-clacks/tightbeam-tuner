import Citadel
import Crypto
import Foundation
import NIOCore
@preconcurrency import NIOSSH
import SwiftUI
import XCTest
@testable import TightbeamTunerVision

/// The plan usage pie, from the gateway's answers over SSH to what each chat window shows.
@MainActor
final class VisionPlanUsageTests: XCTestCase {
    /// In milliseconds, as the CLI writes times.
    nonisolated private static let later = (Date.now.timeIntervalSince1970 + 86_400) * 1000
    nonisolated private static let earlier = (Date.now.timeIntervalSince1970 - 60) * 1000

    nonisolated private static func ago(_ minutes: Double) -> Double { (Date.now.timeIntervalSince1970 - minutes * 60) * 1000 }

    nonisolated private static let accounts = """
        {"accounts":[
          {"id":"acct_a","harness":"claude","host":"one","serving":true,"label":"default","lastError":null},
          {"id":"acct_b","harness":"claude","host":"one","serving":false,"label":"second","lastError":null},
          {"id":"acct_c","harness":"codex","host":"one","serving":true,"label":"default","lastError":null},
          {"id":"acct_d","harness":"claude","host":"two","serving":true,"label":"default","lastError":null}
        ]}
        """

    /// The gateway calls a healthy account's reading "stale" as soon as another is due, so that word
    /// alone says nothing about whether the login works.
    nonisolated private static func capacity(weeklyUsed: Double = 30, observedAt: Double = ago(10),
                                             error: String? = nil, subscription: String = "active") -> String {
        """
        {"counts":{"live":1},"generatedAt":1,"results":[
          {"accountId":"acct_a","status":"stale","error":\(error.map { #"{"code":"\#($0)","message":""}"# } ?? "null"),
           "summary":{"subscriptionStatus":"\(subscription)","usageFreshness":"stale"},
           "sample":{"plan":"max","observedAt":\(observedAt),"windows":[
            {"id":"five_hour","model":null,"resetsAt":\(later),"scope":"account","usedPercent":12.0,"windowSeconds":18000},
            {"id":"seven_day","model":null,"resetsAt":\(later),"scope":"account","usedPercent":\(weeklyUsed),"windowSeconds":604800},
            {"id":"limit:Fable","model":"Fable","resetsAt":\(later),"scope":"model","usedPercent":90.0,"windowSeconds":null}]}},
          {"accountId":"acct_b","status":"live","error":null,"summary":{"subscriptionStatus":"free"},
           "sample":{"observedAt":\(ago(0)),"windows":[
            {"id":"seven_day","model":null,"resetsAt":\(later),"scope":"account","usedPercent":55.0,"windowSeconds":604800}]}},
          {"accountId":"acct_c","status":"error","error":{"code":"CREDENTIAL_MISSING","message":""},"sample":null},
          {"accountId":"acct_d","status":"stale","error":null,"summary":{"subscriptionStatus":"unknown"},
           "sample":{"observedAt":\(ago(10)),"windows":[
            {"id":"seven_day","model":null,"resetsAt":\(earlier),"scope":"account","usedPercent":100.0,"windowSeconds":604800}]}}
        ]}
        """
    }

    private func makeAgent(_ id: String, harness: String? = "claude", host: String? = "one",
                           model: String = "claude-opus-5-5", account: [String: Any]? = nil) throws -> Agent {
        var payload: [String: Any] = ["sessionKey": id, "displayName": id, "state": "active", "model": model]
        payload["harness"] = harness
        payload["host"] = host
        payload["account"] = account
        return try JSONDecoder().decode(Agent.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    nonisolated private static func reading(_ capacity: String) throws -> PlanUsage {
        try PlanUsage(accountsJSON: Data(accounts.utf8), capacityJSON: Data(capacity.utf8))
    }

    /// An app model with one chat on account `acct_a`.
    private func makeModel(connection: Connection, interval: Duration,
                           fetcher: @escaping VisionAppModel.PlanUsageFetcher = { try await PlanUsage.fetch(connection: $0) }) throws -> VisionAppModel {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "PlanUsage-\(UUID().uuidString)"))
        let store = TunerStore(defaults: defaults)
        store.connection = connection
        store.agents = [try makeAgent("s_1")]
        return VisionAppModel(store: store, repliedFeed: RepliedFeed(defaults: defaults), defaults: defaults,
                              planUsageFetcher: fetcher, planUsageInterval: interval)
    }

    private func makeConnection(port: Int = 9, hostKey: NIOSSHPrivateKey = NIOSSHPrivateKey(ed25519Key: .init())) -> Connection {
        var connection = Connection()
        connection.chatServer = "https://chat.invalid"
        connection.gateway = "http://127.0.0.1:9"
        connection.sshHost = "127.0.0.1"
        connection.sshPort = port
        connection.sshUser = "tester"
        connection.sshHostKey = String(openSSHPublicKey: hostKey.publicKey)
        connection.tightbeamUser = "it's me"
        return connection
    }

    func testEachChatShowsTheLimitWithTheLeastLeftOnItsOwnAccount() throws {
        let usage = try Self.reading(Self.capacity())
        func left(_ agent: Agent) -> Double? { usage.remaining(for: agent).map { ($0 * 100).rounded() } }
        XCTAssertEqual(left(try makeAgent("weekly")), 70)
        XCTAssertEqual(left(try makeAgent("fable", model: "claude-fable-5-2")), 10, "A model's own limit counts for its chats only")
        XCTAssertEqual(left(try makeAgent("pinned", account: ["id": "acct_b", "label": "second", "pinned": true])), 45)
        XCTAssertEqual(left(try makeAgent("unpinned", account: ["id": "acct_b", "label": "second", "pinned": false])), 70)
        XCTAssertNil(left(try makeAgent("unread", harness: "codex")), "No reading")
        XCTAssertNil(left(try makeAgent("reset", host: "two")), "The limit has reset since it was read")
        XCTAssertNil(left(try makeAgent("no account", harness: "antigravity")))
        XCTAssertNil(left(try makeAgent("no host", host: nil)))
    }

    func testOldReadingsAndAccountsThatNoLongerWorkShowNothing() throws {
        let agent = try makeAgent("s_1")
        func left(_ capacity: String) throws -> Double? { try Self.reading(capacity).remaining(for: agent).map { ($0 * 100).rounded() } }
        XCTAssertEqual(try left(Self.capacity(observedAt: Self.ago(29))), 70)
        XCTAssertNil(try left(Self.capacity(observedAt: Self.ago(30))))
        XCTAssertNil(try left(Self.capacity(observedAt: Self.ago(600))))
        // One failed try keeps the last reading, for as long as it counts.
        XCTAssertEqual(try left(Self.capacity(observedAt: Self.ago(20), error: "UPSTREAM_RATE_LIMITED")), 70)
        XCTAssertNil(try left(Self.capacity(observedAt: Self.ago(31), error: "UPSTREAM_RATE_LIMITED")))
        for code in ["CREDENTIAL_EXPIRED", "CREDENTIAL_REJECTED", "REFRESH_REJECTED", "CREDENTIAL_MISSING"] {
            XCTAssertNil(try left(Self.capacity(observedAt: Self.ago(0), error: code)), code)
        }
        XCTAssertNil(try left(Self.capacity(observedAt: Self.ago(0), subscription: "lapsed")))
    }

    /// While every later read fails, the pie stays until its reading is 30 minutes old, and then the
    /// model changes, which is what redraws the window.
    func testReadingIsDroppedWhenItGetsTooOldWhileReadsFail() async throws {
        let observedAt = Self.ago(30) + 8_000
        let reads = Reads()
        let model = try makeModel(connection: makeConnection(), interval: .milliseconds(100)) { _ in
            guard reads.next() == 1 else { throw URLError(.cannotConnectToHost) }
            return try Self.reading(Self.capacity(observedAt: observedAt))
        }
        model.syncFeed()
        try await waitUntil { model.planUsageRemaining(for: "s_1") != nil }
        try await waitUntil { reads.count > 3 }
        XCTAssertNotNil(model.planUsageRemaining(for: "s_1"), "Failed reads do not hide a reading that still counts")

        let redrawn = expectation(description: "The pie is redrawn")
        withObservationTracking { _ = model.planUsage } onChange: { redrawn.fulfill() }
        await fulfillment(of: [redrawn], timeout: 20)
        try await waitUntil { model.planUsageRemaining(for: "s_1") == nil }
        XCTAssertGreaterThanOrEqual(Date.now.timeIntervalSince1970 * 1000, observedAt + 30 * 60_000)
        model.store.save(Connection())
        model.syncFeed()
    }

    func testColorFollowsDepletion() {
        XCTAssertEqual([1, 0.51, 0.5, 0.21, 0.2, 0].map(PlanUsageLevel.init(remaining:)),
                       [.plenty, .plenty, .low, .low, .nearlyOut, .nearlyOut])
    }

    /// A real SSH server answers with the CLI's output, as the gateway's host does: the agent list
    /// still loads, both usage commands run as the configured user, and the pie follows a new reading.
    func testReadsUsageOverSSHAndStaysCurrent() async throws {
        let gateway = GatewayHost(accounts: Self.accounts, capacity: Self.capacity(weeklyUsed: 30))
        let hostKey = NIOSSHPrivateKey(ed25519Key: .init())
        let port = try freePort()
        let server = try await SSHServer.host(host: "127.0.0.1", port: port, hostKeys: [hostKey],
                                              authenticationDelegate: AcceptEveryone())
        server.enableExec(withDelegate: gateway)

        let connection = makeConnection(port: port, hostKey: hostKey)
        XCTAssertTrue(connection.isComplete)

        let roster = try JSONDecoder().decode(Roster.self, from: try await SSHRoster.fetch(connection: connection))
        XCTAssertEqual(roster.sessions.map(\.name), ["Listed"])

        let model = try makeModel(connection: connection, interval: .seconds(6))
        XCTAssertNil(model.planUsageRemaining(for: "s_1"))
        model.syncFeed()
        try await waitUntil { model.planUsageRemaining(for: "s_1").map { abs($0 - 0.7) < 0.001 } ?? false }

        // A command that fails leaves up a reading that still counts.
        var asked = gateway.capacityReads
        gateway.answer = .failure
        try await waitUntil { gateway.capacityReads >= asked + 2 }
        XCTAssertEqual(try XCTUnwrap(model.planUsageRemaining(for: "s_1")), 0.7, accuracy: 0.001)

        // One that never returns does not hold up the next minute's read.
        asked = gateway.capacityReads
        gateway.answer = .never
        try await waitUntil { gateway.capacityReads >= asked + 2 }
        gateway.answer = .output(Self.capacity(weeklyUsed: 85))
        try await waitUntil { model.planUsageRemaining(for: "s_1").map { abs($0 - 0.15) < 0.001 } ?? false }

        XCTAssertEqual(Set(gateway.commands), [
            #"'tightbeam' 'list' '--as-user' 'it'"'"'s me'"#,
            #"'tightbeam' 'accounts' 'list' '--json' '--as-user' 'it'"'"'s me'"#,
            #"'tightbeam' 'capacity' '--json' '--as-user' 'it'"'"'s me'"#,
        ])

        model.store.save(Connection())
        model.store.agents = [try makeAgent("s_1")]
        model.syncFeed()
        XCTAssertNil(model.planUsageRemaining(for: "s_1"), "Another gateway's usage is not shown")
        try? await server.close()
    }

    /// Keeps a picture of the pies beside a chat title, over a light and a dark room.
    func testRenderPies() throws {
        for (name, room) in [("light", Color(white: 0.8)), ("dark", Color(white: 0.12))] {
            let renderer = ImageRenderer(content: HStack(spacing: 24) {
                ForEach([1, 0.72, 0.51, 0.45, 0.25, 0.15, 0.04, 0], id: \.self) { UsagePie(remaining: $0) }
            }
            .padding(24)
            .background(room))
            renderer.scale = 3
            let attachment = XCTAttachment(data: try XCTUnwrap(renderer.uiImage?.pngData()), uniformTypeIdentifier: "public.png")
            attachment.name = "usage-pies-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    /// A loopback port nothing is using: Citadel's server does not say which one it was given.
    private func freePort() throws -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let found = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                bind(descriptor, address, length) == 0 && getsockname(descriptor, address, &length) == 0
            }
        }
        XCTAssertTrue(found, "No free port")
        return Int(UInt16(bigEndian: address.sin_port))
    }

    private func waitUntil(timeout: TimeInterval = 60, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < end else { return XCTFail("Timed out") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}

/// Counts reads, from any thread.
private final class Reads: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    var count: Int { lock.withLock { _count } }
    func next() -> Int { lock.withLock { _count += 1; return _count } }
}

/// Answers the Tightbeam CLI commands Tuner runs.
private final class GatewayHost: ExecDelegate, @unchecked Sendable {
    /// What the capacity command does.
    enum Answer {
        case output(String), failure, never
    }

    private struct Running: ExecCommandContext {
        func terminate() async throws {}
    }

    private let lock = NSLock()
    private let accounts: String
    private var _answer: Answer
    private var _commands: [String] = []

    init(accounts: String, capacity: String) {
        self.accounts = accounts
        _answer = .output(capacity)
    }

    var answer: Answer {
        get { lock.withLock { _answer } }
        set { lock.withLock { _answer = newValue } }
    }
    var commands: [String] { lock.withLock { _commands } }
    var capacityReads: Int { commands.count { $0.contains("'capacity'") } }

    func setEnvironmentValue(_ value: String, forKey key: String) async throws {}

    func start(command: String, outputHandler: ExecOutputHandler) async throws -> ExecCommandContext {
        lock.withLock { _commands.append(command) }
        let answer: Answer = command.contains("'list' '--as-user'")
            ? .output(#"{"sessions":[{"sessionKey":"s_listed","displayName":"Listed","state":"active"}]}"#)
            : command.contains("'accounts'") ? .output(accounts) : self.answer
        if case .never = answer { return Running() }
        DispatchQueue.global().async {
            let output = outputHandler.stdoutPipe.fileHandleForWriting
            if case .output(let text) = answer { output.write(Data(text.utf8)) }
            try? output.close()
            try? outputHandler.stderrPipe.fileHandleForWriting.close()
            // Citadel's server drops output still in the pipe when the command ends.
            Thread.sleep(forTimeInterval: 0.2)
            if case .failure = answer { outputHandler.succeed(exitCode: 1) } else { outputHandler.succeed(exitCode: 0) }
        }
        return Running()
    }
}

private final class AcceptEveryone: NIOSSHServerUserAuthenticationDelegate {
    let supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods = .publicKey

    func requestReceived(request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
        responsePromise.succeed(.success)
    }
}
