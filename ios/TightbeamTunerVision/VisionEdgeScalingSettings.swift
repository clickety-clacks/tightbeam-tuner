import SwiftUI
import simd

struct VisionEdgeScalingSection: View {
    var body: some View {
        Section {
            EdgeSettingSlider(setting: .deadZone)
            EdgeSettingSlider(setting: .sidewaysAmount)
            WindowResponseEditor(response: .sideways)
            EdgeSettingSlider(setting: .upDownAmount)
            WindowResponseEditor(response: .vertical)
            EdgeSettingSlider(setting: .depth)
            WindowResponseEditor(response: .depth)
        } footer: {
            Text("Drag each point left or right to shape the response. The shaded area is the Dead Zone. Depth is plotted for a window 1 m away.")
        }
    }
}

private enum WindowResponse: Equatable {
    case sideways, vertical, depth

    var shape: ImmersiveEdgeSetting {
        switch self {
        case .sideways: .sidewaysCurve
        case .vertical: .upDownCurve
        case .depth: .depthCurve
        }
    }

    var strength: ImmersiveEdgeSetting {
        switch self {
        case .sideways: .sidewaysAmount
        case .vertical: .upDownAmount
        case .depth: .depth
        }
    }

    var endAngle: Float {
        switch self {
        case .sideways: 90
        case .vertical: 45
        case .depth: 180
        }
    }

    var effectLabel: String {
        self == .depth ? "Drawn distance (% of real distance)" : "Drawn size (% of saved size)"
    }

    var effectRange: ClosedRange<Float> {
        self == .depth ? 0.75...1.25 : 0.2...1
    }

    func preview(strength: Float, shape: Float, deadZone: Float) -> EdgeScaling {
        var settings = EdgeScaling()
        settings.deadZone = deadZone
        switch self {
        case .sideways:
            (settings.sideways.amount, settings.sideways.curve) = (strength, shape)
        case .vertical:
            (settings.upDown.amount, settings.upDown.curve) = (strength, shape)
        case .depth:
            (settings.depth, settings.depthCurve) = (strength, shape)
        }
        return settings
    }

    /// The same response the workspace uses, sampled along one head-relative axis.
    func factor(at angle: Float, settings: EdgeScaling) -> Float {
        let radians = angle * .pi / 180
        let angles = self == .vertical ? SIMD2(0, radians) : SIMD2(radians, 0)
        let position = HeadSpace.point(at: angles, distance: 1)
        let factors = settings.effects(ofWindowAt: position, from: .zero, head: matrix_identity_float4x4)
        return self == .depth ? factors.y : factors.x
    }

    /// The handle marks where the curve reaches half of the effect. For Depth that is
    /// halfway between the closest distance and neutral, on the front half of the plot.
    func handleAngle(for shape: Float, deadZone: Float) -> Float {
        let fraction = self == .depth
            ? acos(WindowDepthResponse.halfEffectInput(curve: shape)) / (.pi / 2)
            : WindowResponsePower.halfEffectInput(curve: shape)
        return deadZone + (handleEndAngle - deadZone) * fraction
    }

    func handleRange(deadZone: Float) -> ClosedRange<Float> {
        handleAngle(for: shape.range.lowerBound, deadZone: deadZone)...handleAngle(for: shape.range.upperBound, deadZone: deadZone)
    }

    func shape(for angle: Float, deadZone: Float) -> Double {
        let range = handleRange(deadZone: deadZone)
        let fraction = (min(max(angle, range.lowerBound), range.upperBound) - deadZone) / (handleEndAngle - deadZone)
        let value = self == .depth
            ? WindowDepthResponse.curve(halfEffectInput: cos(fraction * .pi / 2))
            : WindowResponsePower.curve(halfEffectInput: fraction)
        return Double(min(max(value, shape.range.lowerBound), shape.range.upperBound))
    }

    private var handleEndAngle: Float { self == .depth ? 90 : endAngle }
}

