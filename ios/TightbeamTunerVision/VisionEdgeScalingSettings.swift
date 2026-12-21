import SwiftUI

struct VisionEdgeScalingSection: View {
    @State private var direction = WindowScalingAxis.sideways
    @State private var sidewaysAngle = 0.0
    @State private var verticalAngle = 0.0

    private var angle: Binding<Double> {
        switch direction {
        case .sideways: $sidewaysAngle
        case .upDown: $verticalAngle
        }
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 16) {
                Text("Choose how much a window shrinks as you turn away from its center.")
                    .foregroundStyle(.secondary)
                Picker("Direction", selection: $direction) {
                    ForEach(WindowScalingAxis.allCases) { direction in
                        Text(direction.title).tag(direction)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("windowScalingDirection")
                .pressedInUITests(as: "Choose Up and down") { direction = .upDown }

                ScalingDirectionSettings(direction: direction, angle: angle)
                    .id(direction)
            }
            .padding(.vertical, 4)
        }

        Section {
            FocusedDepthSlider()
        }
    }
}

private extension WindowScalingAxis {
    func angleLabel(_ signedAngle: Double) -> String {
        let magnitude = abs(signedAngle).formatted()
        guard signedAngle != 0 else { return "0° · centered" }
        let way = switch self {
        case .sideways: signedAngle > 0 ? "right" : "left"
        case .upDown: signedAngle > 0 ? "up" : "down"
        }
        return "\(magnitude)° \(way)"
    }
}

private struct ScalingDirectionSettings: View {
    let direction: WindowScalingAxis
    @Binding var angle: Double
    @AppStorage private var fullSizeAngle: Double
    @AppStorage private var rampWidth: Double
    @AppStorage private var endpointPercent: Double

    init(direction: WindowScalingAxis, angle: Binding<Double>) {
        self.direction = direction
        _angle = angle
        let zone = direction.zoneSetting
        let ramp = direction.rampSetting
        let endpoint = direction.endpointSetting
        _fullSizeAngle = AppStorage(wrappedValue: Double(zone.value()), zone.defaultsKey)
        _rampWidth = AppStorage(wrappedValue: Double(ramp.value()), ramp.defaultsKey)
        _endpointPercent = AppStorage(wrappedValue: Double(endpoint.value()), endpoint.defaultsKey)
    }

    private var preview: some View {
        let response = WindowScalingResponse(
            zoneDegrees: Float(fullSizeAngle), rampDegrees: Float(rampWidth), endpointPercent: Float(endpointPercent)
        )
        return ScalingTurnPreview(
            direction: direction, angle: $angle, fullSizeAngle: fullSizeAngle, rampWidth: rampWidth,
            endpointPercent: endpointPercent, scale: Double(response.scale(atDegrees: Float(angle)))
        )
        .pressedInUITests(as: "Preview a head turn") { angle = 65 }
    }

    private var controls: some View {
        return VStack(alignment: .leading, spacing: 14) {
            ScalingSlider(
                title: "Keep full size for", value: $fullSizeAngle, range: direction.zoneSetting.displayRange(),
                displayedValue: "\(fullSizeAngle.formatted())°", unit: "°", identifier: "windowScalingFullSizeAngle",
                hint: "Measured from the center in either direction."
            )
            ScalingSlider(
                title: "Ease into shrinking over", value: $rampWidth, range: direction.rampSetting.displayRange(),
                displayedValue: "\(rampWidth.formatted())°", unit: "°", identifier: "windowScalingRampWidth",
                hint: "Shrinking starts gently after \(fullSizeAngle.formatted())° and reaches its usual rate at \((fullSizeAngle + rampWidth).formatted())°."
            )
            ScalingSlider(
                title: "Size at a 90° turn", value: $endpointPercent, range: direction.endpointSetting.displayRange(),
                displayedValue: "\(endpointPercent.formatted())%", unit: "%", identifier: "windowScalingEndpoint",
                hint: "100% keeps the original size."
            )
            .pressedInUITests(as: direction == .sideways ? "Set sideways endpoint to 20 percent" : "Set vertical endpoint to 20 percent") {
                endpointPercent = Double(direction.endpointSetting.range.lowerBound)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 18) {
                preview.frame(minWidth: 195)
                controls.frame(minWidth: 230)
            }
            VStack(alignment: .leading, spacing: 16) {
                preview
                controls
            }
        }
    }
}

