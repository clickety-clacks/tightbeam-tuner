import simd

/// A run of points to be joined in order.
struct Polyline {
    var points: [SIMD3<Float>]
    var closed: Bool
}

extension LineCurve {
    /// The curve as cubic Bezier spans, or nil for curves that are not made of them.
    func cubicSpans() -> [CubicBezier]? {
        switch self {
        case .bezier(let spans):
            return spans
        case .smooth(let through, let closed):
            return smoothSpans(through: through, closed: closed)
        default:
            return nil
        }
    }

    /// Fixed-step sampling. Used by the first, simple renderer.
    func sampledPolylines() -> [Polyline] {
        switch self {
        case .segments(let points, let closed):
            return [Polyline(points: points, closed: closed && points.count > 2)]
        case .arc(let center, let axis, let start, let angle):
            let n = simd_normalize(axis)
            let steps = max(2, Int((abs(angle) / (2 * .pi) * 96).rounded(.up)))
            let arm = start - center
            var points: [SIMD3<Float>] = []
            points.reserveCapacity(steps + 1)
            for i in 0...steps {
                let a = angle * Float(i) / Float(steps)
                points.append(center + simd_act(simd_quatf(angle: a, axis: n), arm))
            }
            return [Polyline(points: points, closed: false)]
        case .bezier, .smooth:
            var lines: [Polyline] = []
            var current: [SIMD3<Float>] = []
            for span in cubicSpans() ?? [] {
                if let last = current.last, last != span.p0 {
                    lines.append(Polyline(points: current, closed: false))
                    current = []
                }
                let steps = 24
                for i in (current.isEmpty ? 0 : 1)...steps {
                    current.append(span.point(at: Float(i) / Float(steps)))
                }
            }
            if current.count > 1 { lines.append(Polyline(points: current, closed: false)) }
            return lines
        }
    }
}

extension CubicBezier {
    func point(at t: Float) -> SIMD3<Float> {
        let s = 1 - t
        let a = s * s * s
        let b = 3 * s * s * t
        let c = 3 * s * t * t
        let d = t * t * t
        return p0 * a + c1 * b + c2 * c + p1 * d
    }
}

/// Cubic spans through the points: a centripetal Catmull-Rom spline, which passes through
/// every point without loops or overshoot between unevenly spaced points.
func smoothSpans(through points: [SIMD3<Float>], closed: Bool) -> [CubicBezier] {
    var pts: [SIMD3<Float>] = []
    for p in points where pts.last != p { pts.append(p) }
    if closed, pts.count > 1, pts.first == pts.last { pts.removeLast() }
    let n = pts.count
    guard n >= 2 else { return [] }
    if n == 2 {
        let a = pts[0], b = pts[1]
        return [CubicBezier(a, a + (b - a) / 3, a + (b - a) * (2 / 3), b)]
    }
    let loop = closed && n > 2
    func at(_ i: Int) -> SIMD3<Float> {
        if loop { return pts[((i % n) + n) % n] }
        if i < 0 { return pts[0] * 2 - pts[1] }
        if i >= n { return pts[n - 1] * 2 - pts[n - 2] }
        return pts[i]
    }
    var spans: [CubicBezier] = []
    for i in 0..<(loop ? n : n - 1) {
        let q0 = at(i - 1), q1 = at(i), q2 = at(i + 1), q3 = at(i + 2)
        let d1 = max(simd_length(q1 - q0).squareRoot(), 1e-6)
        let d2 = max(simd_length(q2 - q1).squareRoot(), 1e-6)
        let d3 = max(simd_length(q3 - q2).squareRoot(), 1e-6)
        // Tangents of the non-uniform Catmull-Rom spline at q1 and q2, scaled to this span.
        let m1 = ((q1 - q0) / d1 - (q2 - q0) / (d1 + d2) + (q2 - q1) / d2) * d2
        let m2 = ((q2 - q1) / d2 - (q3 - q1) / (d2 + d3) + (q3 - q2) / d3) * d2
        spans.append(CubicBezier(q1, q1 + m1 / 3, q2 - m2 / 3, q2))
    }
    return spans
}
