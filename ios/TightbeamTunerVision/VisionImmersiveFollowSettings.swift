import SwiftUI

/// Settings for how tightly the search field, the off-screen window indicators and the arm list
/// follow in the Immersive Space, and the turntable follows the fists, each on its own slider from
/// loose to tight.
struct VisionImmersiveFollowSettingsSection: View {
    var body: some View {
        Section {
            ForEach(ImmersiveFollowSpring.allCases) { spring in
                FollowSpringSlider(spring: spring)
            }
        } header: {
            Text("Immersive follow")
        } footer: {
            Text("How closely each follows you, or your fists, in Immersive. Loose ones swing after you and settle; tight ones stay right with you.")
        }
    }
}

private struct FollowSpringSlider: View {
    let spring: ImmersiveFollowSpring
    @AppStorage private var stiffness: Double

    init(spring: ImmersiveFollowSpring) {
        self.spring = spring
        _stiffness = AppStorage(wrappedValue: Double(spring.defaultStiffness), spring.defaultsKey)
    }

    private static let range = ImmersiveFollowSpring.stiffnessRange

    /// The slider moves evenly in how the follow feels, so it runs on a log scale of stiffness.
    private var position: Binding<Double> {
        Binding(
            get: {
                let low = log(Double(Self.range.lowerBound)), high = log(Double(Self.range.upperBound))
                return (log(stiffness) - low) / (high - low)
            },
            set: { value in
                let low = log(Double(Self.range.lowerBound)), high = log(Double(Self.range.upperBound))
                stiffness = exp(low + value * (high - low))
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(spring.title)
            Slider(value: position, in: 0...1) {
                Text(spring.title)
            } minimumValueLabel: {
                Text("Loose").font(.caption).fixedSize()
            } maximumValueLabel: {
                Text("Tight").font(.caption).fixedSize()
            }
            .accessibilityValue(Text(String(format: "%.0f%%", position.wrappedValue * 100)))
        }
    }
}
