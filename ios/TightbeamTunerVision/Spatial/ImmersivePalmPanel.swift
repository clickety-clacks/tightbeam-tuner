import SwiftUI

/// Whether the arm list's rows are out, and beside which hand, set each frame by the Immersive
/// Space as the hand opens toward the face and turns away.
@MainActor
@Observable
final class ArmListPresence {
    var shown = false
    var side: HandSide = .left
}

/// Replies above Recent beside the right arm and the 3D scenes list beside the left. Recent shows
/// up to ten recently opened agents. Tapping a row opens or focuses its chat window.
///
/// As the list shows, its rows fade in while flying out from the arm to their places, top row
/// first; as it hides, they fly back into the arm, bottom row first. The border fades in while it
/// shrinks around them, and out while it grows.
struct ImmersivePalmPanel: View {
    let model: VisionAppModel
    let presence: ArmListPresence
    let onRecenterAgentBar: () -> Void
    let onOpenAgent: (Agent) -> Void
    /// Called as each row starts to fly out of the arm or back into it.
    var onItemMotion: (ListItemMotionPoints) -> Void = { _ in }

    nonisolated static let rowLimit = 10
    /// Twice as large as the search field's matches.
    nonisolated static let nameSize: CGFloat = 24
    nonisolated static let detailsSize: CGFloat = 17
    nonisolated static let headerSize: CGFloat = 16
    /// Tall enough to leave nearly half the height of a row's text clear between one row and the next.
    nonisolated static let rowHeight: CGFloat = 72
    nonisolated static let headerHeight: CGFloat = 34
    /// Inside the thin rounded border around the list.
    nonisolated static let listPadding: CGFloat = 6
    nonisolated static let size = CGSize(
        width: 450,
        height: headerHeight + rowHeight * CGFloat(rowLimit) + listPadding * 2
    )

    /// How far the hand is from the list's center, sideways, in the list's view points.
    static let armDistance = CGFloat(
        PalmPanelDetector.sideOffset / PalmPanelDetector.panelScale * ImmersiveSpotlightHUD.pointsPerMeter
    )
    /// The list with clear room on both sides out to the arm. A view in the space is cut off at its
    /// edges, so without it rows would appear at the list's edge instead of coming from the arm.
    static let flightWidth = size.width + armDistance * 2
    /// The border starts this much larger than the list and shrinks to close around it, and grows
    /// back to it as it goes.
    nonisolated static let borderStartScale: CGFloat = 1.3
    /// Room above and below the list for its border at its largest, for the same reason.
    static let borderRoom = size.height * borderStartScale
    /// Between one row starting and the next: a full list's, however many rows there are.
    static let rowStagger = ListItemMotion.stagger(of: rowLimit)
    /// Long enough for every row to fly back into the arm before the list hides.
    static let flightTime = ListItemMotion.duration + rowStagger * TimeInterval(rowLimit)

    private var recents: [Agent] {
        Array(model.store.recentAgents.prefix(Self.rowLimit))
    }

    private var replies: [Agent] { model.repliesAgents }

#if DEBUG
    @Environment(\.colorScheme) private var colorScheme

    /// The rows as a UI test reads them: each heading, then its rows, with a reply's indicator and
    /// the color a decision-request dot is drawn in.
    private var uiTestRows: [String] {
        func indicator(_ agent: Agent) -> String {
            switch model.repliedFeed.state.rowIndicator(for: agent.id) {
            case .decisionPill(let pill): " [decision \(colorScheme == .dark ? pill.color.dark : pill.color.light)]"
            case .reply: " [reply]"
            case .waiting: " [waiting]"
            case nil: ""
            }
        }
        guard rowCount > 0 else { return ["No recent agents"] }
        return (replies.isEmpty ? [] : ["Replies"] + replies.map { "Replies: \($0.name)" + indicator($0) })
            + (recents.isEmpty ? [] : ["Recent"] + recents.map { "Recents: \($0.name)" })
    }

    private static let uiTestSpace = "uitest-arm-list"

    private static func uiTestRect(_ frame: CGRect) -> [Double] {
        [frame.minX, frame.minY, frame.maxX, frame.maxY].map(Double.init)
    }
#endif

    private var rowCount: Int { replies.count + recents.count }

    private var contentHeight: CGFloat {
        CGFloat(rowCount) * Self.rowHeight
            + CGFloat((replies.isEmpty ? 0 : 1) + (recents.isEmpty ? 0 : 1)) * Self.headerHeight
    }

    /// The list is on the little-finger side of the hand: right of a left hand, left of a right
    /// hand, as the user sees a palm turned to them. Rows come from, and go back to, the arm on the
    /// other side.
    static func towardArm(from side: HandSide) -> CGSize {
        CGSize(width: side == .left ? -armDistance : armDistance, height: 0)
    }

    private var towardArm: CGSize { Self.towardArm(from: presence.side) }

    /// Top row first on the way out; bottom row first on the way back.
    private func delay(forRowAt index: Int, of count: Int) -> TimeInterval {
        ListItemMotion.stagger(of: max(count, Self.rowLimit))
            * TimeInterval(presence.shown ? index : count - 1 - index)
    }

