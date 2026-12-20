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
            EdgeSettingSlider(setting: .depth)
            EdgeSettingSlider(setting: .deadZone)
        } footer: {
            Text("In Immersive, windows are drawn smaller the further they are from where your head points. The amount is how small they get at the far edge. The curve goes from shrinking steadily from the center to staying near full size until close to the edge. Depth brings the window you face closer and moves peripheral windows farther away. Dead Zone is the angle around where you look within which both effects stay steady.")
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
        let isDeadZone = setting == .deadZone
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(setting.title)
                if isDeadZone {
                    Spacer()
                    Text(String(format: "%.0f°", value))
                }
            }
            Slider(value: $value, in: range) {
                Text(setting.title)
            } minimumValueLabel: {
                Text(isDeadZone ? "0°" : ((setting.isAmount || setting == .depth) ? "Off" : "Steady")).font(.caption).fixedSize()
            } maximumValueLabel: {
                Text(isDeadZone ? "\(Int(range.upperBound))°" : (setting == .depth ? "Strong" : (setting.isAmount ? "Small" : "Late"))).font(.caption).fixedSize()
            }
            .accessibilityValue(Text(isDeadZone ? String(format: "%.0f°", value) : String(format: "%.0f%%", value * 100)))
            .accessibilityIdentifier(setting.defaultsKey)
        }
        .id(setting.defaultsKey)
    }
}
