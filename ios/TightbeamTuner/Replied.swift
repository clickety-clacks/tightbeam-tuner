import Foundation
import Observation
import os
import SwiftUI

/// Chat projects its displayed pill; Tuner does not infer decision state or choose a palette.
struct DecisionPill: Codable, Sendable, Equatable {
    struct Palette: Codable, Sendable, Equatable {
        let token: String
        let light: String
        let dark: String
    }
    let sessionKey: String
    let color: Palette

    func dotColor(for scheme: ColorScheme) -> Color {
        let hex = scheme == .dark ? color.dark : color.light
        let rgb = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
        return Color(.sRGB, red: Double((rgb >> 16) & 255) / 255,
                     green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255, opacity: 1)
    }
}

struct DecisionPillDot: View {
    let pill: DecisionPill
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Circle().fill(pill.dotColor(for: colorScheme))
            .frame(width: 10, height: 10)
            .accessibilityLabel("Decision request")
            .accessibilityValue(colorScheme == .dark ? pill.color.dark : pill.color.light)
    }
}

private struct DecisionPillsPage: Decodable {
    let items: [DecisionPill]
}

struct RepliedMessage: Decodable, Sendable, Equatable {
    let seq: Int
    let sessionKey, role: String
    let clientMessageId: String?
    let turnIncludesHuman: Bool
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        seq = try values.decode(Int.self, forKey: .seq)
        sessionKey = try values.decode(String.self, forKey: .sessionKey)
        role = try values.decode(String.self, forKey: .role)
        clientMessageId = try values.decodeIfPresent(String.self, forKey: .clientMessageId)
        turnIncludesHuman = try values.decodeIfPresent(Bool.self, forKey: .turnIncludesHuman) ?? false
    }
    private enum CodingKeys: String, CodingKey { case seq, sessionKey, role, clientMessageId, turnIncludesHuman }
}

struct RepliedReadMarker: Codable, Sendable, Equatable {
    let userId, scopeKey: String
    let marker: Int?
    let updatedAt: Int
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        userId = try values.decode(String.self, forKey: .userId)
        scopeKey = try values.decode(String.self, forKey: .scopeKey)
        marker = (try? values.decode(Int.self, forKey: .marker))
            ?? (try? values.decode(String.self, forKey: .marker)).flatMap(Int.init)
        updatedAt = try values.decode(Int.self, forKey: .updatedAt)
    }
    private enum CodingKeys: String, CodingKey { case userId, scopeKey, marker, updatedAt }
}

struct RepliedMessagesPage: Decodable, Sendable {
    struct Page: Decodable, Sendable {
        let oldestCursor: String?
        let hasMoreBefore: Bool?
    }
    let items: [RepliedMessage]
    let page: Page?
}
struct RepliedSessionMessageSequence: Decodable, Sendable, Equatable {
    let sessionKey: String
    let latestMessageSeq: Int
}

struct RepliedSequencesPage: Decodable, Sendable {
    let items: [RepliedSessionMessageSequence]
}

struct RepliedMarkersPage: Decodable, Sendable {
    struct Page: Decodable, Sendable { let hasMoreAfter: Bool; let newestCursor: String? }
    let items: [RepliedReadMarker]
    let page: Page
}

struct RepliedPageResult<Item: Sendable>: Sendable {
    let items: [Item]
    let isComplete: Bool

    static func complete(_ items: [Item]) -> Self { Self(items: items, isComplete: true) }
    static func incomplete(_ items: [Item]) -> Self { Self(items: items, isComplete: false) }
}

enum RepliedFrame: Sendable, Equatable {
    case authenticated, subscriptionReady, message(RepliedMessage), readMarker(RepliedReadMarker)
    case sessionSpawned(Agent), sessionUpdated(Agent), sessionHarnessChanged(Agent)
    case retired(String), serverError, ignored
    case decisionPillsChanged

    var changesDecisionPills: Bool {
        switch self {
        case .decisionPillsChanged, .sessionSpawned, .retired: return true
        default: return false
        }
    }

    var changesRoster: Bool {
        switch self {
        case .sessionSpawned, .sessionUpdated, .sessionHarnessChanged, .retired: return true
        default: return false
        }
    }

    static func decode(_ data: Data) -> Self {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(FrameHeader.self, from: data) else { return .ignored }
        switch header.type {
        case "subscription_ready":
            return header.subscriptionId == "replied" ? .subscriptionReady : .ignored
        case "auth_result": return header.success == true ? .authenticated : .serverError
        case "error": return .serverError
        case "change":
            if header.changeClass?.hasPrefix("decision_request.") == true {
                return .decisionPillsChanged
            }
            if header.changeClass == "session_record_event.created" {
                return header.payload?.kind == "work_item.filed" ? .decisionPillsChanged : .ignored
            }
            switch header.changeClass {
            case "message.created":
                guard let body = try? decoder.decode(Envelope<RepliedMessage>.self, from: data) else { return .ignored }
                return .message(body.payload)
            case "read_marker.updated":
                guard let body = try? decoder.decode(Envelope<RepliedReadMarker>.self, from: data) else { return .ignored }
                return .readMarker(body.payload)
            case "session.spawned":
                guard let body = try? decoder.decode(Envelope<Agent>.self, from: data) else { return .ignored }
                return .sessionSpawned(body.payload)
            case "session.updated":
                guard let body = try? decoder.decode(Envelope<Agent>.self, from: data) else { return .ignored }
                return .sessionUpdated(body.payload)
            case "session.harness_changed":
                guard let body = try? decoder.decode(Envelope<Agent>.self, from: data) else { return .ignored }
                return .sessionHarnessChanged(body.payload)
            case "session.retired":
                guard let key = header.refs?.sessionKey else { return .ignored }
                return .retired(key)
            default: return .ignored
            }
        default: return .ignored
        }
    }
}

