import SwiftUI

/// Settings for how far toward the edge of view the off-screen window indicators sit, up, down and to
/// the sides (`ViewSafeArea`).
struct SafeAreaSettingsSection: View {
    var body: some View {
        Section {
            ForEach(ViewSafeArea.Edge.allCases) { SafeAreaSlider(edge: $0) }
        } header: {
            Text("Safe Area")
        } footer: {
            Text("How far from straight ahead the off-screen window indicators sit in Immersive. They move as you drag.")
        }
    }
}

private struct SafeAreaSlider: View {
    let edge: ViewSafeArea.Edge
    @AppStorage private var angle: Double

    init(edge: ViewSafeArea.Edge) {
        self.edge = edge
        _angle = AppStorage(wrappedValue: edge.defaultAngle, edge.defaultsKey)
    }

    private var degrees: String { String(format: "%.0f°", angle) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(edge.title)
                Spacer()
                Text(degrees).monospacedDigit().foregroundStyle(.secondary).accessibilityHidden(true)
            }
            Slider(value: $angle, in: edge.range) {
                Text(edge.title)
            } minimumValueLabel: {
                Text("Center").font(.caption).fixedSize()
            } maximumValueLabel: {
                Text("Edge").font(.caption).fixedSize()
            }
            .accessibilityValue(Text(degrees))
            .accessibilityIdentifier(edge.defaultsKey)
        }
    }
}
