import simd

/// A curve measured by distance along it, for placing things on a line.
public struct LinePath: Sendable {
    /// Total length in meters.
    public let length: Float

    private let points: [SIMD3<Float>]
    /// Distance along the path at each point.
    private let distances: [Float]
    private let closed: Bool

    init(runs: [Run]) {
        var points: [SIMD3<Float>] = []
        var distances: [Float] = []
        var total: Float = 0
        for run in runs {
            for (i, p) in (run.closed ? run.points + [run.points[0]] : run.points).enumerated() {
                if i > 0, let last = points.last { total += simd_length(p - last) }
                points.append(p)
                distances.append(total)
            }
        }
        self.points = points
        self.distances = distances
        length = total
        closed = runs.count == 1 && runs[0].closed
    }

    /// The point `distance` meters along the path, and the unit direction of travel there,
    /// in the line's own space. Outside `0...length` an open path continues straight along
    /// its end direction, and a closed path goes around again.
    public func at(_ distance: Float) -> (position: SIMD3<Float>, direction: SIMD3<Float>) {
        guard points.count >= 2, length > 0 else { return (points.first ?? .zero, [1, 0, 0]) }
        var d = distance
        if closed {
            d = d.truncatingRemainder(dividingBy: length)
            if d < 0 { d += length }
        }
        // The rightmost start at or before d selects the new run at a discontinuity.
        // The last point itself is never selected, leaving a direction for extrapolation.
        var low = 0, high = points.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if distances[mid] <= d { low = mid } else { high = mid }
        }
        let direction = simd_normalize(points[low + 1] - points[low])
        return (points[low] + direction * (d - distances[low]), direction)
    }
}

extension LineCurve {
    /// The curve measured by distance, following exactly the path that is drawn.
    public func path() -> LinePath {
        LinePath(runs: runs())
    }
}