private struct Envelope<T: Decodable>: Decodable { let payload: T }
private struct FrameHeader: Decodable {
    struct Refs: Decodable { let sessionKey: String? }
    struct RecordEvent: Decodable { let kind: String? }
    let type: String
    let subscriptionId, changeClass: String?
    let success: Bool?
    let refs: Refs?
    let payload: RecordEvent?
    private enum CodingKeys: String, CodingKey {
        case type, subscriptionId, success, refs, payload
        case changeClass = "class"
    }
}

/// One worker per changes connection. Invalidations received during a read request another
/// snapshot, while the socket keeps receiving ordinary reply and read-marker frames.
@MainActor
private final class DecisionPillRefresh {
    private var pending = false
    private var task: Task<Void, Never>?
    private let refresh: @MainActor () async -> Void

    init(refresh: @escaping @MainActor () async -> Void) {
        self.refresh = refresh
    }

    func request() {
        pending = true
        guard task == nil else { return }
        task = Task {
            defer { task = nil }
            while pending && !Task.isCancelled {
                pending = false
                await refresh()
            }
        }
    }

    func cancel() {
        pending = false
        task?.cancel()
    }
}

struct RepliedSubscriptionState: Sendable {
    private(set) var hasReceivedReady = false

    mutating func subscriptionReadyNeedsCatchUp() -> Bool {
        let needsCatchUp = hasReceivedReady
        hasReceivedReady = true
        return needsCatchUp
    }

    mutating func reset() {
        hasReceivedReady = false
    }
}

enum RepliedSnapshotMode: Sendable, Equatable {
    case initial
    case reconnect
}

enum RepliedSnapshotSelection {
    static let maximumRecentSessions = 8
    static let maximumConcurrentFetches = 2

    static func sessionKeys(
        mode: RepliedSnapshotMode,
        rosterSessionKeys: [String],
        recentSessionKeys: [String],
        pendingPromptSessionKeys: Set<String>,
        changedReadMarkerSessionKeys: Set<String> = [],
        changedMessageSessionKeys: Set<String> = []
    ) -> [String] {
        let roster = Set(rosterSessionKeys)
        var selected: [String] = []
        var included: Set<String> = []

        func append(_ keys: [String]) {
            for key in keys where roster.contains(key) && included.insert(key).inserted {
                selected.append(key)
            }
        }

        append(pendingPromptSessionKeys.sorted())
        if mode == .reconnect {
            append(changedReadMarkerSessionKeys.sorted())
            append(changedMessageSessionKeys.sorted())
        }
        append(Array(recentSessionKeys.filter { roster.contains($0) }.prefix(maximumRecentSessions)))
        return selected
    }
}

enum RepliedSocketPhase: String, Sendable {
    case send
    case receive
}

enum RepliedSocketDiagnostic {
    static func transportFailure(
        _ error: Error,
        phase: RepliedSocketPhase,
        closeCode: Int,
        closeReasonPresent: Bool,
        lifetimeSeconds: Int
    ) -> String {
        let failure = error as NSError
        let domain = failure.domain.isEmpty ? "unknown" : failure.domain
        return "replied_websocket_drop phase=\(phase.rawValue) cause=transport_error error_domain=\(domain) error_code=\(failure.code) close_code=\(closeCode) close_reason_present=\(closeReasonPresent) lifetime_seconds=\(lifetimeSeconds)"
    }

    static func serverError(closeCode: Int, closeReasonPresent: Bool, lifetimeSeconds: Int) -> String {
        "replied_websocket_drop phase=receive cause=server_error_frame close_code=\(closeCode) close_reason_present=\(closeReasonPresent) lifetime_seconds=\(lifetimeSeconds)"
    }
}

enum RepliesRowIndicator: Equatable {
    case waiting
    case reply
    case decisionPill(DecisionPill)
}

struct RepliedState: Codable, Sendable {
    // Optional so snapshots written before the projection existed still decode.
    private(set) var decisionPillsBySession: [String: DecisionPill]?

    mutating func replaceDecisionPills(_ pills: [DecisionPill]) {
        decisionPillsBySession = Dictionary(pills.map { ($0.sessionKey, $0) }, uniquingKeysWith: { _, last in last })
    }

