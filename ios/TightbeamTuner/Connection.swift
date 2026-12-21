import Foundation

enum TunerLink {
    static func isNative(_ url: URL) -> Bool { url.scheme?.lowercased() == "tuner" }

    static func agentSession(in url: URL) -> String? {
        guard isNative(url), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.host?.lowercased() == "agent", parts.path == "/open" else { return nil }
        // URLComponents decodes query items once, including any escaped percent signs in the key.
        let sessions = parts.queryItems?.filter { $0.name == "session" } ?? []
        guard sessions.count == 1, let key = sessions.first?.value, !key.isEmpty else { return nil }
        return key
    }
}

/// Where Tuner is connected. Earlier builds also saved how to reach the agent list over SSH; what
/// they saved still loads, without it.
struct Connection: Codable, Equatable, Sendable {
    var chatServer = ""
    var gateway = ""
    /// The Tightbeam user Tuner acts as.
    var tightbeamUser = ""

    var isComplete: Bool {
        origin(chatServer) != nil && origin(gateway, allowHTTP: true) != nil
            && !tightbeamUser.isEmpty && !tightbeamUser.contains(where: \.isNewline)
    }

    func origin(_ value: String, allowHTTP: Bool = false) -> URL? {
#if DEBUG
        // UI tests run a Chat server on this machine.
        let allowHTTP = allowHTTP || value.hasPrefix("http://127.0.0.1:")
#endif
        guard let url = URL(string: value),
              url.scheme == "https" || (allowHTTP && url.scheme == "http"),
              url.host != nil, url.user == nil, url.password == nil,
              url.path.isEmpty || url.path == "/" else { return nil }
        guard url.query == nil, url.fragment == nil else { return nil }
        return url
    }

    func chatURL(for agent: Agent) -> URL? {
        chatURL(forSessionKey: agent.id)
    }

    func chatURL(forSessionKey sessionKey: String) -> URL? {
#if DEBUG
        // UI tests serve a stand-in Chat page from the test runner.
        if let page = ProcessInfo.processInfo.environment["TUNER_UITEST_CHAT_PAGE"],
           let components = URLComponents(string: page) {
            return chatURL(in: components, sessionKey: sessionKey)
        }
#endif
        guard let base = origin(chatServer),
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        components.path = "/"
        components.queryItems = [
            URLQueryItem(name: "gateway", value: gateway),
        ]
        return chatURL(in: components, sessionKey: sessionKey)
    }

    private func chatURL(in base: URLComponents, sessionKey: String) -> URL? {
        var components = base
        components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "session", value: sessionKey)]
        // Chat reads the query with URLSearchParams, which would otherwise turn a literal plus into a space.
        components.percentEncodedQueryItems = components.percentEncodedQueryItems?.map { item in
            guard item.name == "session" else { return item }
            return URLQueryItem(name: item.name, value: item.value?.replacingOccurrences(of: "+", with: "%2B"))
        }
        return components.url
    }
}

@MainActor
@Observable
final class TunerStore {
    private enum Keys {
        static let connection = "connection.v1"
        static let recent = "recentAgents.v1"
        static let roster = "rosterSnapshot.v1"
    }

    private struct RosterSnapshot: Codable {
        let schemaVersion: Int
        let connection: Connection
        let agents: [Agent]
    }

    private static let rosterSnapshotSchemaVersion = 1
    typealias RosterFetcher = @Sendable (Connection) async throws -> Data

    var connection: Connection
    var agents: [Agent] = []
    var selectedID: String?
    var pendingAgentLink: String?
    var recentIDs: [String]
    var error: String?
    var isLoading = false
    var isRosterStale = false
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let rosterFetcher: RosterFetcher
    @ObservationIgnored private var hasRosterSnapshot = false
    @ObservationIgnored private var rosterRevision: UInt64 = 0
    @ObservationIgnored private var refreshInProgress = false
    @ObservationIgnored private var refreshRequested = false

