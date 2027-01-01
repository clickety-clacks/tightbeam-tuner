import SwiftUI

/// The menu on the button beside the Immersive search field. SwiftUI presents no menus in an
/// Immersive Space, so it is drawn in the HUD itself: it springs out of the button, above it, and
/// back in when something is chosen or anything else in the HUD is tapped.
struct ImmersiveHUDMenu: View {
    struct Item: Identifiable {
        let title: String
        let systemImage: String
        let action: () -> Void
        /// Adds a button at the end of the row that takes the item away for good.
        var onRemove: (() -> Void)?
        /// Set where two items can have one title.
        var key: String?
        var id: String { key ?? title }
    }

    @Binding var isShown: Bool
    let items: [Item]

    /// Between the button and the menu above it.
    static let gap: CGFloat = 8
    /// In front of the search matches, which rise where the menu is.
    static let frontOffset: CGFloat = 16

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if isShown {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { isShown = false }
                    .accessibilityHidden(true)
                Card(items: items) { item in
                    isShown = false
                    item.action()
                }
                .transition(.scale(scale: 0.3, anchor: .bottomTrailing).combined(with: .opacity))
                .padding(.bottom, (ImmersiveSpotlightHUD.size.height + ImmersiveSpotlightHUD.fieldHeight) / 2 + Self.gap)
                .offset(z: Self.frontOffset)
            }
        }
        .frame(width: ImmersiveSpotlightHUD.size.width, height: ImmersiveSpotlightHUD.size.height, alignment: .bottomTrailing)
        .allowsHitTesting(isShown)
        .animation(ListItemMotion.animation, value: isShown)
    }

    /// A list of the same action rows for the HUD menu and the left arm's scene list.
    struct Card: View {
        let items: [Item]
        var heading: String?
        var emptyMessage: String?
        var choose: (Item) -> Void = { $0.action() }

        private static let width: CGFloat = 210
        private static let rowHeight: CGFloat = 46
        private static let textSize: CGFloat = 16
        private static let cornerRadius: CGFloat = 18
        private static let padding: CGFloat = 6

        var body: some View {
            VStack(spacing: 0) {
                if let heading {
                    Text(heading)
                        .font(.system(size: Self.textSize, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
                        .padding(.horizontal, 12)
                        .accessibilityAddTraits(.isHeader)
                }
                if items.isEmpty, let emptyMessage {
                    Text(emptyMessage)
                        .font(.system(size: Self.textSize))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
                        .padding(.horizontal, 12)
                }
                ForEach(items) { item in
                    HStack(spacing: 0) {
                        Button { choose(item) } label: {
                            Label(item.title, systemImage: item.systemImage)
                                .font(.system(size: Self.textSize, weight: .medium))
                                .padding(.horizontal, 12)
                                .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
                                .contentShape(.rect(cornerRadius: Self.cornerRadius - Self.padding, style: .continuous))
                                .hoverEffect(.highlight)
                        }
                        .buttonStyle(.plain)
                        .pressedInUITests(as: item.title) { choose(item) }
                        if let onRemove = item.onRemove { removeButton(item.title, onRemove) }
                    }
                }
            }
            .padding(Self.padding)
            .frame(width: Self.width)
            .glassBackgroundEffect(in: .rect(cornerRadius: Self.cornerRadius, style: .continuous))
        }

        private func removeButton(_ title: String, _ action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Image(systemName: "trash")
                    .font(.system(size: Self.textSize - 2, weight: .medium))
                    .frame(width: Self.rowHeight, height: Self.rowHeight)
                    .contentShape(.rect(cornerRadius: Self.cornerRadius - Self.padding, style: .continuous))
                    .hoverEffect(.highlight)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(title)")
            .pressedInUITests(as: "Remove \(title)", action)
        }
    }
}
