import SwiftUI
import UIKit
import simd

/// The attachment reads the bar fade without replacing the search field or its focus state.
@MainActor
@Observable
final class AgentBarVisibility {
    nonisolated static let idleTransitionDuration: Double = 0.25

    var value: Float = 1
    private(set) var showsControls = false
    private(set) var reveal: CGFloat = 0
    var isDragging = false
    var isSuppressed: Bool { value < 1 }
    var controlsAreInteractive: Bool { showsControls && reveal > 0 && !isSuppressed }

    @ObservationIgnored private var transitionStart: TimeInterval = 0
    @ObservationIgnored private var initialReveal: CGFloat = 0

    func showControls(_ shown: Bool) {
        guard shown != showsControls else { return }
        let now = CACurrentMediaTime()
        updateReveal(at: now)
        initialReveal = reveal
        transitionStart = now
        showsControls = shown
    }

    /// The outline, Menu and RealityKit handle use the same sample of this curve.
    @discardableResult
    func updateReveal(at time: TimeInterval = CACurrentMediaTime()) -> Bool {
        let target: CGFloat = showsControls ? 1 : 0
        guard reveal != target else { return false }
        let elapsed = (time - transitionStart) / Self.idleTransitionDuration
        let amount = UnitCurve.easeInOut.value(at: min(1, max(0, elapsed)))
        reveal = initialReveal + (target - initialReveal) * amount
        return reveal != target
    }

    func reset() {
        value = 1
        showsControls = false
        reveal = 0
        isDragging = false
    }
}

/// The search field in the Immersive Space: a small holographic HUD with no panel behind it. Just
/// the field outlined in white and a button beside it with a menu: leave Immersive, open Settings,
/// or spread the windows around the user. While something is typed, up to ten matching agents float above it in white text, the best match nearest the
/// field, and a few past web pages matching it above them. Each match rises out of
/// the field to its row as it arrives and sinks back into the field as it goes. Recent agents are
/// on the arm list instead (`ImmersivePalmPanel`).
///
/// The field sits at the center of the view, so the HUD's entity marks where the field is. The
/// space above it holds any matches, and the space below holds the grab handle and then the
/// rotate buttons when they are needed.
struct ImmersiveSpotlightHUD: View {
    let model: VisionAppModel
    let trackingCoordinator: SpatialTrackingCoordinator
    let onOpenAgent: (Agent) -> Void
    let onExitImmersive: () -> Void
    let onOpenSettings: () -> Void
    let onTileRow: () -> Void
    let onRotateTurntableStep: (Float) -> Void
    /// Called as each match starts to rise out of the field or sink back into it.
    var onItemMotion: (ListItemMotionPoints) -> Void = { _ in }
    /// Called with how far the matches now reach above the field's center, in points: `0` with none.
    var onListReach: (CGFloat) -> Void = { _ in }

    let visibility: AgentBarVisibility
    /// Takes a sample from the circle's pinch and returns whether it became a drag.
    let onCirclePinch: (Point3D, Point3D, Bool) -> Bool
    let onCircleDragCancelled: () -> Void

    @GestureState private var isCirclePinching = false
    @State private var isDraggingCircle = false

    @State private var query = ""
    @State private var isLinkDropTargeted = false
    @State private var isMenuShown = false
    @AppStorage(HeadRayCrosshair.preference) private var showsCrosshair = false
    private let idleDelay = AgentBarIdleDelay.defaultValue
    @Namespace private var searchHover
    @State private var searchHeading: SIMD3<Float>?
    @State private var lastSearchEdit = ContinuousClock.now
    #if DEBUG
    @State private var searchHoverOverride: HoverEffectPhaseOverride?
    @State private var testHead: SIMD3<Float>?
    #endif
    @FocusState private var searchFocused: Bool
    @Environment(\.scenePhase) private var scenePhase