    func decisionPill(for sessionKey: String) -> DecisionPill? {
        guard !retiredSessionKeys.contains(sessionKey) else { return nil }
        return decisionPillsBySession?[sessionKey]
    }
    private(set) var latestReplyBySession: [String: Int] = [:]
    private(set) var readMarkerBySession: [String: RepliedReadMarker] = [:]
    private(set) var localReadMarkerBySession: [String: Int]
    private(set) var retiredSessionKeys: Set<String> = []
    private struct PendingPrompt: Codable, Sendable, Equatable {
        let sessionKey: String
        var promptSequence: Int?
        let assistantSequenceAtAcceptance: Int?
    }
    private var pendingPromptsByID: [String: PendingPrompt] = [:]
    private var observedPromptSequencesBySession: [String: [String: Int]] = [:]
    private var observedPromptOrderBySession: [String: [String]] = [:]
    private var completedPromptIDsBySession: [String: Set<String>] = [:]
    private var completedPromptOrderBySession: [String: [String]] = [:]
    private var latestAssistantSequenceBySession: [String: Int] = [:]
    private var latestShownReplySequenceBySession: [String: Int] = [:]
    private(set) var pendingOrderBySession: [String: Int] = [:]
    private var nextPendingOrder = 0
    private static let retainedPromptPositionsPerSession = 128

    init(localReadMarkerBySession: [String: Int] = [:]) {
        self.localReadMarkerBySession = localReadMarkerBySession
    }

    func hasPersistenceRelevantChanges(comparedTo previous: RepliedState) -> Bool {
        let persistedAssistantSequences = assistantSequencesForPersistedSessions()
        let previousPersistedAssistantSequences = previous.assistantSequencesForPersistedSessions()

        return latestReplyBySession != previous.latestReplyBySession
            || readMarkerBySession != previous.readMarkerBySession
            || localReadMarkerBySession != previous.localReadMarkerBySession
            || retiredSessionKeys != previous.retiredSessionKeys
            || pendingPromptsByID != previous.pendingPromptsByID
            || completedPromptIDsBySession != previous.completedPromptIDsBySession
            || completedPromptOrderBySession != previous.completedPromptOrderBySession
            || pendingOrderBySession != previous.pendingOrderBySession
            || nextPendingOrder != previous.nextPendingOrder
            || persistedAssistantSequences != previousPersistedAssistantSequences
    }

    private func assistantSequencesForPersistedSessions() -> [String: Int] {
        // Catch-up can replay histories for sessions with replies or pending prompts.
        var sessions = Set(latestReplyBySession.keys)
        sessions.formUnion(pendingPromptsByID.values.map(\.sessionKey))
        return latestAssistantSequenceBySession.filter { sessions.contains($0.key) }
    }

    mutating func markOpened(_ key: String) -> Int? {
        guard let reply = latestReplyBySession[key] else { return nil }
        let marker = max(reply, localReadMarkerBySession[key] ?? Int.min)
        localReadMarkerBySession[key] = marker
        return marker
    }
    mutating func apply(_ message: RepliedMessage) {
        _ = apply(message, shownSessionKey: nil)
    }
    mutating func apply(
        _ message: RepliedMessage,
        shownSessionKey: String?
    ) -> Bool {
        var readMarkerChanged = false
        if message.role == "user", let correlationID = message.clientMessageId {
            let promptSequence = rememberPromptPosition(
                sessionKey: message.sessionKey,
                correlationID: correlationID,
                sequence: message.seq
            )
            let latestAssistantSequence = latestAssistantSequenceBySession[message.sessionKey, default: Int.min]
            let alreadyCompleted = latestAssistantSequence > promptSequence
            if var prompt = pendingPromptsByID[correlationID], prompt.sessionKey == message.sessionKey {
                if prompt.promptSequence == nil { prompt.promptSequence = promptSequence }
                pendingPromptsByID[correlationID] = prompt
                if alreadyCompleted {
                    rememberCompletedPrompt(sessionKey: message.sessionKey, correlationID: correlationID)
                    removePendingPrompt(correlationID, sessionKey: message.sessionKey)
                    if latestShownReplySequenceBySession[message.sessionKey, default: Int.min] > promptSequence {
                        readMarkerChanged = advanceLocalReadMarkerIfSafe(message.sessionKey)
                    }
                }
            } else if alreadyCompleted {
                rememberCompletedPrompt(sessionKey: message.sessionKey, correlationID: correlationID)
            }
        }

        if message.role == "assistant" {
            latestAssistantSequenceBySession[message.sessionKey] = max(
                latestAssistantSequenceBySession[message.sessionKey] ?? Int.min,
                message.seq
            )
            let completedPrompts = pendingPromptsByID.compactMap { correlationID, prompt -> String? in
                guard prompt.sessionKey == message.sessionKey else { return nil }
                if let promptSequence = prompt.promptSequence {
                    guard message.seq > promptSequence else { return nil }
                } else {
                    guard let acceptedAfterSequence = prompt.assistantSequenceAtAcceptance,
                          message.seq > acceptedAfterSequence else { return nil }
                }
                return correlationID
            }
            for correlationID in completedPrompts {
                rememberCompletedPrompt(sessionKey: message.sessionKey, correlationID: correlationID)
                removePendingPrompt(correlationID, sessionKey: message.sessionKey)
            }
        }

        guard message.role == "assistant", message.turnIncludesHuman else { return readMarkerChanged }
        latestReplyBySession[message.sessionKey] = max(latestReplyBySession[message.sessionKey] ?? Int.min, message.seq)
        guard message.sessionKey == shownSessionKey else { return readMarkerChanged }
        latestShownReplySequenceBySession[message.sessionKey] = max(
            latestShownReplySequenceBySession[message.sessionKey] ?? Int.min,
            message.seq
        )
        return advanceLocalReadMarkerIfSafe(message.sessionKey) || readMarkerChanged
    }

