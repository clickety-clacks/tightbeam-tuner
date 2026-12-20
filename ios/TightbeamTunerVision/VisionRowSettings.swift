import SwiftUI

/// Settings for the rows of windows in the Immersive Space: the height a row rests at, the force it
/// takes two fists to switch to the next one, and how long a window is held still before a row makes room.
struct VisionRowSettingsSection: View {
    var body: some View {
        Section {
            RowSettingSlider(setting: .height, low: "Lower", high: "Higher")
            RowSettingSlider(setting: .force, low: "Light", high: "Firm")
            RowSettingSlider(setting: .hold, low: "1 s", high: "8 s")
        } header: {
            Text("Rows")
        } footer: {
            Text("The height is where the row in front of you rests, from below your eyes to a little above them. In Immersive the windows move with the slider. The force is how hard you pull up or down with two fists to switch rows. Hold a window you are dragging still over a row for that long, and the row makes room for it.")
        }
    }
}

private struct RowSettingSlider: View {
    let setting: ImmersiveRowSetting
    let low: String, high: String
    @AppStorage private var value: Double

    init(setting: ImmersiveRowSetting, low: String, high: String) {
        self.setting = setting
        self.low = low
        self.high = high
        _value = AppStorage(wrappedValue: Double(setting.defaultValue), setting.defaultsKey)
    }

    /// The height and hold sliders move evenly. The force slider moves evenly in how the force feels,
    /// so it runs on a log scale.
    private var position: Binding<Double> {
        let (from, to) = (Double(setting.range.lowerBound), Double(setting.range.upperBound))
        switch setting {
        case .height, .hold:
            return Binding { (value - from) / (to - from) } set: { value = from + $0 * (to - from) }
        case .force:
            return Binding { log(value / from) / log(to / from) } set: { value = from * pow(to / from, $0) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(setting.title)
            Slider(value: position, in: 0...1) {
                Text(setting.title)
            } minimumValueLabel: {
                Text(low).font(.caption).fixedSize()
            } maximumValueLabel: {
                Text(high).font(.caption).fixedSize()
            }
            .accessibilityValue(Text(String(format: "%.0f%%", position.wrappedValue * 100)))
            .accessibilityIdentifier(setting.defaultsKey)
        }
        .id(setting.defaultsKey)
        .pressedInUITests(as: "\(setting.title) 0%") { position.wrappedValue = 0 }
        .pressedInUITests(as: "\(setting.title) 50%") { position.wrappedValue = 0.5 }
        .pressedInUITests(as: "\(setting.title) 100%") { position.wrappedValue = 1 }
    }
}