    init(
        defaults: UserDefaults = .standard,
        rosterFetcher: @escaping RosterFetcher = { connection in
            guard let server = connection.server else { throw ChatServerError.incomplete }
            return try await server.data(.roster)
        }
    ) {
        self.defaults = defaults
        self.rosterFetcher = rosterFetcher
        connection = defaults.data(forKey: Keys.connection)
            .flatMap { try? JSONDecoder().decode(Connection.self, from: $0) } ?? Connection()
        recentIDs = defaults.stringArray(forKey: Keys.recent) ?? []

        if connection.isComplete,
           let data = defaults.data(forKey: Keys.roster),
           let snapshot = try? JSONDecoder().decode(RosterSnapshot.self, from: data),
           snapshot.schemaVersion == Self.rosterSnapshotSchemaVersion,
           snapshot.connection == connection {
            agents = snapshot.agents.filter(Self.isVisibleRosterAgent)
            hasRosterSnapshot = true
            isRosterStale = true
        }
    }

    var selectedAgent: Agent? { agents.first { $0.id == selectedID } }
    var linkedAgent: Agent? {
        guard let pendingAgentLink else { return nil }
        return agents.first { $0.id.utf8.elementsEqual(pendingAgentLink.utf8) }
    }

    func takeLinkedAgent() -> Agent? {
        guard let agent = linkedAgent else { return nil }
        pendingAgentLink = nil
        return agent
    }
    /// Recent agents that are still active, newest first.
    var recentAgents: [Agent] {
        recentIDs.compactMap { id in agents.first { $0.id == id } }
    }

    /// Kept beyond the visible limit, so raising the limit in Settings brings older ones back.
    static let storedRecents = 50

    func save(_ value: Connection) {
        rosterRevision &+= 1
        if refreshInProgress { refreshRequested = true }
        connection = value
        defaults.set(try? JSONEncoder().encode(value), forKey: Keys.connection)
        defaults.removeObject(forKey: Keys.roster)
        hasRosterSnapshot = false
        selectedID = nil
        agents = []
        error = nil
        isRosterStale = false
    }

    /// Connects as Settings asks, taking from the Chat server what `draft` leaves open. Nothing changes
    /// unless the server answers.
    func connect(to draft: Connection) async throws {
        var new = draft
        guard let server = new.origin(new.chatServer) else { throw ChatServerError.notChat }
        // Another server's gateway and user are its own, so those left from the last one don't count.
        let moved = server.host?.lowercased() != connection.origin(connection.chatServer)?.host?.lowercased()
            || (server.port ?? 443) != (connection.origin(connection.chatServer)?.port ?? 443)
        let needsGateway = new.gateway.isEmpty || (moved && new.gateway == connection.gateway)
        let needsUser = new.tightbeamUser.isEmpty || (moved && new.tightbeamUser == connection.tightbeamUser)
        if needsGateway || needsUser {
            let defaults = try await ChatServer.defaults(at: server)
            if needsGateway { new.gateway = defaults.gateway ?? new.gateway }
            if needsUser { new.tightbeamUser = defaults.principalKey ?? new.tightbeamUser }
        }
        guard let asked = new.server else { throw ChatServerError.incomplete }
        _ = try await asked.data(.roster)
        try Task.checkCancellation()
        save(new)
        // Saved, so the new list is read even if Settings closes now.
        await Task { await refresh() }.value
    }

    func select(_ agent: Agent) {
        selectedID = agent.id
        recentIDs.removeAll { $0 == agent.id }
        recentIDs.insert(agent.id, at: 0)
        recentIDs = Array(recentIDs.prefix(Self.storedRecents))
        defaults.set(recentIDs, forKey: Keys.recent)
    }

    func removeRecent(_ sessionKey: String) {
        recentIDs.removeAll { $0 == sessionKey }
        defaults.set(recentIDs, forKey: Keys.recent)
    }

    func applyRosterEvent(_ frame: RepliedFrame) {
        switch frame {
        case .sessionSpawned(let agent), .sessionUpdated(let agent), .sessionHarnessChanged(let agent):
            rosterRevision &+= 1
            if refreshInProgress { refreshRequested = true }
            if Self.isVisibleRosterAgent(agent) {
                if let index = agents.firstIndex(where: { $0.id == agent.id }) {
                    // Live updates do not say which account an agent is pinned to; the list does.
                    var agent = agent
                    agent.pinnedAccountID = agent.pinnedAccountID ?? agents[index].pinnedAccountID
                    agents[index] = agent
                } else {
                    agents.append(agent)
                }
            } else {
                removeAgent(agent.id)
            }
        case .retired(let sessionKey):
            rosterRevision &+= 1
            if refreshInProgress { refreshRequested = true }
            removeAgent(sessionKey)
        default:
            break
        }
    }

    private func removeAgent(_ sessionKey: String) {
        agents.removeAll { $0.id == sessionKey }
        if selectedID == sessionKey { selectedID = nil }
    }

