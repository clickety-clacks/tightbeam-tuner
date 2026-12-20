import SwiftUI

/// Settings for how much smaller windows in the Immersive Space are drawn toward the edges of view,
/// and how the shrinking goes, sideways and up and down apart.
struct VisionEdgeScalingSection: View {
    var body: some View {
        Section {
            EdgeSettingSlider(setting: .sidewaysAmount)
            EdgeSettingSlider(setting: .sidewaysCurve)
            EdgeSettingSlider(setting: .upDownAmount)
            EdgeSettingSlider(setting: .upDownCurve)
        } header: {
            Text("Window scaling")
        } footer: {
            Text("In Immersive, windows are drawn smaller the further they are from where your head points. The amount is how small they get at the far edge. The curve goes from shrinking steadily from the center to staying near full size until close to the edge. Their real sizes stay the same.")
        }
    }
}

private struct EdgeSettingSlider: View {
    let setting: ImmersiveEdgeSetting
    @AppStorage private var value: Double

    init(setting: ImmersiveEdgeSetting) {
        self.setting = setting
        _value = AppStorage(wrappedValue: Double(setting.defaultValue), setting.defaultsKey)
    }

    var body: some View {
        let range = Double(setting.range.lowerBound)...Double(setting.range.upperBound)
        VStack(alignment: .leading, spacing: 4) {
            Text(setting.title)
            Slider(value: $value, in: range) {
                Text(setting.title)
            } minimumValueLabel: {
                Text(setting.isAmount ? "Off" : "Steady").font(.caption).fixedSize()
            } maximumValueLabel: {
                Text(setting.isAmount ? "Small" : "Late").font(.caption).fixedSize()
            }
            .accessibilityValue(Text(String(format: "%.0f%%", value * 100)))
            .accessibilityIdentifier(setting.defaultsKey)
        }
        .id(setting.defaultsKey)
    }
}