    /// The field, its matches and the menu button are drawn at three quarters of their first size.
    static let scale: CGFloat = 0.75
    static let fieldHeight: CGFloat = 44 * scale
    /// The field and the menu button beside it. The field is wider than at first, even at the
    /// smaller scale.
    static let width: CGFloat = 440
    /// A larger Menu target in points relative to the unchanged glyph center, with y down.
    static let menuTarget = CGRect(x: -22, y: -16.5, width: 56, height: 60)
    /// Room under the field for the grab handle, before the rotate buttons.
    static let handleGap: CGFloat = 40 * scale
    /// Tall enough to leave over half the height of a row's text clear between one row and the next.
    static let rowHeight: CGFloat = 60 * scale
    static let rowLimit = 10
    /// Past pages fill what a typed address and the agents leave free of this many lines, where
    /// the agents count for `agentLinesBesidePages` at most. They take none of the agents' rows.
    static let pageLineLimit = 6
    static let agentLinesBesidePages = 5
    /// Between the field and the nearest match above it.
    static let listGap: CGFloat = 8 * scale
    /// Inside the thin rounded border around the matches.
    static let listPadding: CGFloat = 4
    static let listCornerRadius: CGFloat = 12
    static let spacing: CGFloat = 8 * scale
    static let horizontalPadding: CGFloat = 14 * scale
    static let strokeWidth: CGFloat = 1.5 * scale
    static let iconSize: CGFloat = 15 * scale
    static let textSize: CGFloat = 17 * scale
    static let nameSize: CGFloat = 16 * scale
    static let detailsSize: CGFloat = 12 * scale
    static let placeholder = "Search agents or URL"
    /// The matches above the field: up to `rowLimit` agents and a typed web address's or a past
    /// page's row.
    static let listHeight: CGFloat = listGap + listPadding * 2 + rowHeight * CGFloat(rowLimit + 1)
    static let size = CGSize(width: width, height: fieldHeight + listHeight * 2)
    /// How many view points make a meter in the space.
    nonisolated static let pointsPerMeter: Float = 1360

    /// Set in a UI test, which cannot reach the Immersive Space's panels: the field takes the
    /// keyboard as it appears, and typing this and pressing Return leaves Immersive.
    private static let typingTest = ProcessInfo.processInfo.environment["TUNER_UITEST_IMMERSIVE_TYPING"]

    private static let rotateStepRadians: Float = 30.0 * .pi / 180.0

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The web or native address to open instead of searching for an agent.
    private var queryURL: URL? {
        if let url = URL(string: trimmedQuery), TunerLink.isNative(url) { return url }
        return BrowserAddress.url(from: query)
    }

    private var rows: [Agent] {
        guard !trimmedQuery.isEmpty else { return [] }
        return Array(model.searchAgents(matching: query).prefix(Self.rowLimit))
    }

    /// Past pages whose title or address matches, other than a typed address.
    private var pages: [BrowserHistory.Entry] {
        let free = Self.pageLineLimit - min(rows.count, Self.agentLinesBesidePages) - (queryURL == nil ? 0 : 1)
        guard free > 0 else { return [] }
        return Array(model.browserHistory.matching(trimmedQuery).filter { $0.url != queryURL }.prefix(free))
    }

    /// One line above the field: a typed web address, a matching agent, or a past page.
    private enum Match: Identifiable {
        case address(URL)
        case agent(Agent)
        case page(BrowserHistory.Entry)

        var id: String {
            switch self {
            case .address: "address"
            case .agent(let agent): "agent:" + agent.id
            case .page(let entry): "page:" + entry.url.absoluteString
            }
        }
    }

    /// Nearest the field first: what Return opens, then the rest upward.
    private var matches: [Match] {
        (queryURL.map { [Match.address($0)] } ?? []) + rows.map(Match.agent) + pages.map(Match.page)
    }

    /// How far above the field's center the match `index` lines from the field rests, in points.
    static func matchRestHeight(index: Int) -> CGFloat {
        fieldHeight / 2 + listGap + listPadding + (CGFloat(index) + 0.5) * rowHeight
    }

    /// How far above the field's center a list of `lines` matches ends, border included, in points.
    static func listReach(lines: Int) -> CGFloat {
        lines == 0 ? 0 : matchRestHeight(index: lines - 1) + rowHeight / 2 + listPadding
    }

    private var keepsSearchExpanded: Bool {
        searchFocused || !query.isEmpty || !matches.isEmpty
    }

    private var keepsControlsExpanded: Bool {
        keepsSearchExpanded || isMenuShown || visibility.isDragging
    }

