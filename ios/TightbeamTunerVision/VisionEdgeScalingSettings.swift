import SwiftUI
import UIKit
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
            CurveHandleControl(angle: angle, limits: limits, label: response.shape.title,
                               identifier: response.shape.defaultsKey, move: moveHandle)
                .frame(width: travel + 44, height: 44)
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

/// Draw the handle with the chart and give it the system's continuous tracking and adjustable action.
private struct CurveHandleControl: UIViewRepresentable {
    let angle: Float
    let limits: ClosedRange<Float>
    let label: String
    let identifier: String
    let move: (Float) -> Void

    func makeUIView(context: Context) -> HandleSlider {
        let slider = HandleSlider()
        let clearThumb = UIGraphicsImageRenderer(size: CGSize(width: 15, height: 15)).image { _ in }
        slider.setThumbImage(clearThumb, for: .normal)
        slider.minimumTrackTintColor = .clear
        slider.maximumTrackTintColor = .clear
        slider.addTarget(context.coordinator, action: #selector(Coordinator.move(_:)), for: .valueChanged)
        return slider
    }

    func updateUIView(_ slider: HandleSlider, context: Context) {
        context.coordinator.action = move
        slider.minimumValue = limits.lowerBound
        slider.maximumValue = limits.upperBound
        if !slider.isTracking { slider.value = angle }
        slider.accessibilityIdentifier = identifier
        slider.accessibilityLabel = label
        slider.accessibilityValue = String(format: "Half effect at %.1f degrees", angle)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator: NSObject {
        var action: ((Float) -> Void)?
        @objc func move(_ slider: UISlider) { action?(slider.value) }
    }

    final class HandleSlider: UISlider {
        override func trackRect(forBounds bounds: CGRect) -> CGRect {
            CGRect(x: bounds.minX + 22, y: bounds.midY - 1, width: max(bounds.width - 44, 1), height: 2)
        }

        override func thumbRect(forBounds bounds: CGRect, trackRect rect: CGRect, value: Float) -> CGRect {
            let fraction = CGFloat((value - minimumValue) / (maximumValue - minimumValue))
            return CGRect(x: rect.minX + rect.width * fraction - 7.5, y: bounds.midY - 7.5, width: 15, height: 15)
        }

        private var handleBounds: CGRect {
            thumbRect(forBounds: bounds, trackRect: trackRect(forBounds: bounds), value: value).insetBy(dx: -14.5, dy: -14.5)
        }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            handleBounds.contains(point)
        }

        override var accessibilityFrame: CGRect {
            get { UIAccessibility.convertToScreenCoordinates(handleBounds, in: self) }
            set { super.accessibilityFrame = newValue }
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
