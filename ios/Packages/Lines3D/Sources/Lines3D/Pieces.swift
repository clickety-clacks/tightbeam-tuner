import simd

/// An unbroken run of points, joined by straight pieces.
struct Run {
    var points: [SIMD3<Float>]
    /// The last point joins back to the first.
    var closed: Bool
}

enum Tuning {
    /// How far the straight pieces may stray from the true curve, in meters.
    static let flatness: Float = 0.00002
    /// Short canvases keep the depth close to the stroke even when viewed end-on.
    static let maxPieceLength: Float = 0.01
    /// How far glow reaches from the center line, in half thicknesses.
    static let glowReach: Float = 5
    /// Extra canvas around the line for its antialiased edge, in radians of view.
    static let canvasMargin: Float = 0.004
    /// Coverage at or above which a pixel is drawn solid and writes depth.
    static let solidCoverage: Float = 0.999
    /// In angle mode the line is kept from being culled as if seen from this far, in meters.
    static let angleBoundsDistance: Float = 10
}

extension LineCurve {
    /// The curve as runs of points close enough together to look smooth.
    func runs() -> [Run] {
        var runs: [Run]
        switch self {
        case .segments(let points, let closed):
            runs = [Run(points: points, closed: closed)]

        case .arc(let center, let axis, let start, let angle):
            let n = simd_normalize(axis)
            let arm = start - center
            let along = n * simd_dot(n, arm)
            let out = arm - along
            let radius = simd_length(out)
            guard radius.isFinite, radius > 0, angle.isFinite, angle != 0 else { return [] }
            let full = abs(angle) >= 2 * .pi - 1e-5
            let sweep = full ? (angle < 0 ? -2 * Float.pi : 2 * .pi) : angle
            // A chord that turns by `step` strays radius * (1 - cos(step / 2)) from the circle.
            let step = 4 * asin(min(sqrt(Tuning.flatness / (2 * radius)), sin(.pi / 16)))
            let count = max(1, Int((abs(sweep) / step).rounded(.up)))
            var points: [SIMD3<Float>] = []
            for i in 0..<(full ? count : count + 1) {
                let a = sweep * Float(i) / Float(count)
                points.append(center + along + simd_act(simd_quatf(angle: a, axis: n), out))
            }
            runs = [Run(points: points, closed: full)]

        case .bezier(let spans):
            runs = cubicRuns(spans)
        case .smooth(let through, let closed):
            runs = cubicRuns(smoothSpans(through: through, closed: closed))
        }
        // Repeated points would make pieces with no direction.
        return runs.compactMap { run in
            var points: [SIMD3<Float>] = []
            for p in run.points where points.last != p { points.append(p) }
            var closed = run.closed
            if closed, points.count > 1, points.first == points.last { points.removeLast() }
            if points.count < 3 { closed = false }
            guard points.count >= 2 else { return nil }
            var subdivided: [SIMD3<Float>] = []
            let count = points.count
            for i in 0..<(closed ? count : count - 1) {
                let start = points[i]
                let delta = points[(i + 1) % count] - start
                let steps = (simd_length(delta) / Tuning.maxPieceLength).rounded(.up)
                subdivided.append(start)
                if let steps = Int(exactly: steps), steps > 1 {
                    for j in 1..<steps {
                        subdivided.append(start + delta * (Float(j) / Float(steps)))
                    }
                }
            }
            if !closed { subdivided.append(points[count - 1]) }
            return Run(points: subdivided, closed: closed)
        }
    }

    private func cubicRuns(_ spans: [CubicBezier]) -> [Run] {
        var runs: [Run] = []
        var current: [SIMD3<Float>] = []
        for span in spans {
            if let last = current.last, last != span.p0 {
                runs.append(Run(points: current, closed: false))
                current = []
            }
            if current.isEmpty { current.append(span.p0) }
            flatten(span, depth: 0, into: &current)
        }
        if !current.isEmpty { runs.append(Run(points: current, closed: false)) }
        for i in runs.indices where runs[i].points.count > 3 && runs[i].points.first == runs[i].points.last {
            runs[i].closed = true
        }
        return runs
    }

    /// Appends points along the span after its start, splitting until each piece is flat.
    private func flatten(_ c: CubicBezier, depth: Int, into points: inout [SIMD3<Float>]) {
        // A cubic strays from its chord by at most a quarter of the larger of these.
        let chord = c.p1 - c.p0
        let a = (c.c1 - c.p0) * 3 - chord
        let b = (c.c2 - c.p1) * 3 + chord
        let limit = 4 * Tuning.flatness
        guard depth < 16, max(simd_length_squared(a), simd_length_squared(b)) > limit * limit else {
            points.append(c.p1)
            return
        }
        let ab = (c.p0 + c.c1) / 2, bc = (c.c1 + c.c2) / 2, cd = (c.c2 + c.p1) / 2
        let abc = (ab + bc) / 2, bcd = (bc + cd) / 2
        let middle = (abc + bcd) / 2
        flatten(CubicBezier(c.p0, ab, abc, middle), depth: depth + 1, into: &points)
        flatten(CubicBezier(middle, bcd, cd, c.p1), depth: depth + 1, into: &points)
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
    func at(_ i: Int) -> SIMD3<Float> {
        if closed { return pts[((i % n) + n) % n] }
        if i < 0 { return pts[0] * 2 - pts[1] }
        if i >= n { return pts[n - 1] * 2 - pts[n - 2] }
        return pts[i]
    }
    var spans: [CubicBezier] = []
    for i in 0..<(closed ? n : n - 1) {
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