    var body: some View {
        VStack(spacing: 0) {
            // Listed upward from the field: what Return opens sits just above it.
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                matchList
            }
            .padding(.bottom, Self.listGap)
            .frame(height: Self.listHeight, alignment: .bottom)

            fieldRow
                .frame(height: Self.fieldHeight)

            VStack {
                if trackingCoordinator.isHandTrackingUnavailable {
                    rotateButtons
                }
                Spacer(minLength: 0)
            }
            .padding(.top, Self.handleGap)
            .frame(height: Self.listHeight, alignment: .top)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .overlay(alignment: .bottomTrailing) {
            menu
                .opacity(Double(visibility.value))
                .allowsHitTesting(visibility.controlsAreInteractive)
                .accessibilityHidden(!visibility.controlsAreInteractive)
        }
        .padding(.horizontal, Self.menuTarget.maxX - Self.fieldHeight / 2)
        .foregroundStyle(.white)
        .onChange(of: scenePhase) { oldPhase, newPhase in
            if oldPhase != .active && newPhase == .active {
                Task { await model.store.refresh() }
            } else if oldPhase == .active && newPhase != .active {
                model.store.persistRosterSnapshotIfAvailable()
            }
        }
        .task {
            model.startIfNeeded()
        }
        .onChange(of: searchFocused) { _, focused in
            searchHeading = focused ? headForward : nil
        }
        .onChange(of: query) {
            lastSearchEdit = .now
        }
        .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) { note in
            if searchFocused, note.object is ComposerPasteInput.Input {
                searchFocused = false
            }
        }
        .task(id: keepsControlsExpanded) {
            if keepsControlsExpanded {
                visibility.showControls(true)
            } else {
                do {
                    try await Task.sleep(for: .seconds(idleDelay))
                    // The sleep can end just as the bar is activated, which has then already shown them.
                    try Task.checkCancellation()
                    visibility.showControls(false)
                } catch {
                    return
                }
            }
        }
        .task(id: canReleaseSearchFocus) {
            if canReleaseSearchFocus { await releaseSearchFocusWhenAway() }
        }
        .onChange(of: matches.map(\.id)) { old, new in
            announceMotion(from: old, to: new)
            onListReach(Self.listReach(lines: new.count))
        }
    }

    /// The matches in a thin rounded border, so they read as one object standing on its own.
    private var matchList: some View {
        let matches = self.matches
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(matches.enumerated().reversed()), id: \.element.id) { index, match in
                matchRow(match)
                    .transition(Self.flight(index: index, count: matches.count))
            }
        }
        .padding(Self.listPadding)
        .background {
            ImmersiveListBorder(cornerRadius: Self.listCornerRadius)
                .opacity(matches.isEmpty ? 0 : 1)
                .animation(
                    ListItemMotion.animation.delay(matches.isEmpty ? ListItemMotion.stagger : 0),
                    value: matches.isEmpty
                )
        }
        .animation(ListItemMotion.animation, value: matches.map(\.id))
    }

    @ViewBuilder
    private func matchRow(_ match: Match) -> some View {
        switch match {
        case .address(let url):
            let title = TunerLink.isNative(url) ? "Open in Tuner" : "Open in Browser"
            ImmersiveWebRow(title: title, url: url) { openAddress(url) }
                .accessibilityIdentifier("OpenAddress")
                .pressedInUITests(as: title) { openAddress(url) }
        case .page(let entry):
            ImmersiveWebRow(title: entry.title ?? entry.url.host() ?? entry.url.absoluteString, url: entry.url) {
                openAddress(entry.url)
            }
            .accessibilityIdentifier("HistorySuggestion")
        case .agent(let agent):
            ImmersiveAgentRow(
                agent: agent,
                nameSize: Self.nameSize,
                detailsSize: Self.detailsSize,
                horizontalPadding: Self.horizontalPadding
            ) {
                query = ""
                onOpenAgent(agent)
            }
        }
    }

    /// A match rises out of the field to its line, nearest first, and sinks back into the field in
    /// the opposite order.
    private static func flight(index: Int, count: Int) -> some Transition {
        let offset = CGSize(width: 0, height: matchRestHeight(index: index))
        return AsymmetricTransition(
            insertion: ListItemFlyTransition(offset: offset, delay: ListItemMotion.delay(forItemAt: index, of: count)),
            removal: ListItemFlyTransition(offset: offset, delay: ListItemMotion.delay(forItemAt: count - 1 - index, of: count))
        )
    }

    /// Reports each match that starts to rise or sink, as its motion starts.
    private func announceMotion(from old: [String], to new: [String]) {
        let inserted = new.enumerated().filter { !old.contains($0.element) }
        let removed = old.enumerated().filter { !new.contains($0.element) }
        let motions = inserted.map {
            (index: $0.offset, appear: true, delay: ListItemMotion.delay(forItemAt: $0.offset, of: new.count))
        } + removed.map {
            (index: $0.offset, appear: false, delay: ListItemMotion.delay(forItemAt: old.count - 1 - $0.offset, of: old.count))
        }
        for motion in motions {
            let place = CGPoint(x: 0, y: Self.matchRestHeight(index: motion.index))
            let points = ListItemMotionPoints(
                direction: motion.appear ? .appear : .disappear,
                from: motion.appear ? .zero : place,
                to: motion.appear ? place : .zero,
                gain: ListItemMotion.swooshGain(of: motion.appear ? inserted.count : removed.count)
            )
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(motion.delay))
                onItemMotion(points)
            }
        }
    }

    private var fieldRow: some View {
        HStack(spacing: Self.spacing) {
            searchField
                .dropDestination(for: URL.self) { urls, _ in
                    openDroppedLink(urls)
                } isTargeted: { targeted in
                    isLinkDropTargeted = targeted
                }
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(.white.opacity(isLinkDropTargeted ? 0.9 : 0), lineWidth: 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .accessibilityHint("Drop a link to open it in Tuner.")
                #if DEBUG
                .pressedInUITests(as: "Deliver browser URL to drop destination") {
                    if let address = ProcessInfo.processInfo.environment["TUNER_UITEST_DROPPED_LINK"],
                       let url = URL(string: address) {
                        _ = openDroppedLink([url])
                    }
                }
                .pressedInUITests(as: "Deliver tuner URL to drop destination") {
                    if let url = URL(string: "tuner://agent/open?session=s_uitest") {
                        _ = openDroppedLink([url])
                    }
                }
                #endif
            ZStack {
                if visibility.showsControls || visibility.reveal > 0 {
                    HUDIconButton(systemImage: "line.3.horizontal", label: "Menu", target: Self.menuTarget) {
                        guard visibility.controlsAreInteractive else { return }
                        isMenuShown = true
                    }
                    .offset(x: -(1 - visibility.reveal) * (Self.width - 2 * Self.fieldHeight - Self.spacing) / 2)
                    .opacity(Double(visibility.reveal))
                }
            }
            .frame(width: Self.fieldHeight, height: Self.fieldHeight)
            .allowsHitTesting(visibility.controlsAreInteractive)
            .accessibilityHidden(!visibility.controlsAreInteractive)
        }
        .opacity(Double(visibility.value))
        .allowsHitTesting(!visibility.isSuppressed)
    }

    /// The menu above its button, until something is chosen or anything else here is tapped.
    private var menu: some View {
        ImmersiveHUDMenu(isShown: $isMenuShown, items: [
            .init(title: "Exit Immersive", systemImage: "arrow.down.right.and.arrow.up.left", action: onExitImmersive),
            .init(title: "Settings…", systemImage: "gearshape", action: onOpenSettings),
            .init(title: showsCrosshair ? "Crosshair On" : "Crosshair Off",
                  systemImage: showsCrosshair ? "checkmark" : "plus", action: { showsCrosshair.toggle() }, key: "Crosshair"),
            .init(title: "Tile Row", systemImage: "rectangle.split.3x1", action: onTileRow),
        ] + (model.sharePlay.canOffer ? [.init(title: "SharePlay", systemImage: "shareplay", action: model.sharePlay.activate)] : []))
    }

    private var canReleaseSearchFocus: Bool {
        scenePhase == .active && searchFocused && query.isEmpty
    }

    private var headForward: SIMD3<Float>? {
        #if DEBUG
        if let testHead { return testHead == .zero ? nil : testHead }
        #endif
        guard trackingCoordinator.isHeadTracked else { return nil }
        let back = trackingCoordinator.headTransform.columns.2
        return -SIMD3(back.x, back.y, back.z)
    }

    private func releaseSearchFocusWhenAway() async {
        // The HUD follows the head, so compare with the heading when search took focus.
        // This is a head-direction approximation for cleanup. The system handles visual hover.
        let lookBackThreshold = cos(Float.pi / 9)
        var awaySince: ContinuousClock.Instant?
        while !Task.isCancelled && canReleaseSearchFocus {
            if let forward = headForward {
                if searchHeading == nil { searchHeading = forward }
                if let searchHeading, simd_dot(searchHeading, forward) < lookBackThreshold {
                    let now = ContinuousClock.now
                    let start = max(awaySince ?? now, lastSearchEdit)
                    awaySince = start
                    if now - start >= .seconds(12) {
                        searchFocused = false
                        return
                    }
                } else {
                    awaySince = nil
                }
            } else {
                awaySince = nil
            }
            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch {
                return
            }
        }
    }

    private var searchField: some View {
        #if DEBUG
        let phase = searchHoverOverride
        #else
        let phase: HoverEffectPhaseOverride? = nil
        #endif
        let reveal = visibility.reveal
        let hover = AgentBarHover(namespace: searchHover, phase: phase, delay: idleDelay)
        return HStack(spacing: Self.spacing) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: Self.iconSize, weight: .medium))
                .accessibilityHidden(true)

            TextField(text: $query, prompt: Text(Self.placeholder).foregroundStyle(.white.opacity(0.6))) {
                Text(Self.placeholder)
            }
            .textFieldStyle(.plain)
            .font(.system(size: Self.textSize))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.go)
            .focused($searchFocused)
            .onAppear { if Self.typingTest != nil { searchFocused = true } }
            .onSubmit(submitQuery)
            .pressedInUITests(as: "Submit HUD query", submitQuery)

            if !query.isEmpty {
                Button(action: clearSearch) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: Self.iconSize))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .pressedInUITests(as: "Clear search", clearSearch)
            }
        }
        .padding(.horizontal, Self.horizontalPadding)
        .frame(height: Self.fieldHeight)
        .compositingGroup()
        .hoverEffect(hover.effect { $0.opacity($1 ? 1 : Double(reveal)) }, in: hover.followingGroup)
        .overlay {
            Button(action: focusSearch) {
                AgentBarOutline(hover: hover, reveal: reveal, stroke: Self.strokeWidth)
                    .contentShape(Circle().size(width: Self.fieldHeight, height: Self.fieldHeight, anchor: .center))
            }
            .buttonStyle(.plain)
            .simultaneousGesture(circlePinch)
            .allowsHitTesting(!keepsControlsExpanded || isDraggingCircle)
            .accessibilityRepresentation {
                if !keepsControlsExpanded {
                    Button("Open Agent Search", action: focusSearch)
                }
            }
        }
        .contentShape(.hoverEffect, Capsule(style: .circular))
        .hoverEffect(hover.aperture(reveal: reveal), in: hover.targetGroup)
        .onChange(of: isCirclePinching) { _, pinching in
            if !pinching && isDraggingCircle {
                isDraggingCircle = false
                onCircleDragCancelled()
            }
        }
        #if DEBUG
        .pressedInUITests(as: "Open Agent Search") { releaseCircle(at: .zero, from: .zero) }
        .pressedInUITests(as: "End the Immersive visit", onExitImmersive)
        .pressedInUITests(as: "Show agent bar hover") { searchHoverOverride = .active }
        .pressedInUITests(as: "End agent bar hover") { searchHoverOverride = .inactive }
        .pressedInUITests(as: "Head toward agent bar") { testHead = SIMD3(0, 0, -1) }
        .pressedInUITests(as: "Head away from agent bar") { testHead = SIMD3(1, 0, 0) }
        .pressedInUITests(as: "Head tracking unavailable for agent bar") { testHead = .zero }
        .pressedInUITests(as: "Pulse agent bar hover") {
            searchHoverOverride = .activeTemporarily(trigger: UUID())
        }
        #endif
    }

    private var circlePinch: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .immersiveSpace)
            .updating($isCirclePinching) { _, pinching, _ in pinching = true }
            .onChanged { value in
                isDraggingCircle = onCirclePinch(value.location3D, value.startLocation3D, false)
            }
            .onEnded { value in
                releaseCircle(at: value.location3D, from: value.startLocation3D)
            }
    }

    private func releaseCircle(at hand: Point3D, from grip: Point3D) {
        isDraggingCircle = onCirclePinch(hand, grip, true)
        if !isDraggingCircle { focusSearch() }
    }

    private func focusSearch() {
        guard !isDraggingCircle, !visibility.isSuppressed else { return }
        searchFocused = true
    }

    private func clearSearch() {
        query = ""
    }

    /// Only the native destination accepts a drop. Starting or ending a drag in the
    /// browser does not open anything here.
    private func openDroppedLink(_ urls: [URL]) -> Bool {
        guard model.isImmersiveActive, urls.count == 1, let url = urls.first else { return false }
        switch url.scheme?.lowercased() {
        case "http", "https":
            guard url.host()?.isEmpty == false else { return false }
            model.openBrowser(url)
        case "tuner":
            model.openNativeURL(url)
        default:
            return false
        }
        return true
    }

    private func submitQuery() {
        if let word = Self.typingTest, query == word {
            onExitImmersive()
        } else if let queryURL {
            openAddress(queryURL)
        } else if let top = rows.first {
            query = ""
            onOpenAgent(top)
        } else if let top = pages.first {
            openAddress(top.url)
        }
    }

    private func openAddress(_ url: URL) {
        query = ""
        if TunerLink.isNative(url) {
            model.openNativeURL(url)
        } else {
            model.openBrowser(url)
        }
    }

    private var rotateButtons: some View {
        HStack(spacing: Self.spacing) {
            HUDIconButton(systemImage: "rotate.left", label: "Rotate workspace left") {
                onRotateTurntableStep(-Self.rotateStepRadians)
            }
            HUDIconButton(systemImage: "rotate.right", label: "Rotate workspace right") {
                onRotateTurntableStep(Self.rotateStepRadians)
            }
        }
    }
}

