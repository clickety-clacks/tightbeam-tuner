import SwiftUI

/// Updated by the existing Immersive frame. Nothing is published for an untracked frame.
@MainActor
@Observable
final class WindowScalingHeadPreview {
    private(set) var angles: SIMD2<Float>?

    func update(angles: SIMD2<Float>?) {
        if self.angles != angles { self.angles = angles }
    }

    func degrees(for axis: WindowScalingAxis) -> Float? {
        angles.map { (axis == .sideways ? $0.x : $0.y) * (180 / Float.pi) }
    }
}

struct VisionEdgeScalingSection: View {
    let headPreview: WindowScalingHeadPreview?
    @State private var direction = WindowScalingAxis.sideways

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 16) {
                Picker("Direction", selection: $direction) {
                    ForEach(WindowScalingAxis.allCases) { direction in
                        Text(direction.title).tag(direction)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("windowScalingDirection")
                .pressedInUITests(as: "Choose Up and down") { direction = .upDown }

                ScalingDirectionSettings(direction: direction, headPreview: headPreview)
                    .id(direction)
            }
            .padding(.vertical, 4)
        }

        Section {
            FocusedDepthSlider()
        }
    }
}

private struct ScalingDirectionSettings: View {
    let direction: WindowScalingAxis
    let headPreview: WindowScalingHeadPreview?
    @AppStorage private var fullSizeAngle: Double
    @AppStorage private var rampWidth: Double
    @AppStorage private var shape: Double
    @AppStorage private var endpointPercent: Double

    init(direction: WindowScalingAxis, headPreview: WindowScalingHeadPreview?) {
        self.direction = direction
        self.headPreview = headPreview
        let zone = direction.zoneSetting
        let ramp = direction.rampSetting
        let shape = direction.shapeSetting
        let endpoint = direction.endpointSetting
        _fullSizeAngle = AppStorage(wrappedValue: Double(zone.value()), zone.defaultsKey)
        _rampWidth = AppStorage(wrappedValue: Double(ramp.value()), ramp.defaultsKey)
        _shape = AppStorage(wrappedValue: Double(shape.value()), shape.defaultsKey)
        _endpointPercent = AppStorage(wrappedValue: Double(endpoint.value()), endpoint.defaultsKey)
    }

