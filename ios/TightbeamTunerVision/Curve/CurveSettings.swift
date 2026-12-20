import Lines3D
import SwiftUI

/// Whether the curve in the Immersive Space is shown, how it is drawn and its shape, kept across
/// launches.
enum CurveSettings {
    static let shownKey = "immersiveCurve.shown"
    static let shapeKey = "immersiveCurve.shape.v1"
    static let thicknessKey = "immersiveCurve.thickness"
    static let glowKey = "immersiveCurve.glow"
    static let softnessKey = "immersiveCurve.softness"

    /// In meters.
    static let defaultThickness = 0.005
    static let defaultGlow = 0.4
    static let defaultSoftness = 0.2

    static let defaultShape = [
        Tangent(middle: [-0.2, -0.02, 0], reach: [0.02, 0.07, 0.04]),
        Tangent(middle: [0, 0.03, 0], reach: [0.07, -0.05, -0.05]),
        Tangent(middle: [0.2, -0.02, 0], reach: [0.03, 0.07, 0.04]),
    ]

    static var isShown: Bool {
        UserDefaults.standard.object(forKey: shownKey) == nil || UserDefaults.standard.bool(forKey: shownKey)
    }

    static var style: LineStyle {
        func value(_ key: String, _ standard: Double) -> Float {
            Float(UserDefaults.standard.object(forKey: key) == nil ? standard : UserDefaults.standard.double(forKey: key))
        }
        return LineStyle(
            color: [1, 0.95, 0.85],
            thickness: .meters(value(thicknessKey, defaultThickness)),
            softness: value(softnessKey, defaultSoftness),
            glow: value(glowKey, defaultGlow)
        )
    }

    /// Each tangent as its two points' coordinates.
    static var shape: [Tangent] {
        get {
            guard let stored = UserDefaults.standard.array(forKey: shapeKey) as? [[Double]],
                  stored.allSatisfy({ $0.count == 6 }) else { return defaultShape }
            return stored.map { v in
                let v = v.map(Float.init)
                return Tangent(a: [v[0], v[1], v[2]], b: [v[3], v[4], v[5]])
            }
        }
        set {
            UserDefaults.standard.set(
                newValue.map { [$0.a.x, $0.a.y, $0.a.z, $0.b.x, $0.b.y, $0.b.z].map(Double.init) }, forKey: shapeKey
            )
        }
    }
}

/// How the curve in the Immersive Space is drawn.
struct CurveSettingsSection: View {
    @AppStorage(CurveSettings.thicknessKey) private var thickness = CurveSettings.defaultThickness
    @AppStorage(CurveSettings.glowKey) private var glow = CurveSettings.defaultGlow
    @AppStorage(CurveSettings.softnessKey) private var softness = CurveSettings.defaultSoftness

    var body: some View {
        Section("Immersive curve") {
            slider("Thickness", $thickness, in: 0.001...0.02)
            slider("Glow", $glow, in: 0...1)
            slider("Softness", $softness, in: 0...1)
        }
    }

    private func slider(_ title: String, _ value: Binding<Double>, in range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            Slider(value: value, in: range) { Text(title) }
        }
    }
}
