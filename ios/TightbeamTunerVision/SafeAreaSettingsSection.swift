import SwiftUI

struct IndicatorAppearanceSettingsSection: View {
    var body: some View {
        Section {
            ForEach(IndicatorAppearanceAxis.allCases) { IndicatorAppearanceSlider(axis: $0) }
        } header: {
            Text("Appearance")
        } footer: {
            Text("Lower angles show off-screen window indicators sooner.")
        }
    }
}

private struct IndicatorAppearanceSlider: View {
    let axis: IndicatorAppearanceAxis
    @AppStorage private var angle: Double

    init(axis: IndicatorAppearanceAxis) {
        self.axis = axis
        _angle = AppStorage(wrappedValue: axis.defaultAngle, axis.defaultsKey)
    }

    private var degrees: String { String(format: "%.0f°", angle) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(axis.title)
                Spacer()
                Text(degrees).monospacedDigit().foregroundStyle(.secondary).accessibilityHidden(true)
            }
            Slider(value: $angle, in: axis.range) {
                Text(axis.title)
            }
            .accessibilityValue(Text(degrees))
            .accessibilityIdentifier(axis.defaultsKey)
        }
    }
}

/// Settings for how far toward the edge of view the off-screen window indicators sit, up, down, left
/// and right (`ViewSafeArea`).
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
        // A side with no value of its own shows the one saved for both sides until it is moved.
        _angle = AppStorage(wrappedValue: edge.angle(in: .standard), edge.defaultsKey)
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