    private mutating func rememberPromptPosition(sessionKey: String, correlationID: String, sequence: Int) -> Int {
        var positions = observedPromptSequencesBySession[sessionKey, default: [:]]
        let existingSequence = positions[correlationID]
        let position = min(existingSequence ?? sequence, sequence)
        positions[correlationID] = position

        var order = observedPromptOrderBySession[sessionKey, default: []]
        if existingSequence == nil {
            order.append(correlationID)
            while order.count > Self.retainedPromptPositionsPerSession {
                positions.removeValue(forKey: order.removeFirst())
            }
        }
        observedPromptSequencesBySession[sessionKey] = positions
        observedPromptOrderBySession[sessionKey] = order
        return position
    }

    private mutating func removePendingPrompt(_ correlationID: String, sessionKey: String) {
        guard pendingPromptsByID[correlationID]?.sessionKey == sessionKey else { return }
        pendingPromptsByID.removeValue(forKey: correlationID)
        if !pendingPromptsByID.values.contains(where: { $0.sessionKey == sessionKey }) {
            pendingOrderBySession.removeValue(forKey: sessionKey)
        }
    }

    private mutating func rememberCompletedPrompt(sessionKey: String, correlationID: String) {
        var completed = completedPromptIDsBySession[sessionKey, default: []]
        guard completed.insert(correlationID).inserted else { return }

        var order = completedPromptOrderBySession[sessionKey, default: []]
        order.append(correlationID)
        while order.count > Self.retainedPromptPositionsPerSession {
            completed.remove(order.removeFirst())
        }
        completedPromptIDsBySession[sessionKey] = completed
        completedPromptOrderBySession[sessionKey] = order
    }

    private mutating func advanceLocalReadMarkerIfSafe(_ sessionKey: String) -> Bool {
        guard let shownReply = latestShownReplySequenceBySession[sessionKey] else { return false }
        let hasEarlierPendingPrompt = pendingPromptsByID.values.contains { prompt in
            guard prompt.sessionKey == sessionKey else { return false }
            guard let promptSequence = prompt.promptSequence else { return true }
            return shownReply <= promptSequence
        }
        guard !hasEarlierPendingPrompt else { return false }

        let previousMarker = localReadMarkerBySession[sessionKey] ?? Int.min
        guard shownReply > previousMarker else { return false }
        localReadMarkerBySession[sessionKey] = shownReply
        return true
    }
    @discardableResult
    mutating func applyReadMarker(_ marker: RepliedReadMarker, userID: String) -> String? {
        let suffix = ":session-read-position"
        guard marker.userId == userID, marker.scopeKey.hasSuffix(suffix) else { return nil }
        let key = String(marker.scopeKey.dropLast(suffix.count))
        if let current = readMarkerBySession[key], current.updatedAt > marker.updatedAt { return nil }
        let didMove = readMarkerBySession[key]?.marker != marker.marker
        readMarkerBySession[key] = marker
        return didMove ? key : nil
    }

    mutating func apply(_ marker: RepliedReadMarker, userID: String) {
        _ = applyReadMarker(marker, userID: userID)
    }
    mutating func apply(_ frame: RepliedFrame, userID: String) {
        _ = apply(frame, userID: userID, shownSessionKey: nil)
    }
    mutating func apply(
        _ frame: RepliedFrame,
        userID: String,
        shownSessionKey: String?
    ) -> Bool {
        switch frame {
        case .message(let message):
            return apply(message, shownSessionKey: shownSessionKey)
        case .readMarker(let marker): apply(marker, userID: userID)
        case .sessionSpawned(let agent), .sessionUpdated(let agent), .sessionHarnessChanged(let agent):
            retiredSessionKeys.remove(agent.id)
        case .retired(let key):
            retiredSessionKeys.insert(key)
        default: break
        }
        return false
    }

    mutating func acceptPrompt(sessionKey: String, correlationID: String) {
        guard !retiredSessionKeys.contains(sessionKey),
              pendingPromptsByID[correlationID] == nil,
              !completedPromptIDsBySession[sessionKey, default: []].contains(correlationID) else { return }
        let promptSequence = observedPromptSequencesBySession[sessionKey]?[correlationID]
        if let promptSequence,
           let latestAssistant = latestAssistantSequenceBySession[sessionKey],
           latestAssistant > promptSequence { return }
        if !pendingPromptsByID.values.contains(where: { $0.sessionKey == sessionKey }) {
            nextPendingOrder += 1
            pendingOrderBySession[sessionKey] = nextPendingOrder
        }
        pendingPromptsByID[correlationID] = PendingPrompt(
            sessionKey: sessionKey,
            promptSequence: promptSequence,
            assistantSequenceAtAcceptance: latestAssistantSequenceBySession[sessionKey]
        )
    }

    mutating func failPrompt(sessionKey: String, correlationID: String) {
        guard pendingPromptsByID[correlationID]?.sessionKey == sessionKey else { return }
        removePendingPrompt(correlationID, sessionKey: sessionKey)
    }