private struct FocusedDepthSlider: View {
    private static let setting = ImmersiveEdgeSetting.depthDistance
    @AppStorage(Self.setting.defaultsKey) private var distance = Double(Self.setting.defaultValue)

    private var centimeters: Binding<Double> {
        Binding(get: { distance * 100 }, set: { distance = $0 / 100 })
    }

    var body: some View {
        ScalingSlider(
            title: "Depth", value: centimeters, range: Self.setting.displayRange(multiplier: 100),
            displayedValue: "\(centimeters.wrappedValue.formatted(.number.precision(.fractionLength(0)))) cm",
            unit: " cm", identifier: Self.setting.defaultsKey,
            hint: "Bring the window you look at this much closer."
        )
        .id(Self.setting.defaultsKey)
    }
}

private extension ImmersiveEdgeSetting {
    func displayRange(multiplier: Float = 1) -> ClosedRange<Double> {
        Double((range.lowerBound * multiplier).rounded())...Double((range.upperBound * multiplier).rounded())
    }
}

private struct ScalingTurnPreview: View {
    let direction: WindowScalingAxis
    @Binding var angle: Double
    let fullSizeAngle: Double
    let rampWidth: Double
    let endpointPercent: Double
    let scale: Double

    private var angleLabel: String { direction.angleLabel(angle) }

    private var sizeLabel: String {
        scale.formatted(.percent.precision(.fractionLength(0...2)))
    }

    private var feedback: String {
        if endpointPercent == 100 { return "Full size at every angle." }
        if abs(angle) <= fullSizeAngle {
            return "Full size. Turn past \(fullSizeAngle.formatted())° to start shrinking."
        }
        if abs(angle) < fullSizeAngle + rampWidth {
            return "Easing into shrinking. The dotted outline shows full size."
        }
        return "Shrinking with your turn. The dotted outline shows full size."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Try a head turn").font(.headline)
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                    .frame(width: 152, height: 96)

                RoundedRectangle(cornerRadius: 12)
                    .fill(.mint.gradient)
                    .frame(width: 152, height: 96)
                    .scaleEffect(scale)

                Text(sizeLabel)
                    .font(.title2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.black)
                    .scaleEffect(max(scale, 0.4))
                    .accessibilityLabel("Window size")
                    .accessibilityValue(sizeLabel)
                    .accessibilityIdentifier("windowScalingPreviewSize")
            }
            .frame(maxWidth: .infinity)
            .frame(height: 120)
            .background(.mint.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))

            ScalingSlider(
                title: "Preview angle", value: $angle, range: -Double(WindowScalingResponse.endpointDegrees)...Double(WindowScalingResponse.endpointDegrees),
                displayedValue: angleLabel, unit: "°", identifier: "windowScalingPreviewAngle",
                hint: feedback
            )
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .frame(maxWidth: .infinity)
    }
}

private struct ScalingSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let displayedValue: String
    let unit: String
    let identifier: String
    let hint: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent {
                Text(displayedValue).monospacedDigit()
            } label: {
                Text(title).fontWeight(.medium)
            }

            Slider(value: $value, in: range, step: 1) {
                Text(title)
            } minimumValueLabel: {
                Text("\(range.lowerBound.formatted())\(unit)").font(.caption).fixedSize()
            } maximumValueLabel: {
                Text("\(range.upperBound.formatted())\(unit)").font(.caption).fixedSize()
            }
            .accessibilityValue(Text(displayedValue))
            .accessibilityIdentifier(identifier)

            Text(hint)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