/// Native hover adds visual expansion to the app's current outline and contents.
private struct AgentBarHover {
    let namespace: Namespace.ID
    let phase: HoverEffectPhaseOverride?
    let delay: Double

    var targetGroup: HoverEffectGroup? {
        phase == nil ? HoverEffectGroup(namespace) : nil
    }

    var followingGroup: HoverEffectGroup? {
        phase == nil ? HoverEffectGroup(namespace, behavior: .followsGroup) : nil
    }

    func aperture(reveal: CGFloat) -> some CustomHoverEffect {
        ContentHoverEffect.hoverEffect { effect, isActive, geometry in
            let expanded = isActive
            let size = geometry.size
            return effect.animation(transition(expanded: expanded)) {
                let width = size.height + (size.width - size.height) * (expanded ? 1 : reveal)
                return $0.clipShape(Rectangle().size(width: width, height: size.height, anchor: .center))
            }
        }
        .hoverEffectPhaseOverride(phase)
    }

    private func transition(expanded: Bool) -> Animation {
        .easeInOut(duration: AgentBarVisibility.idleTransitionDuration).delay(expanded ? 0 : delay)
    }

    func effect<Effect: HoverEffectContent>(
        _ transform: @escaping (EmptyHoverEffectContent, Bool) -> Effect
    ) -> some CustomHoverEffect {
        ContentHoverEffect.hoverEffect { effect, isActive, _ in
            let expanded = isActive
            return effect.animation(transition(expanded: expanded)) {
                transform($0, expanded)
            }
        }
        .hoverEffectPhaseOverride(phase)
    }
}

