import SwiftUI

/// The flames in Settings: how far they reach round windows, and how all of them move and look.
struct FlameSettingsSection: View {
    var body: some View {
        Section {
            ForEach(FlameSetting.allCases) { FlameSlider(setting: $0) }
        } header: {
            Text("Flames")
        } footer: {
            Text("How the flames in Immersive look. Distance is how far they reach from a window. The rest also changes the flames of off-screen flags.")
        }
    }
}

private struct FlameSlider: View {
    let setting: FlameSetting
    @AppStorage private var value: Double

    init(setting: FlameSetting) {
        self.setting = setting
        _value = AppStorage(setting)
    }

    var body: some View {
        let range = setting.range
        VStack(alignment: .leading, spacing: 4) {
            Text(setting.title)
            Slider(value: $value, in: range) {
                Text(setting.title)
            } minimumValueLabel: {
                Text(setting.ends.low).font(.caption).fixedSize()
            } maximumValueLabel: {
                Text(setting.ends.high).font(.caption).fixedSize()
            }
            .accessibilityLabel(Text(setting.title))
            .accessibilityIdentifier("flame-slider-\(setting.title)")
            .accessibilityValue(Text(String(
                format: "%.0f%%", (value - range.lowerBound) / (range.upperBound - range.lowerBound) * 100
            )))
        }
    }
}