    var body: some View {
        let preview = ScalingTurnPreview(direction: direction, response: direction.response(), headPreview: headPreview)
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 18) {
                preview.frame(minWidth: 230)
                controls.frame(minWidth: 230)
            }
            VStack(alignment: .leading, spacing: 16) {
                preview
                controls
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScalingSlider(
                title: "Dead zone", value: $fullSizeAngle, range: direction.zoneSetting.displayRange(),
                displayedValue: "\(fullSizeAngle.formatted())°", unit: "°", identifier: "windowScalingFullSizeAngle",
                hint: "Stays full size this far from the center."
            )
            ScalingSlider(
                title: "Smooth start", value: $rampWidth, range: direction.rampSetting.displayRange(),
                displayedValue: "\(rampWidth.formatted())°", unit: "°", identifier: "windowScalingRampWidth",
                hint: "Eases into shrinking over this many more degrees."
            )
            ScalingSlider(
                title: "Shrink sooner or later", value: $shape, range: direction.shapeSetting.displayRange(),
                displayedValue: shape.formatted(), unit: "", identifier: "windowScalingShape",
                hint: "Move right to keep windows larger for longer."
            )
            ScalingSlider(
                title: "Size at the far edge", value: $endpointPercent, range: direction.endpointSetting.displayRange(),
                displayedValue: "\(endpointPercent.formatted())%", unit: "%", identifier: "windowScalingEndpoint",
                hint: "Size at a 90° turn and beyond."
            )
            .pressedInUITests(as: direction == .sideways ? "Set sideways endpoint to 20 percent" : "Set vertical endpoint to 20 percent") {
                endpointPercent = Double(direction.endpointSetting.range.lowerBound)
            }
            Button("Reset direction") {
                let defaults = direction.defaultResponse
                fullSizeAngle = Double(defaults.zoneDegrees)
                rampWidth = Double(defaults.rampDegrees)
                shape = Double(defaults.shape)
                endpointPercent = Double(defaults.endpointPercent)
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct FocusedDepthSlider: View {
    // Both start from the same reading the Immersive layout uses, including an earlier Depth.
    @AppStorage private var isEnabled: Bool
    @AppStorage private var centimeters: Double

    init() {
        _isEnabled = AppStorage(wrappedValue: DepthSetting.isEnabled(), DepthSetting.enabledKey)
        _centimeters = AppStorage(wrappedValue: Double(DepthSetting.targetCentimeters()), DepthSetting.targetKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Depth", isOn: $isEnabled)
                .fontWeight(.medium)
                .accessibilityIdentifier(DepthSetting.enabledKey)
            ScalingSlider(
                title: "Distance from your head",
                value: $centimeters,
                range: Double(DepthSetting.targetRange.lowerBound)...Double(DepthSetting.targetRange.upperBound),
                displayedValue: "\(centimeters.formatted(.number.precision(.fractionLength(0)))) cm",
                unit: " cm", identifier: DepthSetting.targetKey,
                hint: "Bring the window you look at this close. One already closer stays where it is."
            )
        }
    }
}

private extension ImmersiveEdgeSetting {
    func displayRange() -> ClosedRange<Double> {
        Double(range.lowerBound.rounded())...Double(range.upperBound.rounded())
    }
}

private struct ScalingTurnPreview: View {
    let direction: WindowScalingAxis
    let response: WindowScalingResponse
    let headPreview: WindowScalingHeadPreview?

    private var degrees: Float? { headPreview?.degrees(for: direction) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Window size").font(.headline)
            HStack(spacing: 12) {
                legend("Dead zone", color: .green)
                legend("Smooth start", color: .yellow)
            }
            ScalingResponseGraph(response: response, degrees: degrees)
                .frame(height: 154)
                .accessibilityHidden(true)
            Text("Head angle from window center")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let degrees {
                let scale = response.scale(atDegrees: degrees)
                let angle = abs(degrees).formatted(.number.precision(.fractionLength(0)))
                let size = scale.formatted(.percent.precision(.fractionLength(0...1)))
                Text("\(angle)° · \(size) size")
                    .monospacedDigit()
                    .accessibilityIdentifier("windowScalingLiveReading")
                Text("Window preview").font(.headline)
                sampleRow("Before · full size", scales: [1, 1, 1])
                sampleRow("At this head angle", scales: [-30, 0, 30].map { offset in
                    response.scale(atDegrees: direction == .sideways ? degrees + offset : degrees)
                })
            } else {
                Text(headPreview == nil ? "Open Settings in Immersive for a live preview." : "Head tracking unavailable.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .frame(maxWidth: .infinity)
    }

    private func legend(_ title: String, color: Color) -> some View {
        Label {
            Text(title)
        } icon: {
            RoundedRectangle(cornerRadius: 2)
                .fill(color.opacity(0.65))
                .frame(width: 10, height: 10)
        }
        .font(.caption)
    }

    private func sampleRow(_ label: String, scales: [Float]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 5) {
                ForEach(scales.indices, id: \.self) { index in
                    ZStack {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color.mint.opacity(index == 1 ? 0.45 : 0.22))
                            .scaleEffect(CGFloat(scales[index]))
                        if index == 1 {
                            RoundedRectangle(cornerRadius: 5)
                                .strokeBorder(.mint, style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        }
                    }
                    .frame(height: 30)
                }
            }
            .accessibilityHidden(true)
        }
    }
}

private struct ScalingResponseGraph: View {
    let response: WindowScalingResponse
    let degrees: Float?

    var body: some View {
        Canvas { context, size in
            let plot = CGRect(x: 33, y: 10, width: size.width - 47, height: size.height - 32)
            let limit = WindowScalingResponse.endpointDegrees
            func x(_ angle: Float) -> CGFloat { plot.minX + plot.width * CGFloat(angle / limit) }
            func y(_ scale: Float) -> CGFloat { plot.maxY - plot.height * CGFloat(scale) }
            func band(from start: Float, to end: Float, color: Color) {
                context.fill(Path(CGRect(x: x(start), y: plot.minY, width: x(end) - x(start), height: plot.height)),
                             with: .color(color.opacity(0.2)))
            }
            band(from: 0, to: response.zoneDegrees, color: .green)
            band(from: response.zoneDegrees, to: response.zoneDegrees + response.rampDegrees, color: .yellow)
            for scale: Float in [0, 0.5, 1] {
                let line = Path { path in
                    path.move(to: CGPoint(x: plot.minX, y: y(scale)))
                    path.addLine(to: CGPoint(x: plot.maxX, y: y(scale)))
                }
                context.stroke(line, with: .color(.secondary.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                context.draw(Text("\(Int(scale * 100))%").font(.caption2).foregroundColor(.secondary),
                             at: CGPoint(x: plot.minX - 4, y: y(scale)), anchor: .trailing)
            }
            for angle: Float in [0, 30, 60, 90] {
                context.draw(Text("\(Int(angle))°").font(.caption2).foregroundColor(.secondary),
                             at: CGPoint(x: x(angle), y: plot.maxY + 5), anchor: .top)
            }
            let curve = Path { path in
                path.move(to: CGPoint(x: x(0), y: y(response.scale(atDegrees: 0))))
                for angle in 1...Int(limit) {
                    let degrees = Float(angle)
                    path.addLine(to: CGPoint(x: x(degrees), y: y(response.scale(atDegrees: degrees))))
                }
            }
            context.stroke(curve, with: .color(.mint), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            if let degrees {
                let angleX = x(min(abs(degrees), limit))
                let scaleY = y(response.scale(atDegrees: degrees))
                let guide = Path { path in
                    path.move(to: CGPoint(x: angleX, y: plot.minY))
                    path.addLine(to: CGPoint(x: angleX, y: plot.maxY))
                }
                context.stroke(guide, with: .color(.yellow.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                context.fill(Path(ellipseIn: CGRect(x: angleX - 4, y: scaleY - 4, width: 8, height: 8)), with: .color(.yellow))
            }
        }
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
