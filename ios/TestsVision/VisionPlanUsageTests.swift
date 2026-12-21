import Foundation
import SwiftUI
import XCTest
@testable import TightbeamTunerVision

/// The plan usage pie, from the Chat server's answer to what each chat window shows.
@MainActor
final class VisionPlanUsageTests: XCTestCase {
    /// In milliseconds, as the gateway writes times.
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

    nonisolated private static func answer(_ capacity: String) -> String {
        #"{"accounts":\#(accounts),"capacity":\#(capacity)}"#
    }

    nonisolated private static func reading(_ capacity: String) throws -> PlanUsage {
        try PlanUsage(json: Data(answer(capacity).utf8))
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

    private func makeConnection(chatServer: String = "https://chat.invalid") -> Connection {
        Connection(chatServer: chatServer, gateway: "http://127.0.0.1:9", tightbeamUser: "it's me + you")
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

    func testAntigravityQuotaGroupsApplyOnlyToTheirModelFamilies() throws {
        let windows = """
            [
              {"model":"Gemini Models","usedPercent":12,"resetsAt":\(Self.later)},
              {"model":"Gemini Models","usedPercent":20,"resetsAt":\(Self.ago(-300))},
              {"model":"Claude and GPT models","usedPercent":85,"resetsAt":\(Self.later)},
              {"model":"Claude and GPT models","usedPercent":40,"resetsAt":\(Self.ago(-300))},
              {"model":"Gemini Pro","usedPercent":55},
              {"model":null,"usedPercent":10}
            ]
            """
        let json = """
            {"accounts":{"accounts":[
              {"id":"grouped","harness":"antigravity","host":"one","serving":true},
              {"id":"other","harness":"codex","host":"one","serving":true}
            ]},"capacity":{"results":[
              {"accountId":"grouped","sample":{"observedAt":\(Self.ago(0)),"windows":\(windows)}},
              {"accountId":"other","sample":{"observedAt":\(Self.ago(0)),"windows":\(windows)}}
            ]}}
            """
        let usage = try PlanUsage(json: Data(json.utf8))
        func left(_ model: String, harness: String = "antigravity") throws -> Double? {
            let agent = try makeAgent(model, harness: harness, model: model)
            return usage.remaining(for: agent).map { ($0 * 100).rounded() }
        }
        XCTAssertEqual(try left("gemini-flash"), 80)
        XCTAssertEqual(try left("claude-sonnet"), 15)
        XCTAssertEqual(try left("gpt-5"), 15)
        XCTAssertEqual(try left("gemini-pro"), 45, "The more restrictive literal limit still counts")
        XCTAssertEqual(try left("other-gemini-flash"), 90, "Only the account-wide limit applies")
        XCTAssertEqual(try left("gemini-flash", harness: "codex"), 90)
        XCTAssertEqual(try left("gpt-5", harness: "codex"), 90)
        XCTAssertEqual(try left("gemini-pro", harness: "codex"), 45, "Non-Antigravity still uses literal labels")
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

    /// A Chat server answers over HTTP: the usage is read as the configured user, and the pie follows
    /// a new reading.
    func testReadsUsageFromTheChatServerAndStaysCurrent() async throws {
        let chat = UsageServer(Self.answer(Self.capacity(weeklyUsed: 30)))
        let server = try await PageServer.start(pages: [:], routes: ["/__chat/api/tuner/plan-usage": { chat.answer(to: $0) }])
        defer { server.stop() }
        let model = try makeModel(connection: makeConnection(chatServer: server.url("").absoluteString), interval: .milliseconds(500))
        XCTAssertNil(model.planUsageRemaining(for: "s_1"))
        model.syncFeed()
        try await waitUntil { model.planUsageRemaining(for: "s_1").map { abs($0 - 0.7) < 0.001 } ?? false }

        // A read that fails leaves up a reading that still counts.
        chat.body = nil
        let asked = chat.users.count
        try await waitUntil { chat.users.count >= asked + 2 }
        XCTAssertEqual(try XCTUnwrap(model.planUsageRemaining(for: "s_1")), 0.7, accuracy: 0.001)
        chat.body = Self.answer(Self.capacity(weeklyUsed: 85))
        try await waitUntil { model.planUsageRemaining(for: "s_1").map { abs($0 - 0.15) < 0.001 } ?? false }
        XCTAssertEqual(Set(chat.users), ["it%27s%20me%20%2B%20you"])

        model.store.save(Connection())
        model.store.agents = [try makeAgent("s_1")]
        model.syncFeed()
        XCTAssertNil(model.planUsageRemaining(for: "s_1"), "Another gateway's usage is not shown")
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

/// Answers Tuner's usage reads, with an error while `body` is nil, and keeps who asked.
private final class UsageServer: @unchecked Sendable {
    private let lock = NSLock()
    private var _body: String?
    private var _users: [String] = []

    init(_ body: String) { _body = body }

    var body: String? {
        get { lock.withLock { _body } }
        set { lock.withLock { _body = newValue } }
    }
    var users: [String] { lock.withLock { _users } }

    func answer(to request: PageServer.Request) -> PageServer.Response {
        lock.withLock {
            _users.append(request.headers["x-tightbeam-chat-user"] ?? "")
            return _body.map { PageServer.Response(body: $0) } ?? PageServer.Response(status: "502 Bad Gateway", body: "")
        }
    }
}