    func isWaitingForReply(_ sessionKey: String) -> Bool {
        pendingPromptsByID.values.contains(where: { $0.sessionKey == sessionKey })
    }

    func pendingPromptIDs(for sessionKey: String) -> Set<String> {
        Set(pendingPromptsByID.compactMap { correlationID, prompt in
            prompt.sessionKey == sessionKey ? correlationID : nil
        })
    }

    func pendingPromptSessionKeys() -> Set<String> {
        Set(pendingPromptsByID.values.map(\.sessionKey))
    }

    func rowIndicator(for sessionKey: String) -> RepliesRowIndicator? {
        guard !retiredSessionKeys.contains(sessionKey) else { return nil }
        if let pill = decisionPill(for: sessionKey) { return .decisionPill(pill) }
        return ordinaryRowIndicator(for: sessionKey)
    }

    func ordinaryRowIndicator(for sessionKey: String) -> RepliesRowIndicator? {
        guard !retiredSessionKeys.contains(sessionKey) else { return nil }
        if isWaitingForReply(sessionKey) { return .waiting }
        return hasUnreadReply(sessionKey) ? .reply : nil
    }

    func latestAssistantSequence(for sessionKey: String) -> Int? {
        latestAssistantSequenceBySession[sessionKey]
    }

    func hasUnreadReply(_ sessionKey: String) -> Bool {
        guard let reply = latestReplyBySession[sessionKey] else { return false }
        let marker = max(readMarkerBySession[sessionKey]?.marker ?? Int.min,
                         localReadMarkerBySession[sessionKey] ?? Int.min)
        return reply > marker
    }

    func agents(from roster: [Agent]) -> [Agent] {
        var includedSessionKeys = Set<String>()
        return roster.filter { agent in
            guard includedSessionKeys.insert(agent.id).inserted else { return false }
            return rowIndicator(for: agent.id) != nil
        }
        .sorted {
            let leftOrder = latestReplyBySession[$0.id] ?? Int.min
            let rightOrder = latestReplyBySession[$1.id] ?? Int.min
            return leftOrder == rightOrder ? $0.id < $1.id : leftOrder > rightOrder
        }
    }

    func agentsInMainSection(from roster: [Agent]) -> [Agent] {
        roster
    }

    func visibleRecentAgents(from recentAgents: [Agent], limit: Int) -> [Agent] {
        guard limit > 0 else { return [] }
        let visibleCount = min(limit, recentAgents.count)
        let visible = Array(recentAgents.prefix(visibleCount))
        var included = Set(visible.map(\.id))
        return visible + recentAgents.dropFirst(visibleCount).filter { agent in
            isWaitingForReply(agent.id) && included.insert(agent.id).inserted
        }
    }
}

struct RepliedShownChat {
    let selectedSessionKey: String?
    let compactWidth: Bool
    let compactDetailSelected: Bool
    let sceneIsActive: Bool

    var sessionKeyOnScreen: String? {
        guard sceneIsActive, let selectedSessionKey,
              !compactWidth || compactDetailSelected else { return nil }
        return selectedSessionKey
    }
}

@MainActor @Observable final class RepliedFeed {
    private struct StateSnapshot: Codable {
        let schemaVersion: Int
        let connection: Connection
        let state: RepliedState
        let messageSequenceWatermarks: [String: Int]?
    }

