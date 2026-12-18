import Foundation
import Observation
import SwiftUI

enum ChatFlameState: String, Equatable, Hashable, Sendable {
    case none
    case working   // Yellow flame: prompt submitted / waiting for reply
    case answered  // Green flame: agent has answered, not yet interacted with
}

enum VisionWindowID {
    static let spotlight = "vision-spotlight"
    static let chat = "vision-chat"
    static let immersive = "vision-immersive"
    static let browser = "vision-browser"
}

enum SpotlightAgentSearch {
    /// Filters active agents matching every whitespace-separated query word against
    /// `name` or `archetype` (case-insensitively), ranking exact and prefix name
    /// matches first, then alphabetically.
    static func matching(_ agents: [Agent], query: String) -> [Agent] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let words = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }

        let matched = agents.filter { agent in
            guard agent.state == "active" else { return false }
            return words.allSatisfy { word in
                agent.name.localizedCaseInsensitiveContains(word)
                    || (agent.archetype?.localizedCaseInsensitiveContains(word) == true)
            }
        }

        return matched.sorted { lhs, rhs in
            let leftRank = matchRank(name: lhs.name, query: trimmed)
            let rightRank = matchRank(name: rhs.name, query: trimmed)
            if leftRank != rightRank { return leftRank < rightRank }
            let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    private static func matchRank(name: String, query: String) -> Int {
        if name.compare(query, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame {
            return 0
        }
        if name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil {
            return 1
        }
        return 2
    }
}

@MainActor @Observable
final class VisionAppModel {
    private static let draftsKey = "composerDrafts"
    typealias PlanUsageFetcher = @Sendable (Connection) async throws -> PlanUsage

    let store: TunerStore
    let repliedFeed: RepliedFeed
    var openChatIDs: [String] = []
    /// Browser windows open now, in the order they opened: ordinary windows in the Shared Space,
    /// panels in the Immersive Space.
    var openBrowsers: [BrowserWindowRequest] = []
    var isImmersiveActive = false
    /// The window to bring in front in the Immersive Space: an agent ID, or a browser window's key.
    var pendingFocusAgentID: String?
    var showingSettings = false
    var whatsNew: [ReleaseNote] = []
    /// The last reading of every account's plan usage, for the pie on each chat window.
    private(set) var planUsage: PlanUsage?

    private var textDrafts: [String: String]
    private var attachmentDrafts: [String: [ChatHostBridge.Attachment]] = [:]
    private var draftPastes: [String: ComposerPasteState] = [:]

    /// Last known names, so a chat window keeps its title after its agent leaves the roster.
    /// Views write this while drawing, so it must not itself cause a redraw.
    @ObservationIgnored private var knownAgentNames: [String: String] = [:]
    /// Open chats by last use, the latest first. Nothing draws from this order directly.
    @ObservationIgnored private var chatUseOrder: [String] = []
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let photoDrafts: PhotoDraftStore
    @ObservationIgnored private var started = false
    @ObservationIgnored private var feedTask: Task<Void, Never>?
    @ObservationIgnored private var planUsageTask: Task<Void, Never>?
    @ObservationIgnored private var planUsageRead: Task<Void, Never>?
    @ObservationIgnored private var planUsageExpiry: Task<Void, Never>?
    @ObservationIgnored private let planUsageFetcher: PlanUsageFetcher
    @ObservationIgnored private let planUsageInterval: Duration
    @ObservationIgnored private var activeFeedConnection: Connection?
    @ObservationIgnored private var suppressSharedWindowClose = false
    @ObservationIgnored private var sharedWindowsNeedRestore = false
    @ObservationIgnored private var chatsToRestore: [String] = []
    /// Each open browser window's page, kept here so the page, its history and anything typed in
    /// it carry over when the window moves between the Shared Space and the Immersive Space.
    @ObservationIgnored private var browserPages: [UUID: BrowserPage] = [:]

    init(
        store: TunerStore = TunerStore(),
        repliedFeed: RepliedFeed = RepliedFeed(),
        defaults: UserDefaults = .standard,
        photoDrafts: PhotoDraftStore = PhotoDraftStore(),
        planUsageFetcher: @escaping PlanUsageFetcher = { try await PlanUsage.fetch(connection: $0) },
        planUsageInterval: Duration = .seconds(60)
    ) {
        self.planUsageFetcher = planUsageFetcher
        self.planUsageInterval = planUsageInterval
        self.store = store
        self.repliedFeed = repliedFeed
        self.defaults = defaults
        self.photoDrafts = photoDrafts
        self.textDrafts = defaults.data(forKey: Self.draftsKey)
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        // On visionOS, keep open chat windows visible in Replies so alternate indicators stay available.
        repliedFeed.updateShownSessionKey(nil)
    }

    func startIfNeeded() {
        guard !started else { return }
        started = true
        whatsNew = ReleaseNotes.takeUnseen(firstInstall: !store.connection.isComplete)
        if store.connection.isComplete {
            Task { await store.refresh() }
            syncFeed()
        } else {
            showingSettings = true
        }
    }

    func syncFeed() {
        repliedFeed.updateShownSessionKey(nil)
        guard store.connection.isComplete else {
            feedTask?.cancel()
            feedTask = nil
            stopFollowingPlanUsage()
            activeFeedConnection = nil
            return
        }
        guard activeFeedConnection != store.connection || feedTask == nil else { return }
        feedTask?.cancel()
        let connection = store.connection
        activeFeedConnection = connection
        followPlanUsage(of: connection)
        feedTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.repliedFeed.run(
                connection: connection,
                sessionKeys: { self.store.agents.map(\.id) },
                recentSessionKeys: { self.repliedSnapshotRecentSessionKeys },
                onRosterEvent: { frame in self.store.applyRosterEvent(frame) },
                onReconnect: { await self.store.refresh() }
            )
        }
    }

    /// Keeps `planUsage` current. The gateway takes a new reading from each provider about every
    /// 15 minutes; asking each minute shows it, or a switch to another account, soon after. Each
    /// minute's read goes ahead whether or not the one before it ever returned. When reads fail the
    /// last one stays for as long as it counts.
    private func followPlanUsage(of connection: Connection) {
        stopFollowingPlanUsage()
        planUsageTask = Task { [weak self, planUsageInterval] in
            while !Task.isCancelled {
                self?.readPlanUsage(of: connection)
                try? await Task.sleep(for: planUsageInterval)
            }
        }
    }

    private func stopFollowingPlanUsage() {
        for task in [planUsageTask, planUsageRead, planUsageExpiry] { task?.cancel() }
        planUsage = nil
    }

    private func readPlanUsage(of connection: Connection) {
        planUsageRead?.cancel()
        planUsageRead = Task { [weak self, planUsageFetcher] in
            guard let reading = try? await planUsageFetcher(connection), !Task.isCancelled else { return }
            self?.show(reading)
        }
    }

    /// Shows `reading`, and drops each part of it, which redraws the pies, the moment it stops
    /// counting.
    private func show(_ reading: PlanUsage) {
        planUsage = reading.current(at: .now)
        planUsageExpiry?.cancel()
        planUsageExpiry = Task { [weak self] in
            for end in reading.endDates where end > .now {
                try? await Task.sleep(for: .seconds(end.timeIntervalSinceNow))
                guard !Task.isCancelled else { return }
                self?.planUsage = reading.current(at: max(end, .now))
            }
        }
    }

    /// The share, from 0 to 1, of plan usage left on the account this chat runs on.
    func planUsageRemaining(for agentID: String) -> Double? {
        guard let planUsage, let agent = agent(for: agentID) else { return nil }
        return planUsage.remaining(for: agent)
    }

    func flameState(for agentID: String) -> ChatFlameState {
        if repliedFeed.state.isWaitingForReply(agentID) {
            return .working
        }
        if repliedFeed.state.rowIndicator(for: agentID) == .reply {
            return .answered
        }
        return .none
    }

    /// Each open chat window's flame, for telling when one catches fire.
    var openChatFlameStates: [String: ChatFlameState] {
        Dictionary(openChatIDs.map { ($0, flameState(for: $0)) }, uniquingKeysWith: { first, _ in first })
    }

    func openAgent(_ agent: Agent) {
        knownAgentNames[agent.id] = agent.name
        store.select(agent)
        openAgent(id: agent.id)
    }

    func openAgent(id: String) {
        if let agent = store.agents.first(where: { $0.id == id }) {
            knownAgentNames[id] = agent.name
        }
        if !openChatIDs.contains(id) {
            openChatIDs.append(id)
        }
        noteChatUse(id)
        pendingFocusAgentID = id
    }

    func markSharedWindowOpened(_ agentID: String) {
        if let agent = store.agents.first(where: { $0.id == agentID }) {
            knownAgentNames[agentID] = agent.name
        }
        if !openChatIDs.contains(agentID) {
            openChatIDs.append(agentID)
            noteChatUse(agentID)
        }
    }

    func markSharedWindowClosed(_ agentID: String) {
        guard !isImmersiveActive, !suppressSharedWindowClose else { return }
        openChatIDs.removeAll { $0 == agentID }
        if pendingFocusAgentID == agentID {
            pendingFocusAgentID = nil
        }
    }

    func closeChatWindow(for agentID: String) {
        openChatIDs.removeAll { $0 == agentID }
        if pendingFocusAgentID == agentID {
            pendingFocusAgentID = nil
        }
    }

    /// Opens `url` in a new browser window and asks for it in front, like a newly opened chat.
    @discardableResult
    func openBrowser(_ url: URL) -> BrowserWindowRequest {
        let request = BrowserWindowRequest(url: url)
        openBrowsers.append(request)
        noteChatUse(request.windowKey)
        pendingFocusAgentID = request.windowKey
        return request
    }

    /// The page shown in `request`'s window, made the first time it is asked for.
    func browserPage(for request: BrowserWindowRequest) -> BrowserPage {
        if let page = browserPages[request.id] { return page }
        let page = BrowserPage(url: request.url)
        browserPages[request.id] = page
        return page
    }

    func browserRequest(forWindowKey key: String) -> BrowserWindowRequest? {
        openBrowsers.first { $0.windowKey == key }
    }

    /// A browser window appeared in the Shared Space showing `page`, perhaps restored by the
    /// system at launch or back from the background.
    func markSharedBrowserOpened(_ request: BrowserWindowRequest, showing page: BrowserPage) {
        browserPages[request.id] = page
        guard !openBrowsers.contains(where: { $0.id == request.id }) else { return }
        openBrowsers.append(request)
        noteChatUse(request.windowKey)
    }

    func markSharedBrowserClosed(_ request: BrowserWindowRequest) {
        guard !isImmersiveActive, !suppressSharedWindowClose else { return }
        closeBrowser(request.windowKey)
    }

    func closeBrowser(_ key: String) {
        guard let request = browserRequest(forWindowKey: key) else { return }
        openBrowsers.removeAll { $0.id == request.id }
        browserPages[request.id] = nil
        if pendingFocusAgentID == key {
            pendingFocusAgentID = nil
        }
    }

    /// Every open window, chats then browsers, by the key the Immersive Space places it by.
    var openWindowKeys: [String] {
        openChatIDs + openBrowsers.map(\.windowKey)
    }

    /// Every open window, the most recently used one first.
    var openWindowKeysByRecentUse: [String] {
        let open = Set(openWindowKeys)
        return chatUseOrder.filter(open.contains)
    }

    func recordWindowInteraction(for agentID: String) {
        noteChatUse(agentID)
        // This runs on every keystroke, and any write to the reply state redraws every window.
        guard repliedFeed.state.hasUnreadReply(agentID) else { return }
        repliedFeed.markOpened(agentID)
    }

    /// The open chats, the most recently used one first.
    var openChatIDsByRecentUse: [String] {
        chatUseOrder.filter(openChatIDs.contains)
    }

    private func noteChatUse(_ agentID: String) {
        chatUseOrder.removeAll { $0 == agentID }
        chatUseOrder.insert(agentID, at: 0)
    }

    func agent(for id: String) -> Agent? {
        if let found = store.agents.first(where: { $0.id == id }) {
            knownAgentNames[id] = found.name
            return found
        }
        return nil
    }

    func displayName(for agentID: String) -> String {
        if let current = store.agents.first(where: { $0.id == agentID }) {
            knownAgentNames[agentID] = current.name
            return current.name
        }
        return knownAgentNames[agentID] ?? agentID
    }

    func chatURL(for agentID: String) -> URL? {
        store.connection.chatURL(forSessionKey: agentID)
    }

    func searchAgents(matching query: String) -> [Agent] {
        SpotlightAgentSearch.matching(store.agents, query: query)
    }

    var repliesAgents: [Agent] {
        repliedFeed.state.agents(from: store.agents)
    }

    func draftBinding(for agentID: String) -> Binding<String> {
        Binding(
            get: { self.textDrafts[agentID] ?? "" },
            set: { value in
                self.textDrafts[agentID] = value.isEmpty ? nil : value
                let encoded = (try? JSONEncoder().encode(self.textDrafts)) ?? Data()
                self.defaults.set(encoded, forKey: Self.draftsKey)
            }
        )
    }

    func attachmentsBinding(for agentID: String) -> Binding<[ChatHostBridge.Attachment]> {
        Binding(
            get: { self.attachmentDrafts[agentID] ?? self.photoDrafts.load(agentID) },
            set: { attachments in
                self.attachmentDrafts[agentID] = attachments
                self.photoDrafts.save(attachments, for: agentID)
            }
        )
    }

    func pasteBinding(for agentID: String) -> Binding<ComposerPasteState> {
        Binding(
            get: { self.draftPastes[agentID] ?? ComposerPasteState() },
            set: { self.draftPastes[agentID] = $0.isEmpty ? nil : $0 }
        )
    }

    func beginEnteringImmersive() {
        suppressSharedWindowClose = true
    }

    func finishEnteringImmersive() {
        isImmersiveActive = true
        suppressSharedWindowClose = false
        sharedWindowsNeedRestore = true
    }

    func cancelEnteringImmersive() {
        isImmersiveActive = false
        suppressSharedWindowClose = false
    }

    func beginExitingImmersive() {
        isImmersiveActive = false
        suppressSharedWindowClose = true
    }

    func finishExitingImmersive() {
        isImmersiveActive = false
        suppressSharedWindowClose = false
    }

    /// True once after each visit to the Immersive Space, so the Shared Space windows come back
    /// exactly once whether the person left with the button or the system ended the space.
    func takeSharedWindowRestore() -> Bool {
        guard sharedWindowsNeedRestore else { return false }
        sharedWindowsNeedRestore = false
        chatsToRestore = openChatIDs
        return true
    }

    /// The next chat window to bring back. Windows return one at a time, each opened by the one
    /// before it, because a window can only be placed beside windows that are already there.
    func takeNextChatToRestore() -> String? {
        chatsToRestore.isEmpty ? nil : chatsToRestore.removeFirst()
    }

    private var repliedSnapshotRecentSessionKeys: [String] {
        var keys: [String] = []
        var seen = Set<String>()
        for id in openChatIDs + store.recentAgents.map(\.id) {
            if seen.insert(id).inserted {
                keys.append(id)
            }
        }
        return Array(keys.prefix(RepliedSnapshotSelection.maximumRecentSessions))
    }
}
