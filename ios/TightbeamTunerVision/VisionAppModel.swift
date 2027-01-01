import Foundation
import Observation
import SwiftUI

enum ChatFlameState: String, Equatable, Hashable, Sendable {
    case none
    case working   // Yellow flame: prompt submitted / waiting for reply
    case answered  // Green flame: agent has answered, not yet interacted with
}

enum VisionWindowID {
    /// Tuner's one window outside the Immersive Space: the agent list beside a chat or web page.
    /// Keeps the id the agent list window had before, so a window the system saved then opens it.
    static let main = "vision-spotlight"
    static let immersive = "vision-immersive"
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
    /// Pages opened in the browser, offered back as the agent search fields are typed in.
    let browserHistory: BrowserHistory
    /// The scenes agents send in their chats, shown in the Immersive Space.
    let playground: ScenePlayground
    /// SharePlay in a FaceTime call, for spatial Personas in the Immersive Space.
    let sharePlay = SpatialPersonaSharePlay()
    /// Windows shared with others during SharePlay, and the ones they share.
    let windowSharing = WindowSharing()
    /// The chats floating in the Immersive Space. They stay open between visits: the window outside
    /// shows one chat or page at a time and has no set of its own.
    var openChatIDs: [String] = []
    /// The web pages floating in the Immersive Space, in the order they opened.
    var openBrowsers: [BrowserWindowRequest] = []
    /// The web pages open in the window outside the Immersive Space, in the order they opened. Each
    /// stays open until it is closed, also while a chat or another page is on the right.
    private(set) var windowPages: [BrowserWindowRequest] = []
    /// The one of them on the right, in place of a chat.
    private(set) var shownPage: BrowserWindowRequest?
    var isImmersiveActive = false
    /// The system has been asked to open the Immersive Space and has not answered yet.
    private(set) var isOpeningImmersive = false
    /// The window to bring in front in the Immersive Space: an agent ID, or a browser window's key.
    var pendingFocusAgentID: String?
    /// Settings is open over the window outside the Immersive Space.
    var showingSettings = false
    /// Settings is open in the Immersive Space, as a window floating among the chats. It closes
    /// with the space.
    private(set) var isSettingsFloating = false
    /// What the Immersive Space places Settings by, beside the chats' agent IDs.
    nonisolated static let settingsWindowKey = "settings"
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
    /// The window outside closed for a visit to the Immersive Space and has not come back yet.
    private(set) var isWindowClosedForImmersive = false
    /// Counts visits to the Immersive Space. The system can tell a visit's view that it
    /// disappeared only after the next visit has begun, and what one visit has left to do must not
    /// touch the next: a window opened then takes the keyboard from the Immersive Space.
    @ObservationIgnored private(set) var immersiveVisit = 0
    /// The last visit that ended, which can be before the system reports that it opened.
    @ObservationIgnored private var endedImmersiveVisit = 0
    /// The agent chosen in the list when the visit began. Opening an agent in the Immersive Space
    /// chooses it too.
    @ObservationIgnored private var selectedIDBeforeImmersive: String?
    /// Each open web page, kept here so the page, its history and anything typed in it carry over
    /// when it moves between the window outside and the Immersive Space.
    private struct SceneChat {
        weak var bridge: ChatHostBridge?
    }

    private var sceneChats: [String: SceneChat] = [:]
    @ObservationIgnored private var sceneActivityDirty = true
    @ObservationIgnored private var sceneActivities = SceneWindowActivities()
    @ObservationIgnored private var browserPages: [UUID: BrowserPage] = [:]
    /// The pages open at the last quit as they were then, until each is shown again.
    @ObservationIgnored private var restoredPages: [UUID: SavedEnvironment.Page] = [:]
    /// Counts the pages made, so the saved environment follows the address and zoom of each new one.
    private var browserPagesMade = 0
    @ObservationIgnored private var savedEnvironment: SavedEnvironment?
    /// Tuner quit in the Immersive Space and has not gone back into it yet, or is on its way in.
    private var resumesImmersive = false
    /// Saved as being in the Immersive Space. It stays true after the space ends until the window
    /// outside is back, because quitting Tuner in the space ends the space first.
    private var wasInImmersive = false