    private(set) var state = RepliedState()
    // Read by scene samples. Updated only when the existing feed or native composer gets an event.
    private(set) var latestPromptSequences: [String: Int] = [:]
    private(set) var nativeSubmissionSequences: [String: Int] = [:]
    private(set) var shownSessionKey: String?
    private static let localReadMarkersKey = "repliedLocalReadMarkers"
    private static let stateSnapshotKey = "repliedStateSnapshot.v1"
    private static let stateSnapshotSchemaVersion = 1
    private let defaults: UserDefaults
    private var activeConnection: Connection?
    private var subscriptionState = RepliedSubscriptionState()
    private var messageSequenceWatermarks: [String: Int]?
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TightbeamTuner", category: "RepliedFeed")

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        state = RepliedState(localReadMarkerBySession: Self.localReadMarkers(from: defaults))
    }

    private static func localReadMarkers(from defaults: UserDefaults) -> [String: Int] {
        defaults.dictionary(forKey: localReadMarkersKey)?.compactMapValues { $0 as? Int } ?? [:]
    }

    func activateConnection(_ connection: Connection) {
        guard activeConnection != connection else { return }
        activeConnection = connection
        latestPromptSequences.removeAll()
        nativeSubmissionSequences.removeAll()
        subscriptionState.reset()
        if let data = defaults.data(forKey: Self.stateSnapshotKey),
           let snapshot = try? JSONDecoder().decode(StateSnapshot.self, from: data),
           snapshot.schemaVersion == Self.stateSnapshotSchemaVersion,
           snapshot.connection == connection {
            state = snapshot.state
            messageSequenceWatermarks = snapshot.messageSequenceWatermarks
        } else {
            messageSequenceWatermarks = nil
            state = RepliedState(localReadMarkerBySession: Self.localReadMarkers(from: defaults))
        }
        // Visibility comes from the current server snapshot, never a saved attention flag.
        state.replaceDecisionPills([])
    }

    func markOpened(_ key: String) {
        let previousState = state
        guard state.markOpened(key) != nil,
              state.hasPersistenceRelevantChanges(comparedTo: previousState) else { return }
        persistLocalReadMarkers()
        persistStateSnapshot()
    }

    func updateShownSessionKey(_ key: String?) {
        shownSessionKey = key
    }

    func apply(_ frame: RepliedFrame, userID: String) {
        apply(frame, userID: userID, shownSessionKey: shownSessionKey)
    }

    private func apply(
        _ frame: RepliedFrame,
        userID: String,
        shownSessionKey: String?,
        persistSnapshot: Bool = true
    ) {
        if case .message(let message) = frame, message.role == "user",
           message.seq > (latestPromptSequences[message.sessionKey] ?? Int.min) {
            latestPromptSequences[message.sessionKey] = message.seq
        }
        let previousState = state
        if state.apply(frame, userID: userID, shownSessionKey: shownSessionKey) {
            persistLocalReadMarkers()
        }
        guard persistSnapshot,
              state.hasPersistenceRelevantChanges(comparedTo: previousState) else { return }
        persistStateSnapshot()
    }

    func observeNativeSubmission(to sessionKey: String) {
        nativeSubmissionSequences[sessionKey, default: 0] += 1
    }

    func observePromptStatus(_ status: ChatHostBridge.Status, sessionKey: String, correlationID: String) {
        let previousState = state
        switch status {
        case .accepted, .delivered:
            state.acceptPrompt(sessionKey: sessionKey, correlationID: correlationID)
        case .failed(_):
            state.failPrompt(sessionKey: sessionKey, correlationID: correlationID)
        case .sending, .uncertain, .interrupted:
            break
        }
        guard state.hasPersistenceRelevantChanges(comparedTo: previousState) else { return }
        persistStateSnapshot()
    }

    private func persistLocalReadMarkers() {
        defaults.set(state.localReadMarkerBySession, forKey: Self.localReadMarkersKey)
    }

    private func persistStateSnapshot() {
        guard let activeConnection else { return }
        let snapshot = StateSnapshot(
            schemaVersion: Self.stateSnapshotSchemaVersion,
            connection: activeConnection,
            state: state,
            messageSequenceWatermarks: messageSequenceWatermarks
        )
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: Self.stateSnapshotKey)
    }

    func run(
        connection: Connection,
        sessionKeys: @escaping @MainActor () -> [String],
        recentSessionKeys: @escaping @MainActor () -> [String],
        onRosterEvent: @escaping @MainActor (RepliedFrame) -> Void,
        onReconnect: @escaping @MainActor () async -> Void
    ) async {
        activateConnection(connection)
        let user = connection.tightbeamUser
        var retry: UInt64 = 1
        while !Task.isCancelled, let server = connection.server {
            let socketStartedAt = ProcessInfo.processInfo.systemUptime
            let socket = URLSession.shared.webSocketTask(with: server.changesRequest)
            socket.resume()
            var snapshotTask: Task<Void, Never>?
            let pillRefresh = DecisionPillRefresh { [weak self] in
                await self?.loadDecisionPills(server: server)
            }
            var ready = false
            var phase = RepliedSocketPhase.receive
            var dropDiagnostic: String?
            await withTaskCancellationHandler {
                do {
                    receiveLoop: while !Task.isCancelled {
                        phase = .receive
                        let message = try await socket.receive()
                        guard !Task.isCancelled else { break }
                        guard case .string(let text) = message else { continue }
                        let frame = RepliedFrame.decode(Data(text.utf8))
                        switch frame {
                        case .authenticated:
                            phase = .send
                            try await socket.send(.string(RepliedAPI.subscriptionFrame))
                        case .subscriptionReady:
                            guard !ready else { continue }
                            ready = true
                            retry = 1
                            pillRefresh.request()
                            let isReconnect = subscriptionState.subscriptionReadyNeedsCatchUp()
                            if isReconnect { await onReconnect() }
                            let mode: RepliedSnapshotMode = isReconnect ? .reconnect : .initial
                            let limit = mode == .initial ? 500 : 100
                            let currentSessionKeys = sessionKeys()
                            let currentRecentSessionKeys = recentSessionKeys()
                            snapshotTask = Task {
                                await self.loadSnapshot(
                                    server: server,
                                    sessionKeys: currentSessionKeys,
                                    limit: limit,
                                    recentSessionKeys: currentRecentSessionKeys,
                                    mode: mode
                                )
                            }
                        case .serverError:
                            dropDiagnostic = RepliedSocketDiagnostic.serverError(
                                closeCode: socket.closeCode.rawValue,
                                closeReasonPresent: socket.closeReason != nil,
                                lifetimeSeconds: max(0, Int(ProcessInfo.processInfo.systemUptime - socketStartedAt))
                            )
                            break receiveLoop
                        default:
                            apply(frame, userID: user)
                            if frame.changesRoster { onRosterEvent(frame) }
                            if frame.changesDecisionPills { pillRefresh.request() }
                        }
                    }
                } catch {
                    if !Task.isCancelled {
                        dropDiagnostic = RepliedSocketDiagnostic.transportFailure(
                            error,
                            phase: phase,
                            closeCode: socket.closeCode.rawValue,
                            closeReasonPresent: socket.closeReason != nil,
                            lifetimeSeconds: max(0, Int(ProcessInfo.processInfo.systemUptime - socketStartedAt))
                        )
                    }
                }
            } onCancel: { socket.cancel(with: .goingAway, reason: nil) }
            snapshotTask?.cancel()
            pillRefresh.cancel()
            socket.cancel(with: .goingAway, reason: nil)
            guard !Task.isCancelled else { return }
            if let dropDiagnostic {
                logger.error("\(dropDiagnostic, privacy: .public) retry_in_seconds=\(retry, privacy: .public)")
            }
            do { try await Task.sleep(nanoseconds: retry * 1_000_000_000) } catch { return }
            retry = min(retry * 2, 30)
        }
    }

    private func loadDecisionPills(server: ChatServer) async {
        do {
            let data = try await server.data(.decisionPills)
            let page = try JSONDecoder().decode(DecisionPillsPage.self, from: data)
            guard !Task.isCancelled else { return }
            state.replaceDecisionPills(page.items)
        } catch ChatServerError.tooOld {
            guard !Task.isCancelled else { return }
            state.replaceDecisionPills([])
        } catch {
            // A failed read leaves the last server projection until the next live update/reconnect.
            logger.notice("Could not refresh decision pills")
        }
    }

    func loadSnapshot(
        server: ChatServer,
        sessionKeys: [String],
        limit: Int?,
        recentSessionKeys: [String] = [],
        mode: RepliedSnapshotMode = .reconnect,
        fetchSequences: @escaping @Sendable (ChatServer) async -> [RepliedSessionMessageSequence]? = RepliedAPI.fetchSequences,
        fetchMarkers: @escaping @Sendable (ChatServer) async -> RepliedPageResult<RepliedReadMarker> = {
            await RepliedAPI.fetchMarkers(server: $0)
        },
        fetchMessages: @escaping @Sendable (ChatServer, String, Int) async -> [RepliedMessage]? = {
            await RepliedAPI.fetchMessages(server: $0, sessionKey: $1, limit: $2)
        },
        fetchPendingMessages: @escaping @Sendable (ChatServer, String, Set<String>) async -> RepliedPageResult<RepliedMessage> = {
            await RepliedAPI.fetchPendingMessages(server: $0, sessionKey: $1, promptIDs: $2)
        }
    ) async {
        let user = server.user
        let markers = await fetchMarkers(server)
        guard !Task.isCancelled else { return }
        let sequences = await fetchSequences(server)
        guard !Task.isCancelled else { return }
        let previousState = state
        let previousWatermarks = messageSequenceWatermarks
        var observedSequences: [String: Int] = [:]
        for item in sequences ?? [] {
            observedSequences[item.sessionKey] = item.latestMessageSeq
        }
        var changedMessageSessionKeys: Set<String> = []
        if let baseline = messageSequenceWatermarks {
            changedMessageSessionKeys = Set(observedSequences.compactMap { key, seq in
                seq > (baseline[key] ?? 0) ? key : nil
            })
        } else if sequences != nil {
            // First capability observation establishes a baseline, not a full-roster
            // history sweep. Older gateways keep the existing bounded fallback.
            messageSequenceWatermarks = observedSequences
        }
        var changedReadMarkerSessionKeys: Set<String> = []
        if !markers.isComplete {
            logger.notice("Replies read-marker snapshot was incomplete")
        }
        for marker in markers.items {
            if let sessionKey = state.applyReadMarker(marker, userID: user) {
                changedReadMarkerSessionKeys.insert(sessionKey)
            }
        }
        defer {
            if state.hasPersistenceRelevantChanges(comparedTo: previousState)
                || messageSequenceWatermarks != previousWatermarks {
                persistStateSnapshot()
            }
        }
        let keysToFetch = RepliedSnapshotSelection.sessionKeys(
            mode: mode,
            rosterSessionKeys: sessionKeys,
            recentSessionKeys: recentSessionKeys,
            pendingPromptSessionKeys: state.pendingPromptSessionKeys(),
            changedReadMarkerSessionKeys: changedReadMarkerSessionKeys,
            changedMessageSessionKeys: changedMessageSessionKeys
        )
        guard !keysToFetch.isEmpty else { return }
        if previousWatermarks == nil, sequences != nil {
            // Selected histories are not caught up until their first read succeeds.
            for key in keysToFetch where observedSequences[key] != nil {
                messageSequenceWatermarks?[key] = 0
            }
        }
        let requests = keysToFetch.map { key in (key, state.pendingPromptIDs(for: key))
        }
        let fetchHistory: @Sendable ((String, Set<String>)) async -> (String, RepliedPageResult<RepliedMessage>) = { request in
            let (key, promptIDs) = request
            if !promptIDs.isEmpty {
                return (key, await fetchPendingMessages(server, key, promptIDs))
            }
            guard let messages = await fetchMessages(server, key, limit ?? 500) else {
                return (key, .incomplete([]))
            }
            return (key, .complete(messages))
        }
        await withTaskGroup(of: (String, RepliedPageResult<RepliedMessage>).self) { group in
            var next = min(RepliedSnapshotSelection.maximumConcurrentFetches, requests.count)
            for request in requests.prefix(RepliedSnapshotSelection.maximumConcurrentFetches) {
                group.addTask { await fetchHistory(request) }
            }
            while let (key, history) = await group.next() {
                guard !Task.isCancelled else { group.cancelAll(); return }
                // Partial rows can update Replies, but only a completed search can
                // acknowledge the sequence observed before the history read.
                if history.isComplete, let seq = observedSequences[key] {
                    messageSequenceWatermarks?[key] = seq
                }
                for message in history.items where message.sessionKey == key {
                    apply(.message(message), userID: user, shownSessionKey: shownSessionKey,
                          persistSnapshot: false)
                }
                if next < requests.count {
                    let request = requests[next]
                    next += 1
                    group.addTask { await fetchHistory(request) }
                }
            }
        }
    }
}