/// A capsule's semicircles slide together as its straight edges shorten at the same rate.
private struct AgentBarOutline: View {
    let hover: AgentBarHover
    let reveal: CGFloat
    let stroke: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let diameter = proxy.size.height
            let straight = proxy.size.width - diameter
            ZStack {
                VStack(spacing: diameter - 2 * stroke) {
                    Rectangle().frame(height: stroke)
                    Rectangle().frame(height: stroke)
                }
                .frame(width: straight)
                .hoverEffect(hover.effect { $0.scaleEffect(x: $1 ? 1 : reveal) }, in: hover.followingGroup)
                cap(.leading, diameter: diameter, travel: -straight / 2)
                cap(.trailing, diameter: diameter, travel: straight / 2)
            }
            .frame(width: proxy.size.width, height: diameter)
        }
        .foregroundStyle(.white)
        .accessibilityHidden(true)
    }

    private func cap(_ side: UnitPoint, diameter: CGFloat, travel: CGFloat) -> some View {
        Circle()
            .strokeBorder(lineWidth: stroke)
            .frame(width: diameter, height: diameter)
            .clipShape(Rectangle().size(width: diameter / 2, height: diameter, anchor: side))
            .hoverEffect(hover.effect { $0.offset(x: ($1 ? 1 : reveal) * travel) }, in: hover.followingGroup)
    }
}

