import SwiftUI

/// The tabs of Settings on Vision Pro, by the kind of setting. What each holds is in
/// `SettingsView.sections(of:)`.
enum VisionSettingsTab: String, CaseIterable, Identifiable {
    case general
    case sounds
    case flames
    case gestures
    case safeArea
    case following
    case windowScaling

    /// Where the tab last used is kept, so Settings opens on it again.
    static let defaultsKey = "settingsTab"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .sounds: "Sounds"
        case .flames: "Flames"
        case .gestures: "Gestures"
        case .safeArea: "Indicators"
        case .following: "Following"
        case .windowScaling: "Window Scaling"
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .sounds: "speaker.wave.2"
        case .flames: "flame"
        case .gestures: "hand.draw"
        case .safeArea: "viewfinder"
        case .following: "figure.walk.motion"
        case .windowScaling: "arrow.down.right.and.arrow.up.left"
        }
    }
}

/// Settings' tabs: a strip of icons beside its leading edge that widens over it to show their names
/// while it is looked at, like the system's tab bar. It sits inside the leading edge of the sheet
/// in shared space and just outside the Settings window in Immersive.
///
/// The view is as wide as the strip gets. Only the icons can be looked at and pinched, so the names'
/// room, clear until then, leaves the settings under it to be used.
struct VisionSettingsTabStrip: View {
    @AppStorage(VisionSettingsTab.defaultsKey) private var selection = VisionSettingsTab.general
    @Namespace private var look

    /// The strip, while only its icons show.
    nonisolated static let width: CGFloat = iconSize + padding * 2
    /// The strip, while the names show too.
    static let openWidth: CGFloat = 196
    /// Between the strip and the window.
    nonisolated static let gap: CGFloat = 16
    nonisolated static let height: CGFloat = {
        let count = CGFloat(VisionSettingsTab.allCases.count)
        return count * iconSize + (count - 1) * spacing + padding * 2
    }()
    private nonisolated static let iconSize: CGFloat = 44
    private nonisolated static let spacing: CGFloat = 12
    private nonisolated static let padding: CGFloat = 12
    /// The visible strip in the Settings window's local coordinates, in meters.
    nonisolated static func spatialBounds(windowWidth: CGFloat) -> (lower: SIMD2<Float>, upper: SIMD2<Float>) {
        let right = -Float(windowWidth / 2 + gap) / WindowOcclusion.pointsPerMeter
        let halfHeight = Float(height / 2) / WindowOcclusion.pointsPerMeter
        return (SIMD2(right - Float(width) / WindowOcclusion.pointsPerMeter, -halfHeight), SIMD2(right, halfHeight))
    }

    /// How long a look lasts before the names show, as with the system's tab bar, and how long they
    /// stay after it.
    private static let openDelay = 0.25
    private static let closeDelay = 0.2
    /// Shows the names all the time, for a picture of them from the simulator, where nobody looks.
    private static let staysOpen: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.environment["TUNER_UITEST_SETTINGS_TAB_NAMES"] != nil
        #else
        false
        #endif
    }()

    var body: some View {
        VStack(spacing: Self.spacing) {
            ForEach(VisionSettingsTab.allCases) { tab in button(tab) }
        }
        .padding(Self.padding)
        .frame(width: Self.openWidth, height: Self.height, alignment: .leading)
        .glassBackgroundEffect(in: .rect(cornerRadius: Self.width / 2, style: .continuous))
        .hoverEffect(in: HoverEffectGroup(look)) { effect, isActive, _ in
            effect.animation(Self.animation(isActive)) {
                $0.clipShape(
                    RoundedRectangle(cornerRadius: Self.width / 2, style: .continuous)
                        .size(width: isActive || Self.staysOpen ? Self.openWidth : Self.width, height: Self.height)
                )
            }
        }
        .contentShape([.interaction, .hoverEffect], LeadingArea(width: Self.width))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings tabs")
    }

    private func button(_ tab: VisionSettingsTab) -> some View {
        let openWidth = Self.openWidth - Self.padding * 2
        return Button { selection = tab } label: {
            HStack(spacing: 8) {
                Image(systemName: tab.systemImage)
                    .symbolVariant(.fill)
                    .font(.system(size: 21, weight: .medium))
                    .frame(width: Self.iconSize, height: Self.iconSize)
                Text(tab.title)
                    .font(.system(size: 17, weight: .medium))
                    .lineLimit(1)
                    .hoverEffect(in: HoverEffectGroup(look)) { effect, isActive, _ in
                        effect.animation(Self.animation(isActive)) { $0.opacity(isActive || Self.staysOpen ? 1 : 0) }
                    }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .frame(width: openWidth, height: Self.iconSize)
            .background {
                ZStack {
                    Capsule().fill(.white.opacity(selection == tab ? 0.22 : 0))
                    // Brightens under the eyes.
                    Capsule().fill(.white.opacity(0.14))
                        .hoverEffect { effect, isActive, _ in effect.opacity(isActive ? 1 : 0) }
                }
                .hoverEffect(in: HoverEffectGroup(look)) { effect, isActive, _ in
                    effect.animation(Self.animation(isActive)) {
                        $0.clipShape(Capsule().size(width: isActive || Self.staysOpen ? openWidth : Self.iconSize, height: Self.iconSize))
                    }
                }
            }
            .frame(width: Self.iconSize, alignment: .leading)
            .contentShape([.interaction, .hoverEffect], LeadingArea(width: Self.iconSize))
        }
        .buttonStyle(StillButtonStyle())
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(selection == tab ? .isSelected : [])
        .pressedInUITests(as: "\(tab.title) tab") { selection = tab }
    }

    private static func animation(_ isActive: Bool) -> Animation {
        .easeOut(duration: 0.2).delay(isActive ? openDelay : closeDelay)
    }

    /// The part that can be looked at and pinched, where the icons are.
    private struct LeadingArea: Shape {
        let width: CGFloat
        func path(in rect: CGRect) -> Path { Path(CGRect(x: rect.minX, y: rect.minY, width: width, height: rect.height)) }
    }

    /// Without the system's own highlight, which would cover the names' room too.
    private struct StillButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
        }
    }
}
