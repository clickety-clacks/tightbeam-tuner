import Foundation

/// How far out from straight ahead what is laid out against the edge of view may sit: up, down and to
/// either side, in radians. Set in Settings, remembered, and read every frame, so a change shows at
/// once.
struct ViewSafeArea: Equatable, Sendable {
    var top: Float
    var bottom: Float
    var sides: Float

    /// One slider in Settings. In degrees, as they are saved.
    enum Edge: String, CaseIterable, Identifiable, Sendable {
        case top, bottom, sides

        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var defaultsKey: String { "safeArea.\(rawValue)" }
        var defaultAngle: Double { self == .sides ? 30 : 18 }
        var range: ClosedRange<Double> { self == .sides ? 15...45 : 8...30 }

        fileprivate func angle(in defaults: UserDefaults) -> Float {
            Float(defaults.object(forKey: defaultsKey) == nil ? defaultAngle : defaults.double(forKey: defaultsKey))
        }
    }

    static let standard = ViewSafeArea(
        top: Float(Edge.top.defaultAngle), bottom: Float(Edge.bottom.defaultAngle), sides: Float(Edge.sides.defaultAngle)
    )

    /// In degrees.
    init(top: Float, bottom: Float, sides: Float) {
        (self.top, self.bottom, self.sides) = (top * .pi / 180, bottom * .pi / 180, sides * .pi / 180)
    }

    /// As set in Settings.
    init(in defaults: UserDefaults = .standard) {
        self.init(top: Edge.top.angle(in: defaults), bottom: Edge.bottom.angle(in: defaults), sides: Edge.sides.angle(in: defaults))
    }
}

/// The head-relative boundary that starts showing an off-screen indicator. Angles are saved in
/// degrees and converted for the layout on each frame, independently of its safe-area edge.
enum IndicatorAppearanceAxis: String, CaseIterable, Identifiable, Sendable {
    case horizontal, vertical

    var id: String { rawValue }
    var title: String { "\(rawValue.capitalized) threshold" }
    var defaultsKey: String { "indicatorAppearance.\(rawValue)" }
    var defaultAngle: Double { self == .horizontal ? 45 : 30 }
    var range: ClosedRange<Double> { self == .horizontal ? 15...90 : 8...60 }

    func angle(in defaults: UserDefaults) -> Double {
        defaults.object(forKey: defaultsKey) == nil ? defaultAngle : defaults.double(forKey: defaultsKey)
    }

    static let standardHalfAngles = radians(horizontal: horizontal.defaultAngle, vertical: vertical.defaultAngle)

    static func halfAngles(in defaults: UserDefaults = .standard) -> SIMD2<Float> {
        radians(horizontal: horizontal.angle(in: defaults), vertical: vertical.angle(in: defaults))
    }

    private static func radians(horizontal: Double, vertical: Double) -> SIMD2<Float> {
        SIMD2(Float(horizontal), Float(vertical)) * (.pi / 180)
    }
}
