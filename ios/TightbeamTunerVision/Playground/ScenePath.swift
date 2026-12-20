import Lines3D
import simd

/// A line's points at even steps along it, for text that runs along the line.
struct ScenePath {
    private var points: [SIMD3<Float>] = []
    /// How far along the line each point is.
    private var distances: [Float] = []

    var length: Float { distances.last ?? 0 }

    init(_ curve: LineCurve) {
        for point in Self.points(of: curve) {
            if let last = points.last {
                let step = simd_distance(last, point)
                guard step > 1e-6 else { continue }
                distances.append(length + step)
            } else {
                distances.append(0)
            }
            points.append(point)
        }
    }

    /// The point `distance` along the line and the way the line goes there. Before the start and
    /// past the end it goes straight on.
    func at(_ distance: Float) -> (point: SIMD3<Float>, direction: SIMD3<Float>)? {
        guard points.count > 1 else { return nil }
        var low = 0, high = points.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if distances[middle] <= distance { low = middle } else { high = middle }
        }
        let span = distances[high] - distances[low]
        let along = (distance - distances[low]) / span
        let direction = (points[high] - points[low]) / span
        // Between two steps the direction turns evenly, so letters don't turn in jerks.
        let before = low > 0 ? simd_normalize(points[high] - points[low - 1]) : direction
        let after = high < points.count - 1 ? simd_normalize(points[high + 1] - points[low]) : direction
        let turned = simd_mix(before, after, SIMD3(repeating: min(max(along, 0), 1)))
        return (points[low] + (points[high] - points[low]) * along,
                simd_length(turned) > 1e-4 ? simd_normalize(turned) : direction)
    }

    private static func points(of curve: LineCurve) -> [SIMD3<Float>] {
        let steps = 48
        switch curve {
        case .segments(let points, let closed):
            return closed ? points + points.prefix(1) : points
        case .arc(let center, let axis, let start, let angle):
            let n = simd_normalize(axis)
            return (0...2 * steps).map { step in
                center + simd_quatf(angle: angle * Float(step) / Float(2 * steps), axis: n).act(start - center)
            }
        case .bezier(let spans):
            return spans.flatMap { span in
                (0...steps).map { step in
                    let t = Float(step) / Float(steps), u = 1 - t
                    let first = span.p0 * (u * u * u) + span.c1 * (3 * u * u * t)
                    return first + span.c2 * (3 * u * t * t) + span.p1 * (t * t * t)
                }
            }
        case .smooth(let through, let closed):
            guard through.count > 2 else { return through }
            // Centripetal Catmull-Rom, as a stand-in until the line library gives its own points.
            let count = through.count
            func point(_ i: Int) -> SIMD3<Float> {
                if closed { return through[(i + count) % count] }
                if i < 0 { return 2 * through[0] - through[1] }
                if i >= count { return 2 * through[count - 1] - through[count - 2] }
                return through[i]
            }
            return (0..<(closed ? count : count - 1)).flatMap { i in
                let p = (point(i - 1), point(i), point(i + 1), point(i + 2))
                let k1 = max(sqrt(simd_distance(p.0, p.1)), 1e-4)
                let k2 = k1 + max(sqrt(simd_distance(p.1, p.2)), 1e-4)
                let k3 = k2 + max(sqrt(simd_distance(p.2, p.3)), 1e-4)
                func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ ka: Float, _ kb: Float, _ k: Float) -> SIMD3<Float> {
                    a + (b - a) * ((k - ka) / (kb - ka))
                }
                return (0...steps).map { step in
                    let k = k1 + (k2 - k1) * Float(step) / Float(steps)
                    let a = (mix(p.0, p.1, 0, k1, k), mix(p.1, p.2, k1, k2, k), mix(p.2, p.3, k2, k3, k))
                    return mix(mix(a.0, a.1, 0, k2, k), mix(a.1, a.2, k1, k3, k), k1, k2, k)
                }
            }
        }
    }
}
