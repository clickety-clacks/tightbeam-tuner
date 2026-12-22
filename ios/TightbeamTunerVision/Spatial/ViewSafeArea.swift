import Foundation

/// How far out from straight ahead what is laid out against the edge of view may sit: up, down, left
/// and right, in radians. Set in Settings or by dragging an indicator on that edge in Immersive,
/// remembered, and read every frame, so a change shows at once.
struct ViewSafeArea: Equatable, Sendable {
    var top: Float
    var bottom: Float
    var left: Float
    var right: Float

    /// One slider in Settings. In degrees, as they are saved.
    enum Edge: String, CaseIterable, Identifiable, Sendable {
        case top, bottom, left, right

        /// Where builds that set both sides together saved them. A side with no value of its own
        /// still reads it.
        static let legacySidesKey = "safeArea.sides"

        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var defaultsKey: String { "safeArea.\(rawValue)" }
        var isSide: Bool { self == .left || self == .right }
        var defaultAngle: Double { isSide ? 30 : 18 }
        var range: ClosedRange<Double> { isSide ? 15...45 : 8...30 }

        /// The saved angle in degrees: this edge's own, else for a side the one saved for both sides,
        /// else the default.
        func angle(in defaults: UserDefaults) -> Double {
            if defaults.object(forKey: defaultsKey) != nil { return defaults.double(forKey: defaultsKey) }
            if isSide, defaults.object(forKey: Self.legacySidesKey) != nil { return defaults.double(forKey: Self.legacySidesKey) }
            return defaultAngle
        }
    }

    static let standard = ViewSafeArea(
        top: Float(Edge.top.defaultAngle), bottom: Float(Edge.bottom.defaultAngle),
        left: Float(Edge.left.defaultAngle), right: Float(Edge.right.defaultAngle)
    )

    /// In degrees.
    init(top: Float, bottom: Float, left: Float, right: Float) {
        let radians = Float.pi / 180
        (self.top, self.bottom, self.left, self.right) = (top * radians, bottom * radians, left * radians, right * radians)
    }

    /// In degrees, with both sides the same.
    init(top: Float, bottom: Float, sides: Float) {
        self.init(top: top, bottom: bottom, left: sides, right: sides)
    }

    /// As set in Settings.
    init(in defaults: UserDefaults = .standard) {
        func angle(_ edge: Edge) -> Float { Float(edge.angle(in: defaults)) }
        self.init(top: angle(.top), bottom: angle(.bottom), left: angle(.left), right: angle(.right))
    }

    /// One edge, in radians.
    subscript(edge: Edge) -> Float {
        get {
            switch edge {
            case .top: top
            case .bottom: bottom
            case .left: left
            case .right: right
            }
        }
        set {
            switch edge {
            case .top: top = newValue
            case .bottom: bottom = newValue
            case .left: left = newValue
            case .right: right = newValue
            }
        }
    }

    /// The ends of the line along one edge, as (azimuth, elevation) in radians from straight ahead,
    /// azimuth positive to the right: across the whole width for top and bottom, the whole height for
    /// the sides.
    func guide(along edge: Edge) -> (SIMD2<Float>, SIMD2<Float>) {
        switch edge {
        case .top: (SIMD2(-left, top), SIMD2(right, top))
        case .bottom: (SIMD2(-left, -bottom), SIMD2(right, -bottom))
        case .left: (SIMD2(-left, -bottom), SIMD2(-left, top))
        case .right: (SIMD2(right, -bottom), SIMD2(right, top))
        }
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
