import SwiftUI

struct VisionEdgeScalingSection: View {
    let sample: WindowScalingSample?

    var body: some View {
        Section {
            EdgeSettingSlider(setting: .sidewaysAmount)
            WindowResponseEditor(response: .sideways, sample: sample)
            EdgeSettingSlider(setting: .upDownAmount)
            WindowResponseEditor(response: .vertical, sample: sample)
        } footer: {
            if sample == nil {
                Text("Open Settings in Immersive to see the live window marker.")
            }
        }
        Section {
            EdgeSettingSlider(setting: .depthDistance)
        } footer: {
            Text("How far the window you point your head at comes forward. Look away and it returns.")
        }
    }
}

private enum WindowResponse: Equatable {
    case sideways, vertical

    var shape: ImmersiveEdgeSetting { self == .sideways ? .sidewaysCurve : .upDownCurve }
    var strength: ImmersiveEdgeSetting { self == .sideways ? .sidewaysAmount : .upDownAmount }

    func falloff(strength: Float, shape: Float) -> EdgeScaling.Falloff {
        var falloff = self == .sideways ? EdgeScaling().sideways : EdgeScaling().upDown
        (falloff.amount, falloff.curve) = (strength, shape)
        return falloff
    }

    func angle(of sample: WindowScalingSample) -> Float {
        abs(self == .sideways ? sample.angles.x : sample.angles.y) * 180 / .pi
    }
}

private struct WindowResponseEditor: View {
    let response: WindowResponse
    let sample: WindowScalingSample?
    @AppStorage private var shape: Double
    @AppStorage private var strength: Double

    init(response: WindowResponse, sample: WindowScalingSample?) {
        self.response = response
        self.sample = sample
        _shape = AppStorage(wrappedValue: Double(response.shape.defaultValue), response.shape.defaultsKey)
        _strength = AppStorage(wrappedValue: Double(response.strength.defaultValue), response.strength.defaultsKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(response.shape.title)
            Text("Drag the ring left to shrink sooner, or right to shrink later.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Window size (% of saved size)")
                .font(.caption)
            GeometryReader { plot(in: $0.size) }
                .frame(height: 124)
            Text("Head angle from center (°)")
                .font(.caption)
                .frame(maxWidth: .infinity)
            if let sample {
                Label {
                    Text("This window: \(response.angle(of: sample), specifier: "%.0f")° · \(sample.drawnScale * 100, specifier: "%.0f")% size")
                        .monospacedDigit()
                } icon: {
                    Image(systemName: "diamond.fill").foregroundStyle(.cyan)
                }
                .font(.caption)
                .accessibilityIdentifier(response.shape.defaultsKey + ".live")
            }
            Button("Reset to Default") { shape = Double(response.shape.defaultValue) }
                .buttonStyle(.borderless)
                .font(.caption)
                .accessibilityLabel("Reset \(response.shape.title) to default")
                .accessibilityIdentifier(response.shape.defaultsKey + ".reset")
        }
        .padding(.vertical, 4)
    }