/// The thin, faint white rounded border around a list floating in the Immersive Space, with
/// nothing filled in behind it.
struct ImmersiveListBorder: View {
    let cornerRadius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(.white.opacity(0.4), lineWidth: 1)
    }
}

/// A small round button drawn as a white outline, to match the search field.
struct HUDIconButton: View {
    let systemImage: String
    let label: String
    var target: CGRect?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if let target {
                glyph
                    .padding(.leading, -target.minX - ImmersiveSpotlightHUD.fieldHeight / 2)
                    .padding(.trailing, target.maxX - ImmersiveSpotlightHUD.fieldHeight / 2)
                    .padding(.bottom, target.maxY - ImmersiveSpotlightHUD.fieldHeight / 2)
                    .contentShape(Rectangle())
                    .contentShape(.hoverEffect, Rectangle())
                    .hoverEffect { effect, _, _ in effect }
                    .hoverEffectGroup()
                    .offset(x: target.midX, y: target.midY)
            } else {
                glyph
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .pressedInUITests(as: label, action)
    }

    private var glyph: some View {
        Image(systemName: systemImage)
            .font(.system(size: ImmersiveSpotlightHUD.iconSize, weight: .semibold))
            .frame(width: ImmersiveSpotlightHUD.fieldHeight, height: ImmersiveSpotlightHUD.fieldHeight)
            .background {
                Circle().strokeBorder(.white, lineWidth: ImmersiveSpotlightHUD.strokeWidth)
            }
            .contentShape(Circle())
            .hoverEffect()
    }
}