private struct WindowResponseEditor: View {
    let response: WindowResponse
    @AppStorage private var shape: Double
    @AppStorage private var strength: Double
    @AppStorage(ImmersiveEdgeSetting.deadZone.defaultsKey)
    private var deadZone = Double(ImmersiveEdgeSetting.deadZone.defaultValue)

    init(response: WindowResponse) {
        self.response = response
        _shape = AppStorage(wrappedValue: Double(response.shape.defaultValue), response.shape.defaultsKey)
        _strength = AppStorage(wrappedValue: Double(response.strength.defaultValue), response.strength.defaultsKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(response.shape.title)
            Text(response.effectLabel)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            GeometryReader { geometry in
                plot(in: geometry.size)
            }
            .frame(height: 128)
            Text("Head angle from center")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 4)
    }

    private func plot(in size: CGSize) -> some View {
        let frame = CGRect(x: 37, y: 13, width: max(size.width - 53, 1), height: size.height - 35)
        let settings = response.preview(strength: Float(strength), shape: Float(shape), deadZone: Float(deadZone))
        let angle = response.handleAngle(for: Float(shape), deadZone: Float(deadZone))
        func moveHandle(to angle: Float) {
            shape = response.shape(for: angle, deadZone: Float(deadZone))
        }
        let range = response.effectRange
        let levels = [range.upperBound, (range.lowerBound + range.upperBound) / 2, range.lowerBound]

        func x(_ angle: Float) -> CGFloat { frame.minX + frame.width * CGFloat(angle / response.endAngle) }
        func y(_ factor: Float) -> CGFloat {
            frame.maxY - frame.height * CGFloat((factor - range.lowerBound) / (range.upperBound - range.lowerBound))
        }
        func point(_ angle: Float) -> CGPoint {
            CGPoint(x: x(angle), y: y(response.factor(at: angle, settings: settings)))
        }

        return ZStack(alignment: .topLeading) {
            Path(CGRect(x: frame.minX, y: frame.minY, width: x(Float(deadZone)) - frame.minX, height: frame.height))
                .fill(Color.accentColor.opacity(0.14))
            Path { path in
                for level in levels {
                    path.move(to: CGPoint(x: frame.minX, y: y(level)))
                    path.addLine(to: CGPoint(x: frame.maxX, y: y(level)))
                }
            }
            .stroke(.secondary.opacity(0.35), lineWidth: 1)

            Path { path in
                path.move(to: point(0))
                path.addLine(to: point(settings.deadZone))
                for degrees in stride(from: floor(settings.deadZone) + 1, through: response.endAngle, by: 1) {
                    path.addLine(to: point(degrees))
                }
            }
            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

            ForEach(levels, id: \.self) { level in
                tick("\(Int((level * 100).rounded()))%")
                    .frame(width: 33, alignment: .trailing)
                    .position(x: 16.5, y: y(level))
            }
            ForEach(response == .depth ? [Float(0), 90, 180] : [0, response.endAngle], id: \.self) { angle in
                tick("\(Int(angle))°")
                    .position(x: x(angle), y: frame.maxY + 13)
            }
            let limits = response.handleRange(deadZone: settings.deadZone)
            let travel = x(limits.upperBound) - x(limits.lowerBound)
            // Keep native indirect input and accessibility, with the chart drawing the
            // adjustable point in place of the slider's visual track.
            Slider(value: Binding(get: { angle }, set: moveHandle), in: limits) {
                Text(response.shape.title)
            }
            .labelsHidden()
            .tint(.clear)
            .opacity(0.02)
            .frame(width: travel + 32, height: 44)
            .contentShape(CurveHandleHitArea(centerX: x(angle) - x(limits.lowerBound) + 16))
            .accessibilityValue(Text("Half effect at \(angle, specifier: "%.1f") degrees"))
            .accessibilityIdentifier(response.shape.defaultsKey)
            .pressedInUITests(as: "Earlier \(response.shape.title)") { moveHandle(to: angle - 12) }
            .position(x: x(limits.lowerBound) + travel / 2, y: point(angle).y)

            Circle()
                .fill(Color.accentColor)
                .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                .frame(width: 15, height: 15)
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