enum RepliedAPI {
    static let subscriptionFrame = #"{"type":"subscribe","protocolVersion":2,"subscriptionId":"replied","filters":{"classes":["message.created","read_marker.updated","session.spawned","session.updated","session.harness_changed","session.retired","decision_request.","decision_request.changed","session_record_event.created"]}}"#

    /// The only page size the Chat server's messages route takes.
    static let messagesPageSize = 50
    typealias Fetch = @Sendable (ChatServer.Route, [(String, String)]) async -> Data?

    static func fetchSequences(server: ChatServer) async -> [RepliedSessionMessageSequence]? {
        guard let data = try? await server.data(.messageSequences),
              let page = try? JSONDecoder().decode(RepliedSequencesPage.self, from: data) else { return nil }
        return page.items
    }

    /// The newest messages, back to the newest reply to a person: earlier ones cannot change what
    /// Replies shows. Without such a reply, `limit` messages. Nil when a page could not be read.
    static func fetchMessages(
        server: ChatServer, sessionKey: String, limit: Int, fetchData: Fetch? = nil
    ) async -> [RepliedMessage]? {
        let history = await fetchHistory(server: server, sessionKey: sessionKey, fetchData: fetchData) { messages in
            messages.count >= limit || messages.contains { $0.role == "assistant" && $0.turnIncludesHuman }
        }
        return history.isComplete ? history.items : nil
    }