    var body: some View {
        Group {
            if presence.side == .right {
                recentPanel
            } else {
                ZStack {
                    if presence.shown {
                        ImmersiveHUDMenu.Card(
                            items: model.playground.menuItems,
                            heading: "3D Scenes",
                            emptyMessage: "No 3D scenes"
                        )
                        .transition(.scale(scale: 0.3).combined(with: .opacity))
                    }
                }
                .animation(ListItemMotion.animation, value: presence.shown)
            }
        }
        .allowsHitTesting(presence.shown)
        .accessibilityHidden(!presence.shown)
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: 0) {
            if replies.isEmpty && recents.isEmpty {
                Text("No recent agents")
                    .font(.system(size: 16))
                    .opacity(0.8)
                    .padding(.horizontal, 14)
                    .listItemFlight(shown: presence.shown, offset: towardArm, delay: 0)
            }
            section("Replies", replies, isReplies: true, rowOffset: 0)
            section("Recent", recents, isReplies: false, rowOffset: replies.count)
        }
    }

    private var recentPanel: some View {
        Group {
            if contentHeight > Self.size.height - Self.listPadding * 2 {
                ScrollView {
                    sections
                }
                .frame(height: Self.size.height - Self.listPadding * 2)
            } else {
                sections
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Self.listPadding)
#if DEBUG
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.uiTestSpace)) } action: { frame in
            UITestControls.armListFrames["border"] = Self.uiTestRect(frame)
        }
#endif
        .background {
            ImmersiveListBorder(cornerRadius: 16)
                .scaleEffect(presence.shown ? 1 : Self.borderStartScale)
                .opacity(presence.shown ? 1 : 0)
                .animation(ListItemMotion.animation, value: presence.shown)
        }
        .animation(ListItemMotion.animation, value: recents.map(\.id))
        .animation(ListItemMotion.animation, value: replies.map(\.id))
        .overlay(alignment: .top) {
            if presence.shown {
                HUDIconButton(systemImage: "location", label: "Recenter Agent Bar", action: onRecenterAgentBar)
#if DEBUG
                    // Observe the button inside the offset transform, not its unshifted layout wrapper.
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.uiTestSpace)) } action: { frame in
                        UITestControls.armListFrames["recenter"] = Self.uiTestRect(frame)
                    }
#endif
                    .offset(y: -ImmersiveSpotlightHUD.fieldHeight - Self.listPadding)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.55), radius: 2)
        .onChange(of: presence.shown) { _, shown in
            announceMotion(shown: shown)
        }
#if DEBUG
        .coordinateSpace(.named(Self.uiTestSpace))
        .onChange(of: uiTestRows, initial: true) { _, rows in UITestControls.armList = rows }
#endif
    }

    /// Where row `index` of `count` rests, from the list's center in view points, y up. A list of
    /// fewer than `rowLimit` rows is centered beside the hand too.
    static func rowCenter(index: Int, of count: Int) -> CGPoint {
        let top = (headerHeight + rowHeight * CGFloat(count)) / 2
        return CGPoint(x: 0, y: top - headerHeight - (CGFloat(index) + 0.5) * rowHeight)
    }

    /// Reports each row as it starts to fly out of the arm or back into it.
    private func announceMotion(shown: Bool) {
        let count = rowCount
        let arm = CGPoint(x: towardArm.width, y: 0)
        for index in 0..<count {
            let headerCount: CGFloat = index < replies.count || replies.isEmpty ? 1 : 2
            let place = CGPoint(x: 0, y: contentHeight / 2 - headerCount * Self.headerHeight
                                - (CGFloat(index) + 0.5) * Self.rowHeight)
            let from = CGPoint(x: arm.x, y: place.y)
            let points = ListItemMotionPoints(
                direction: shown ? .appear : .disappear,
                from: shown ? from : place,
                to: shown ? place : from,
                gain: ListItemMotion.swooshGain(of: count)
            )
            let wait = delay(forRowAt: index, of: count)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(wait))
                onItemMotion(points)
            }
        }
    }

    private func open(_ agent: Agent) {
        guard presence.shown else { return }
        onOpenAgent(agent)
    }

    @ViewBuilder
    private func section(_ title: String, _ agents: [Agent], isReplies: Bool, rowOffset: Int) -> some View {
        if !agents.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(title.uppercased())
                    .font(.system(size: Self.headerSize, weight: .semibold))
                    .tracking(0.8)
                    .opacity(0.75)
                    .frame(height: Self.headerHeight, alignment: .bottom)
                    .padding(.horizontal, 14)
                    .accessibilityAddTraits(.isHeader)
                    .listItemFlight(shown: presence.shown, offset: .zero, delay: 0)
                ForEach(Array(agents.enumerated()), id: \.element.id) { index, agent in
                    ImmersiveAgentRow(
                        agent: agent,
                        rowHeight: Self.rowHeight,
                        nameSize: Self.nameSize,
                        detailsSize: Self.detailsSize,
                        replyIndicator: isReplies ? model.repliedFeed.state.rowIndicator(for: agent.id) : nil
                    ) {
                        open(agent)
                    }
                    .pressedInUITests(as: "\(isReplies ? "Replies" : "Recents"): \(agent.name)") { open(agent) }
                    .listItemFlight(
                        shown: presence.shown,
                        offset: towardArm,
                        delay: delay(forRowAt: rowOffset + index, of: rowCount)
                    )
                }
            }
        }
    }
}