    init(
        store: TunerStore = TunerStore(),
        repliedFeed: RepliedFeed = RepliedFeed(),
        defaults: UserDefaults = .standard,
        photoDrafts: PhotoDraftStore = PhotoDraftStore(),
        browserHistory: BrowserHistory = BrowserHistory(),
        planUsageFetcher: @escaping PlanUsageFetcher = { try await PlanUsage.fetch(connection: $0) },
        planUsageInterval: Duration = .seconds(60)
    ) {
        self.planUsageFetcher = planUsageFetcher
        self.planUsageInterval = planUsageInterval
        self.store = store
        self.repliedFeed = repliedFeed
        self.browserHistory = browserHistory
        self.defaults = defaults
        playground = ScenePlayground(defaults: defaults)
        self.photoDrafts = photoDrafts
        self.textDrafts = defaults.data(forKey: Self.draftsKey)
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        restoreEnvironment()
        // Chats floating in the Immersive Space stay listed in Replies, so their indicators stay
        // available. Only the window outside marks a chat as shown.
        repliedFeed.updateShownSessionKey(nil)
        keepEnvironmentSaved()
    }

    // MARK: - The environment across launches

    /// Opens what was open when Tuner quit. Nothing loads until it is shown.
    private func restoreEnvironment() {
        guard let saved = SavedEnvironment.load(from: defaults) else { return }
        savedEnvironment = saved
        openChatIDs = saved.chats
        knownAgentNames = saved.chatNames
        openBrowsers = saved.pages.map(\.request)
        chatUseOrder = saved.useOrder
        let windowPages = saved.windowPages ?? [saved.shownPage].compactMap { $0 }
        self.windowPages = windowPages.map(\.request)
        shownPage = saved.shownPage?.request
        store.selectedID = saved.selectedAgentID
        for page in saved.pages + windowPages {
            restoredPages[page.request.id] = page
        }
        resumesImmersive = saved.isImmersive
        wasInImmersive = saved.isImmersive
    }