/// A typed web address, or a past page, offered in white text like the agent rows.
private struct ImmersiveWebRow: View {
    let title: String
    let url: URL
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: ImmersiveSpotlightHUD.nameSize, weight: .semibold))
                Text(url.absoluteString)
                    .font(.system(size: ImmersiveSpotlightHUD.detailsSize))
                    .truncationMode(.middle)
                    .opacity(0.85)
            }
            .lineLimit(1)
            .shadow(color: .black.opacity(0.55), radius: 2)
            .padding(.horizontal, ImmersiveSpotlightHUD.horizontalPadding)
            .frame(maxWidth: .infinity, minHeight: ImmersiveSpotlightHUD.rowHeight, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .hoverEffect(.highlight)
        }
        .buttonStyle(.plain)
    }
}

/// One agent floating in white text: its name, and under it what it runs as.
struct ImmersiveAgentRow: View {
    let agent: Agent
    var rowHeight: CGFloat = ImmersiveSpotlightHUD.rowHeight
    var nameSize: CGFloat = 16
    var detailsSize: CGFloat = 12
    var horizontalPadding: CGFloat = 14
    var replyIndicator: RepliesRowIndicator?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let replyIndicator {
                    switch replyIndicator {
                    case .decisionPill(let pill):
                        DecisionPillDot(pill: pill)
                    case .waiting:
                        ProgressView().controlSize(.small)
                            .accessibilityLabel("Waiting for reply")
                    case .reply:
                        Image(systemName: "arrowshape.turn.up.left")
                            .accessibilityLabel("Replied")
                    }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(agent.name)
                        .font(.system(size: nameSize, weight: .semibold))
                    if let details = agent.immersiveHUDDetails {
                        Text(details)
                            .font(.system(size: detailsSize))
                            .opacity(0.85)
                    }
                }
            }
            .lineLimit(1)
            .shadow(color: .black.opacity(0.55), radius: 2)
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .hoverEffect(.highlight)
        }
        .buttonStyle(.plain)
    }
}

extension Agent {
    /// Archetype, harness, model and thinking level, those the agent has, separated by bullets.
    var immersiveHUDDetails: String? {
        let parts = [archetype, harness, model, effort].compactMap { value -> String? in
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }
}
