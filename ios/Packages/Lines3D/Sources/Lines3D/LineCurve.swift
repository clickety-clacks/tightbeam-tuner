import simd

/// One cubic Bezier span. `c1` and `c2` are the control points next to `p0` and `p1`.
public struct CubicBezier: Sendable, Equatable {
    public var p0, c1, c2, p1: SIMD3<Float>
    public init(_ p0: SIMD3<Float>, _ c1: SIMD3<Float>, _ c2: SIMD3<Float>, _ p1: SIMD3<Float>) {
        (self.p0, self.c1, self.c2, self.p1) = (p0, c1, c2, p1)
    }
}

/// The path a line follows, in the line entity's own space, in meters.
public enum LineCurve: Sendable, Equatable {
    /// Straight segments joined at the given points.
    case segments([SIMD3<Float>], closed: Bool = false)
    /// Part of a circle: from `start`, turning by `angle` radians around `axis` through `center`.
    case arc(center: SIMD3<Float>, axis: SIMD3<Float>, start: SIMD3<Float>, angle: Float)
    /// Cubic Bezier spans, drawn end to end.
    case bezier([CubicBezier])
    /// A smooth path that passes through every point.
    case smooth(through: [SIMD3<Float>], closed: Bool = false)

    /// A full circle.
    public static func circle(center: SIMD3<Float>, axis: SIMD3<Float>, radius: Float) -> LineCurve {
        let n = simd_normalize(axis)
        let side: SIMD3<Float> = abs(n.y) < 0.9 ? [0, 1, 0] : [1, 0, 0]
        return .arc(center: center, axis: n,
                    start: center + simd_normalize(simd_cross(n, side)) * radius, angle: 2 * .pi)
    }
}