    /// Saves what is open now, and again after each change to it.
    private func keepEnvironmentSaved() {
        withObservationTracking {
            saveEnvironment()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.keepEnvironmentSaved() }
        }
    }

    /// An open page as it is now, or as it was at the last quit until it is shown again.
    private func saved(_ request: BrowserWindowRequest) -> SavedEnvironment.Page {
        _ = browserPagesMade
        guard let page = browserPages[request.id] else {
            return restoredPages[request.id] ?? SavedEnvironment.Page(request: request, url: request.url)
        }
        return SavedEnvironment.Page(request: request, url: page.url ?? request.url, zoom: page.zoom,
                                     title: page.title, icon: page.siteIconData)
    }

    private func saveEnvironment() {
        let environment = SavedEnvironment(
            chats: openChatIDs,
            chatNames: Dictionary(uniqueKeysWithValues: Set(openChatIDs).map { ($0, displayName(for: $0)) }),
            pages: openBrowsers.map(saved),
            useOrder: openWindowKeysByRecentUse,
            windowPages: windowPages.map(saved),
            shownPage: shownPage.map(saved),
            // During a visit, what the window had before it: opening an agent there chooses it too.
            selectedAgentID: isWindowClosedForImmersive ? selectedIDBeforeImmersive : store.selectedID,
            isImmersive: wasInImmersive
        )
        guard environment != savedEnvironment else { return }
        savedEnvironment = environment
        environment.save(to: defaults)
    }

    /// The window outside is in front. True after a launch that follows quitting in the Immersive
    /// Space, to go back into it. Going in closes the window, so release notes shown in it after an
    /// update are read first, and Settings is finished first when the connection is incomplete.
    func windowAppeared() -> Bool {
        if resumesImmersive { return !isOpeningImmersive && whatsNew.isEmpty && !showingSettings }
        // With no visit open or opening, this is where Tuner is now.
        if immersiveVisit == endedImmersiveVisit { wasInImmersive = false }
        return false
    }

    func startIfNeeded() {
        guard !started else { return }
        started = true
#if DEBUG
        UITestZoomKeys.start(model: self)
        UITestControls.playground = playground
#endif
        whatsNew = ReleaseNotes.takeUnseen(firstInstall: !store.connection.isComplete)
        if store.connection.isComplete {
            Task { await store.refresh() }
            syncFeed()
        } else {
            showingSettings = true
        }
    }

    /// The server was changed in Settings. Chats floating in the Immersive Space belong to the old
    /// one and cannot open on the new one, so they close. Web pages stay.
    func connectionChanged(from old: Connection, to new: Connection) {
        if old.gateway != new.gateway || old.chatServer != new.chatServer {
            for id in openChatIDs { closeChatWindow(for: id) }
        }
        syncFeed()
    }

    func syncFeed() {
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

    func bindSceneChat(_ bridge: ChatHostBridge, window: String) {
        sceneChats[window] = SceneChat(bridge: bridge)
    }

    func unbindSceneChat(_ bridge: ChatHostBridge, window: String) {
        if sceneChats[window]?.bridge === bridge { sceneChats[window] = nil }
    }

    /// The bridge of the chat shown in the Immersive window `window`, whose web view is its conversation.
    func sceneChatBridge(for window: String) -> ChatHostBridge? {
        sceneChats[window]?.bridge
    }

    func sceneWindowActivitySnapshot() -> SceneWindowActivities {
        guard sceneActivityDirty else { return sceneActivities }
        let values = withObservationTracking {
            let waiting = repliedFeed.state.pendingPromptSessionKeys()
            var values: [String: SceneWindowActivity] = [:]
            for id in openChatIDs {
                let unread = repliedFeed.state.hasUnreadReply(id)
                let bridge = sceneChats[id]?.bridge
                let replyMode = waiting.contains(id) ? "awaitingReply" : unread ? "unread" : bridge == nil ? "unknown" : "idle"
                values[id] = SceneWindowActivity(
                    kind: "chat", mode: bridge?.windowActivityMode(for: id) ?? replyMode, unread: unread,
                    submissionSequence: repliedFeed.nativeSubmissionSequences[id],
                    promptSequence: repliedFeed.latestPromptSequences[id],
                    replySequence: repliedFeed.state.latestAssistantSequence(for: id)
                )
            }
            _ = browserPagesMade
            for request in openBrowsers {
                guard let page = browserPages[request.id] else { continue }
                let phase = page.navigationPhase
                let progress: Double? = phase == .loading ? page.loadProgress : nil
                values[request.windowKey] = SceneWindowActivity(
                    kind: "browser", mode: phase.rawValue, progress: progress.flatMap { $0.isFinite ? $0 : nil }
                )
            }
            return values
        } onChange: { [weak self] in
            // The model, feed and WebKit observations all change on the main actor.
            MainActor.assumeIsolated { self?.sceneActivityDirty = true }
        }
        sceneActivityDirty = false
        if values != sceneActivities.values {
            sceneActivities = SceneWindowActivities(revision: sceneActivities.revision + 1, values: values)
        }
        return sceneActivities
    }

    func flameState(for agentID: String) -> ChatFlameState {
        if repliedFeed.state.isWaitingForReply(agentID) {
            return .working
        }
        if repliedFeed.state.ordinaryRowIndicator(for: agentID) == .reply {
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

    /// System URL handlers and Immersive search use the same dispatch. The return value tells the
    /// ordinary window to enter Immersive for a scene-open link.
    @discardableResult
    func openNativeURL(_ url: URL) -> Bool {
        if let key = TunerLink.agentSession(in: url) {
            store.pendingAgentLink = key
            openLinkedAgentIfReady()
            return false
        }
        return playground.open(url) == .scene && !isImmersiveActive && !isOpeningImmersive
    }

    func openLinkedAgentIfReady() {
        guard let agent = store.takeLinkedAgent() else { return }
        if isImmersiveActive || isOpeningImmersive {
            openAgent(agent)
        } else {
            chooseChat(agent.id)
        }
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

    /// Opens Settings where Tuner is now: in front in the Immersive Space, as a new window or
    /// wherever it is already open there, or over the window outside it.
    func openSettings() {
        guard isImmersiveActive || isOpeningImmersive else {
            showingSettings = true
            return
        }
        isSettingsFloating = true
        noteChatUse(Self.settingsWindowKey)
        pendingFocusAgentID = Self.settingsWindowKey
    }

    func closeFloatingSettings() {
        isSettingsFloating = false
        if pendingFocusAgentID == Self.settingsWindowKey { pendingFocusAgentID = nil }
    }

    func closeChatWindow(for agentID: String) {
        sceneChats[agentID] = nil
        openChatIDs.removeAll { $0 == agentID }
        if pendingFocusAgentID == agentID {
            pendingFocusAgentID = nil
        }
    }

    /// Opens `url` where pages go: a new panel in front in the Immersive Space, like a newly opened
    /// chat, or the right side of the window outside it.
    @discardableResult
    func openBrowser(_ url: URL) -> BrowserWindowRequest {
        let request = BrowserWindowRequest(url: url)
        if isImmersiveActive {
            addImmersiveBrowser(request)
        } else {
            showPage(request)
        }
        return request
    }

    private func addImmersiveBrowser(_ request: BrowserWindowRequest) {
        if !openBrowsers.contains(where: { $0.id == request.id }) { openBrowsers.append(request) }
        noteChatUse(request.windowKey)
        pendingFocusAgentID = request.windowKey
    }

    /// The pages in the window's list. The window makes the shown page as it draws itself; made only
    /// after the list has read it, the page's title and icon would not reach its row.
    var listedPages: [SavedEnvironment.Page] {
        if let shownPage { _ = browserPage(for: shownPage) }
        return windowPages.map(saved)
    }

    /// Shows `request`'s page on the right of the window outside the Immersive Space, as it was left.
    func showPage(_ request: BrowserWindowRequest) {
        if !windowPages.contains(where: { $0.id == request.id }) { windowPages.append(request) }
        shownPage = request
        store.selectedID = nil
    }

    /// Every choice of a chat outside the Immersive Space: from the list, from Replies or with Return.
    /// The chat replaces a page on the right, which stays open, and its replies are read, also when it was chosen already.
    func chooseChat(_ id: String?) {
        store.selectedID = id
        guard let id, let agent = store.agents.first(where: { $0.id == id }) else { return }
        shownPage = nil
        store.select(agent)
        repliedFeed.markOpened(id)
    }

    /// Closes a page open in the window outside. One that also floats in the Immersive Space stays there.
    func closeWindowPage(_ key: String) {
        guard let request = windowPages.first(where: { $0.windowKey == key }) else { return }
        windowPages.removeAll { $0.id == request.id }
        if shownPage?.id == request.id { shownPage = nil }
        releasePage(request)
    }

    /// Drops a closed page unless it is still open in the window outside or in the Immersive Space.
    private func releasePage(_ request: BrowserWindowRequest) {
        guard !(windowPages + openBrowsers).contains(where: { $0.id == request.id }) else { return }
        browserPages[request.id] = nil
        restoredPages[request.id] = nil
    }

    /// The page shown in `request`'s window, made the first time it is asked for.
    func browserPage(for request: BrowserWindowRequest) -> BrowserPage {
        if let page = browserPages[request.id] { return page }
        let restored = restoredPages.removeValue(forKey: request.id)
        let page = BrowserPage(url: restored?.url ?? request.url, zoom: restored?.zoom ?? 1,
                               title: restored?.title, siteIconData: restored?.icon, history: browserHistory)
        page.onInteraction = { [weak self] in self?.recordWindowInteraction(for: request.windowKey) }
        page.onOpenLink = { [weak self] in self?.openBrowser($0) }
        browserPages[request.id] = page
        browserPagesMade += 1
        return page
    }

    /// The name an open window goes by: its agent's, or its site's for a browser window.
    func windowName(forKey key: String) -> String {
        browserPage(forWindowKey: key)?.siteName ?? displayName(for: key)
    }

    func browserPage(forWindowKey key: String) -> BrowserPage? {
        browserRequest(forWindowKey: key).map(browserPage(for:))
    }

    func browserRequest(forWindowKey key: String) -> BrowserWindowRequest? {
        openBrowsers.first { $0.windowKey == key }
    }

    func closeBrowser(_ key: String) {
        guard let request = browserRequest(forWindowKey: key) else { return }
        openBrowsers.removeAll { $0.id == request.id }
        releasePage(request)
        if pendingFocusAgentID == key {
            pendingFocusAgentID = nil
        }
    }

    /// Every open window, chats, browsers, then Settings, by the key the Immersive Space places it by.
    var openWindowKeys: [String] {
        openChatIDs + openBrowsers.map(\.windowKey) + (isSettingsFloating ? [Self.settingsWindowKey] : [])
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

    /// The web page the keyboard zooms: in the Immersive Space the window used last, when that is a
    /// page, and outside it the page on the right. Nil when a chat is selected instead.
    private var selectedPage: BrowserPage? {
        isImmersiveActive
            ? openWindowKeysByRecentUse.first.flatMap(browserPage(forWindowKey:))
            : shownPage.map(browserPage(for:))
    }

    /// Zooms the selected web page alone, or else every chat.
    func changeZoom(_ change: ChatPageZoomChange) {
        if let page = selectedPage {
            page.changeZoom(change)
        } else {
            ChatWebView.Coordinator.changeTextZoom(change)
        }
    }

    /// Makes a window, by its key, the one used last, which is the selected one in the Immersive Space.
    func noteChatUse(_ agentID: String) {
        guard chatUseOrder.first != agentID else { return }
        chatUseOrder.removeAll { $0 == agentID }
        chatUseOrder.insert(agentID, at: 0)
        saveEnvironment()
    }

    func agent(for id: String) -> Agent? {
        if let found = store.agents.first(where: { $0.id == id }) {
            knownAgentNames[id] = found.name
            return found
        }
        return nil
    }

    func displayName(for agentID: String) -> String {
        if agentID == Self.settingsWindowKey { return "Settings" }
        if let current = store.agents.first(where: { $0.id == agentID }) {
            knownAgentNames[agentID] = current.name
            return current.name
        }
        return knownAgentNames[agentID] ?? agentID
    }

    /// The chat on the right while the window is in front, as on iPad: its replies are read as they
    /// arrive instead of being listed in Replies. None while the window is closed for Immersive, even
    /// if the system takes a moment to close it, or is only passing on the way back in after a launch.
    func shownChatID(windowInFront: Bool) -> String? {
        guard windowInFront, !isWindowClosedForImmersive, !resumesImmersive, shownPage == nil,
              let agent = store.selectedAgent, chatURL(for: agent.id) != nil else { return nil }
        return agent.id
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

    /// The unsent draft in the agent's composer.
    func draft(for agentID: String) -> String {
        textDrafts[agentID] ?? ""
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

    /// The chat or page on the right joins the windows floating in the Immersive Space, in front.
    /// Windows left open there on earlier visits are still there. Going back in after a launch
    /// opens only the windows that were there when Tuner quit. Gives the new visit's number, or
    /// nil while a visit is already opening or open, as after a second tap on the button.
    func prepareToEnterImmersive(resuming: Bool = false) -> Int? {
        guard !isOpeningImmersive, !isImmersiveActive else { return nil }
        isOpeningImmersive = true
        immersiveVisit += 1
        selectedIDBeforeImmersive = store.selectedID
        guard !resuming else { return immersiveVisit }
#if DEBUG
        // UI tests of the layout need several chats floating, which take several visits to collect.
        // The pages at the addresses in `TUNER_UITEST_FLOAT_PAGES` go behind them.
        for address in ProcessInfo.processInfo.environment["TUNER_UITEST_FLOAT_PAGES"]?.split(separator: " ") ?? [] {
            if let url = URL(string: String(address)) { addImmersiveBrowser(BrowserWindowRequest(url: url)) }
        }
        if ProcessInfo.processInfo.environment["TUNER_UITEST_FLOAT_ALL_CHATS"] != nil {
            for agent in store.agents { openAgent(id: agent.id) }
        }
#endif
        if let page = shownPage {
            addImmersiveBrowser(page)
        } else if let agent = store.selectedAgent, chatURL(for: agent.id) != nil {
            openAgent(agent)
        }
        return immersiveVisit
    }

    /// The system answered for `visit`. True when the Immersive Space is open, and the window
    /// outside closes while it is. The window stays when the space did not open, or when the visit
    /// has ended already, as when the Digital Crown is pressed while the space is coming up.
    func didEnterImmersive(visit: Int, opened: Bool) -> Bool {
        // An answer about an earlier visit says nothing about this one.
        guard visit == immersiveVisit else { return false }
        isOpeningImmersive = false
        resumesImmersive = false
        guard opened, endedImmersiveVisit != visit else {
            endedImmersiveVisit = visit
            isImmersiveActive = false
            wasInImmersive = false
            closeFloatingSettings()
            return false
        }
        isImmersiveActive = true
        isWindowClosedForImmersive = true
        wasInImmersive = true
        // No chat is shown outside now, so replies to the one that was are listed again.
        repliedFeed.updateShownSessionKey(nil)
        return true
    }

    /// Ends `visit`, unless it has ended already or the next visit has begun since. True when the
    /// window outside had closed for it, so the window comes back exactly once whether the person
    /// left with the button or the system ended the space. The window then shows what was used last
    /// in the Immersive Space; with nothing open there, it keeps the chat or page it had.
    func takeWindowReturn(from visit: Int) -> Bool {
        guard visit == immersiveVisit, endedImmersiveVisit != visit else { return false }
        endedImmersiveVisit = visit
        isOpeningImmersive = false
        resumesImmersive = false
        isImmersiveActive = false
        closeFloatingSettings()
        guard isWindowClosedForImmersive else { return false }
        isWindowClosedForImmersive = false
        let lastUsed = openWindowKeysByRecentUse.first
        if let lastUsed, let request = browserRequest(forWindowKey: lastUsed) {
            showPage(request)
        } else if let lastUsed, store.agents.contains(where: { $0.id == lastUsed }) {
            shownPage = nil
            store.selectedID = lastUsed
        } else {
            store.selectedID = selectedIDBeforeImmersive
        }
        return true
    }

    private var repliedSnapshotRecentSessionKeys: [String] {
        var keys: [String] = []
        var seen = Set<String>()
        for id in [store.selectedID].compactMap({ $0 }) + openChatIDs + store.recentAgents.map(\.id) {
            if seen.insert(id).inserted {
                keys.append(id)
            }
        }
        return Array(keys.prefix(RepliedSnapshotSelection.maximumRecentSessions))
    }
}
