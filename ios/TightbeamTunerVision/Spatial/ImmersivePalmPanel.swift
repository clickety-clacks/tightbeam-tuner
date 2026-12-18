import SwiftUI

/// The arm list: shown beside a hand held open with its palm toward the face. Up to five recently
/// opened agents, in white text inside a thin rounded border with nothing filled in behind it. Tapping one opens or
/// focuses its chat window. Replies are in the Shared Space list and the off-screen indicators.
struct ImmersivePalmPanel: View {
    let model: VisionAppModel
    let onOpenAgent: (Agent) -> Void

    nonisolated static let rowLimit = 5
    /// About a fifth larger than the search field's matches, with rows, headers and width grown
    /// to match so names have the same room.
    nonisolated static let nameSize: CGFloat = 19
    nonisolated static let detailsSize: CGFloat = 14
    nonisolated static let headerSize: CGFloat = 13
    nonisolated static let rowHeight: CGFloat = 48
    nonisolated static let headerHeight: CGFloat = 28
    /// Inside the thin rounded border around the list.
    nonisolated static let listPadding: CGFloat = 6
    nonisolated static let size = CGSize(
        width: 360,
        height: headerHeight + rowHeight * CGFloat(rowLimit) + listPadding * 2
    )

    private var recents: [Agent] {
        Array(model.store.recentAgents.prefix(Self.rowLimit))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if recents.isEmpty {
                Text("No recent agents")
                    .font(.system(size: 16))
                    .opacity(0.8)
                    .padding(.horizontal, 14)
            }
            section("Recent", recents)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Self.listPadding)
        .background {
            ImmersiveListBorder(cornerRadius: 16)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.55), radius: 2)
    }

    @ViewBuilder
    private func section(_ title: String, _ agents: [Agent]) -> some View {
        if !agents.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(title.uppercased())
                    .font(.system(size: Self.headerSize, weight: .semibold))
                    .tracking(0.8)
                    .opacity(0.75)
                    .frame(height: Self.headerHeight, alignment: .bottom)
                    .padding(.horizontal, 14)
                    .accessibilityAddTraits(.isHeader)
                ForEach(agents) { agent in
                    ImmersiveAgentRow(
                        agent: agent,
                        rowHeight: Self.rowHeight,
                        nameSize: Self.nameSize,
                        detailsSize: Self.detailsSize
                    ) {
                        onOpenAgent(agent)
                    }
                }
            }
        }
    }
}
