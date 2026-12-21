import SwiftUI

/// Settings for how tightly the search field, the off-screen window indicators and the arm list
/// follow in the Immersive Space, each on its own slider from loose to tight.
struct VisionFollowSettingsSection: View {
    @AppStorage(AgentBarIdleDelay.key) private var idleDelay = AgentBarIdleDelay.defaultValue

    var body: some View {
        Section {
            Stepper {
                LabeledContent("Agent bar idle delay", value: "\(idleDelay.formatted()) s")
                    .accessibilityValue(Text("\(idleDelay.formatted()) seconds"))
            } onIncrement: {
                idleDelay += 1
            } onDecrement: {
                idleDelay = max(0, idleDelay - 1)
            }
        } header: {
            Text("Agent bar")
        } footer: {
            Text("How long the bar stays open after you look away when there are no results.")
        }

        Section {
            ForEach(ImmersiveFollowSpring.allCases.filter { $0 != .turntable }) { spring in
                FollowSpringSlider(spring: spring)
            }
        } header: {
            Text("Immersive follow")
        } footer: {
            Text("How closely each follows you in Immersive. Loose ones swing after you and settle; tight ones stay right with you.")
        }

        Section {
            ForEach(HeadStabilitySetting.allCases) { setting in
                HeadStabilitySlider(setting: setting)
            }
        } header: {
            Text("Head Stability")
        } footer: {
            Text("Keeps window scaling, Depth, peripheral indicators, and gap targeting steady during small head turns. A dead zone of 0° uses raw head direction.")
        }

        Section {
            ForwardHysteresisSlider()
        } header: {
            Text("Forward")
        } footer: {
            Text("How long you keep facing a new direction before Forward, and the bright arc on the floor, turn to follow it. Brief glances shorter than this leave Forward where it is.")
        }
    }
}

private struct ForwardHysteresisSlider: View {
    @AppStorage(ForwardHysteresisSetting.defaultsKey) private var seconds = ForwardHysteresisSetting.defaultValue

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent("Forward Hysteresis", value: "\(seconds.formatted()) s")
            Slider(value: $seconds, in: ForwardHysteresisSetting.range, step: 0.5) {
                Text(ForwardHysteresisSetting.title)
            }
            .accessibilityValue("\(seconds.formatted()) seconds")
            .accessibilityIdentifier(ForwardHysteresisSetting.defaultsKey)
        }
    }
}

private struct HeadStabilitySlider: View {
    let setting: HeadStabilitySetting
    @AppStorage private var degrees: Double

    init(setting: HeadStabilitySetting) {
        self.setting = setting
        _degrees = AppStorage(wrappedValue: setting.defaultValue, setting.defaultsKey)
    }

    var body: some View {
        let value = "\(degrees.formatted())°"
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(setting == .deadZone ? "Dead Zone" : "Smooth Ramp", value: value)
            Slider(value: $degrees, in: setting.range, step: 0.5) {
                Text(setting.title)
            }
            .accessibilityValue("\(degrees.formatted()) degrees")
            .accessibilityIdentifier(setting.defaultsKey)
        }
    }
}

/// How tightly the turntable follows the fists in the Immersive Space.
struct VisionTurntableSettingsSection: View {
    var body: some View {
        Section {
            FollowSpringSlider(spring: .turntable)
        } header: {
            Text("Two fists")
        } footer: {
            Text("How closely the windows follow your fists in Immersive. Loose, they swing after your fists and settle; tight, they stay right with them.")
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

enum AgentBarIdleDelay {
    static let key = "agentBarIdleDelay"
    static let defaultValue: Double = 3
}