    private static func isVisibleRosterAgent(_ agent: Agent) -> Bool {
        agent.state == "active" && !agent.id.isEmpty && !agent.name.isEmpty
    }

    func persistRosterSnapshotIfAvailable() {
        guard hasRosterSnapshot else { return }
        let snapshot = RosterSnapshot(
            schemaVersion: Self.rosterSnapshotSchemaVersion,
            connection: connection,
            agents: agents
        )
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: Keys.roster)
    }

    func refresh() async {
        guard connection.isComplete else { return }
        guard !refreshInProgress else {
            refreshRequested = true
            return
        }
        refreshInProgress = true
        isLoading = true
        repeat {
            refreshRequested = false
            guard connection.isComplete else { break }
            let requestedConnection = connection
            let requestedRevision = rosterRevision
            do {
                let data = try await rosterFetcher(requestedConnection)
                guard !Task.isCancelled else { break }
                guard requestedRevision == rosterRevision else {
                    refreshRequested = true
                    continue
                }
                guard let roster = try? JSONDecoder().decode(Roster.self, from: data) else { throw ChatServerError.tooOld }
                agents = roster.agents.filter(Self.isVisibleRosterAgent)
                if let selectedID, !agents.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
                error = roster.isFromOlderChat ? ChatServerError.tooOld.localizedDescription : nil
                isRosterStale = false
                hasRosterSnapshot = true
                persistRosterSnapshotIfAvailable()
            } catch {
                guard !Task.isCancelled else { break }
                guard requestedRevision == rosterRevision else {
                    refreshRequested = true
                    continue
                }
                self.error = error.localizedDescription
                isRosterStale = hasRosterSnapshot
            }
        } while refreshRequested && !Task.isCancelled
        refreshInProgress = false
        isLoading = false
    }
}

/// Photos in each agent's draft, kept in Application Support so they survive Tuner ending as the
/// text draft does. One folder per agent holds a manifest and one file per photo.
/// Send state is not kept: after a relaunch, sending the restored draft is a new message with a new
/// correlation, as it is for a restored text draft.
final class PhotoDraftStore {
    private struct Entry: Codable {
        let id: UUID
        let filename: String
        let mimeType: String
    }

    private let root: URL
    private var loaded: [String: [ChatHostBridge.Attachment]] = [:]

    init(root: URL = URL.applicationSupportDirectory.appending(path: "ComposerPhotoDrafts", directoryHint: .isDirectory)) {
        self.root = root
    }

    private func folder(for agentID: String) -> URL {
        root.appending(path: Data(agentID.utf8).map { String(format: "%02x", $0) }.joined(), directoryHint: .isDirectory)
    }

    func load(_ agentID: String) -> [ChatHostBridge.Attachment] {
        if let cached = loaded[agentID] { return cached }
        let folder = folder(for: agentID)
        let entries = (try? Data(contentsOf: folder.appending(path: "manifest.json")))
            .flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        let attachments = entries.compactMap { entry in
            (try? Data(contentsOf: folder.appending(path: entry.id.uuidString))).map {
                ChatHostBridge.Attachment(id: entry.id, filename: entry.filename, mimeType: entry.mimeType, data: $0)
            }
        }
        loaded[agentID] = attachments
        return attachments
    }

    func save(_ attachments: [ChatHostBridge.Attachment], for agentID: String) {
        loaded[agentID] = attachments
        let folder = folder(for: agentID)
        let manager = FileManager.default
        guard !attachments.isEmpty else {
            try? manager.removeItem(at: folder)
            return
        }
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            for attachment in attachments {
                let file = folder.appending(path: attachment.id.uuidString)
                if !manager.fileExists(atPath: file.path(percentEncoded: false)) {
                    try attachment.data.write(to: file, options: .atomic)
                }
            }
            let manifest = attachments.map { Entry(id: $0.id, filename: $0.filename, mimeType: $0.mimeType) }
            try JSONEncoder().encode(manifest).write(to: folder.appending(path: "manifest.json"), options: .atomic)
            let kept = Set(attachments.map(\.id.uuidString) + ["manifest.json"])
            for name in (try? manager.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? [] where !kept.contains(name) {
                try? manager.removeItem(at: folder.appending(path: name))
            }
        } catch {
            // The photos stay in the draft for this run; only their survival across a relaunch is lost.
        }
    }
}
