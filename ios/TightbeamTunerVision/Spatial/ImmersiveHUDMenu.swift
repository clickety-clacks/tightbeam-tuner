import SwiftUI

/// The menu on the button beside the Immersive search field. SwiftUI presents no menus in an
/// Immersive Space, so it is drawn in the HUD itself: it springs out of the button, above it, and
/// back in when something is chosen or anything else in the HUD is tapped.
struct ImmersiveHUDMenu: View {
    struct Item: Identifiable {
        let title: String
        let systemImage: String
        let action: () -> Void
        var id: String { title }
    }

    @Binding var isShown: Bool
    let items: [Item]

    static let width: CGFloat = 210
    static let rowHeight: CGFloat = 46
    static let textSize: CGFloat = 16
    static let cornerRadius: CGFloat = 18
    static let padding: CGFloat = 6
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
                card
                    .transition(.scale(scale: 0.3, anchor: .bottomTrailing).combined(with: .opacity))
                    .padding(.bottom, (ImmersiveSpotlightHUD.size.height + ImmersiveSpotlightHUD.fieldHeight) / 2 + Self.gap)
                    .offset(z: Self.frontOffset)
            }
        }
        .frame(width: ImmersiveSpotlightHUD.size.width, height: ImmersiveSpotlightHUD.size.height, alignment: .bottomTrailing)
        .allowsHitTesting(isShown)
        .animation(ListItemMotion.animation, value: isShown)
    }

    private var card: some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                Button {
                    isShown = false
                    item.action()
                } label: {
                    Label(item.title, systemImage: item.systemImage)
                        .font(.system(size: Self.textSize, weight: .medium))
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
                        .contentShape(.rect(cornerRadius: Self.cornerRadius - Self.padding, style: .continuous))
                        .hoverEffect(.highlight)
                }
                .buttonStyle(.plain)
                .pressedInUITests(as: item.title) {
                    isShown = false
                    item.action()
                }
            }
        }
        .padding(Self.padding)
        .frame(width: Self.width)
        .glassBackgroundEffect(in: .rect(cornerRadius: Self.cornerRadius, style: .continuous))
    }
}