    private func plot(in size: CGSize) -> some View {
        let frame = CGRect(x: 37, y: 13, width: max(size.width - 56, 1), height: size.height - 35)
        let falloff = response.falloff(strength: Float(strength), shape: Float(shape))
        let endAngle = falloff.edge * 180 / .pi
        func handleAngle(for curve: Float) -> Float { endAngle * WindowResponsePower.halfEffectInput(curve: curve) }
        let angle = handleAngle(for: Float(shape))
        let limits = handleAngle(for: response.shape.range.lowerBound)...handleAngle(for: response.shape.range.upperBound)
        func moveHandle(to angle: Float) {
            let fraction = min(max(angle, limits.lowerBound), limits.upperBound) / endAngle
            let curve = WindowResponsePower.curve(halfEffectInput: fraction)
            shape = Double(min(max(curve, response.shape.range.lowerBound), response.shape.range.upperBound))
        }
        let levels: [Float] = [1, 0.5, 0]

        func x(_ angle: Float) -> CGFloat { frame.minX + frame.width * CGFloat(angle / endAngle) }
        func y(_ factor: Float) -> CGFloat { frame.maxY - frame.height * CGFloat(factor) }
        func point(_ angle: Float) -> CGPoint {
            CGPoint(x: x(angle), y: y(falloff.scale(at: angle * .pi / 180)))
        }

        return ZStack(alignment: .topLeading) {
            Path { path in
                for level in levels {
                    path.move(to: CGPoint(x: frame.minX, y: y(level)))
                    path.addLine(to: CGPoint(x: frame.maxX, y: y(level)))
                }
            }
            .stroke(.secondary.opacity(0.35), lineWidth: 1)

            Path { path in
                path.move(to: point(0))
                for degrees in stride(from: Float(1), to: endAngle, by: 1) {
                    path.addLine(to: point(degrees))
                }
                path.addLine(to: point(endAngle))
            }
            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

            ForEach(levels, id: \.self) { level in
                tick("\(Int(level * 100))%")
                    .frame(width: 33, alignment: .trailing)
                    .position(x: 16.5, y: y(level))
            }
            tick("0°").position(x: x(0), y: frame.maxY + 13)
            tick("\(Int(endAngle.rounded()))°+").position(x: x(endAngle), y: frame.maxY + 13)

            if let sample {
                Image(systemName: "diamond.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.cyan)
                    .position(x: x(min(response.angle(of: sample), endAngle)), y: y(min(max(sample.drawnScale, 0), 1)))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            let travel = x(limits.upperBound) - x(limits.lowerBound)
            // Native indirect input and accessibility use the plotted ring as their handle.
            Slider(value: Binding(get: { angle }, set: moveHandle), in: limits) {
                Text(response.shape.title)
            }
            .labelsHidden()
            .tint(.clear)
            .opacity(0.02)
            .frame(width: travel + 32, height: 44)
            .contentShape(CurveHandleHitArea(centerX: x(angle) - x(limits.lowerBound) + 16))
            .accessibilityValue(Text("Half effect at \(angle, specifier: "%.1f") degrees"))
            .accessibilityHint("Adjust to make the window shrink sooner or later.")
            .accessibilityIdentifier(response.shape.defaultsKey)
            .pressedInUITests(as: "Earlier \(response.shape.title)") { moveHandle(to: angle - 12) }
            .position(x: x(limits.lowerBound) + travel / 2, y: point(angle).y)

            Circle()
                .fill(Color.accentColor)
                .overlay(Circle().strokeBorder(.white, lineWidth: 3))
                .shadow(color: .black.opacity(0.5), radius: 2)
                .frame(width: 21, height: 21)
                .position(point(angle))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func tick(_ title: String) -> some View {
        Text(title)
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .fixedSize()
            .accessibilityHidden(true)
    }
}

private struct CurveHandleHitArea: Shape {
    let centerX: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: centerX - 22, y: rect.midY - 22, width: 44, height: 44))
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
        let depth = setting == .depthDistance
        let display = depth ? "\(Int((value * 100).rounded())) cm" : "\(Int((value * 100).rounded()))%"
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(setting.title)
                Spacer()
                if depth { Text(value == 0 ? "Off" : display).monospacedDigit() }
            }
            Slider(value: $value, in: range) {
                Text(setting.title)
            } minimumValueLabel: {
                Text("Off").font(.caption).fixedSize()
            } maximumValueLabel: {
                Text(depth ? "\(Int((range.upperBound * 100).rounded())) cm" : "Small").font(.caption).fixedSize()
            }
            .accessibilityValue(Text(value == 0 ? "Off" : display))
            .accessibilityIdentifier(setting.defaultsKey)
        }
        .id(setting.defaultsKey)
    }
}