    /// Messages back to the earliest of `promptIDs`.
    static func fetchPendingMessages(
        server: ChatServer, sessionKey: String, promptIDs: Set<String>, fetchData: Fetch? = nil
    ) async -> RepliedPageResult<RepliedMessage> {
        guard !promptIDs.isEmpty else { return .complete([]) }
        return await fetchHistory(server: server, sessionKey: sessionKey, fetchData: fetchData) { messages in
            promptIDs.isSubset(of: messages.lazy.filter { $0.role == "user" }.compactMap(\.clientMessageId))
        }
    }

    /// Pages back through a conversation until `isEnough` or its start, oldest message first.
    private static func fetchHistory(
        server: ChatServer, sessionKey: String, fetchData: Fetch?, until isEnough: ([RepliedMessage]) -> Bool
    ) async -> RepliedPageResult<RepliedMessage> {
        let fetchData = fetchData ?? { try? await server.data($0, query: $1) }
        var messages: [RepliedMessage] = []
        var before: String?
        var visitedCursors: Set<String> = []
        while true {
            let anchor = before.map { ("before", $0) } ?? ("tail", "true")
            guard let data = await fetchData(.messages(sessionKey: sessionKey), [("limit", String(messagesPageSize)), anchor]),
                  let page = try? JSONDecoder().decode(RepliedMessagesPage.self, from: data) else {
                return .incomplete(messages.sorted { $0.seq < $1.seq })
            }
            messages += page.items.filter { $0.sessionKey == sessionKey }
            let hasMore = page.page?.hasMoreBefore
            if isEnough(messages) || hasMore == false || (hasMore == nil && before == nil) {
                return .complete(messages.sorted { $0.seq < $1.seq })
            }
            guard hasMore == true, let cursor = page.page?.oldestCursor, !cursor.isEmpty,
                  visitedCursors.insert(cursor).inserted else {
                return .incomplete(messages.sorted { $0.seq < $1.seq })
            }
            before = cursor
        }
    }

    static func fetchMarkers(server: ChatServer, fetchData: Fetch? = nil) async -> RepliedPageResult<RepliedReadMarker> {
        let fetchData = fetchData ?? { try? await server.data($0, query: $1) }
        var markers: [RepliedReadMarker] = []
        var after: String?
        var visitedCursors: Set<String> = []
        while true {
            guard let data = await fetchData(.readMarkers, after.map { [("after", $0)] } ?? []),
                  let page = try? JSONDecoder().decode(RepliedMarkersPage.self, from: data) else {
                return .incomplete(markers)
            }
            markers.append(contentsOf: page.items)
            guard page.page.hasMoreAfter else { return .complete(markers) }
            guard let cursor = page.page.newestCursor, !cursor.isEmpty,
                  visitedCursors.insert(cursor).inserted else { return .incomplete(markers) }
            after = cursor
        }
    }
}
