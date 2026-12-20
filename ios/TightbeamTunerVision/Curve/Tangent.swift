import Lines3D
import simd

/// A tangent line between two points in space. The curve passes through its middle, along its
/// direction. `a` is the Bezier control on the way in, `b` the one on the way out.
struct Tangent: Equatable {
    var a, b: SIMD3<Float>

    var middle: SIMD3<Float> { (a + b) / 2 }

    init(a: SIMD3<Float>, b: SIMD3<Float>) {
        (self.a, self.b) = (a, b)
    }

    init(middle: SIMD3<Float>, reach: SIMD3<Float>) {
        self.init(a: middle - reach, b: middle + reach)
    }
}

extension [Tangent] {
    /// One span between each tangent and the next.
    var spans: [CubicBezier] {
        zip(self, dropFirst()).map { CubicBezier($0.middle, $0.b, $1.a, $1.middle) }
    }

    /// Adds a tangent on the curve, halfway along its longest span, and returns its index.
    mutating func addTangent() -> Int {
        let spans = spans
        guard let longest = spans.indices.max(by: { spans[$0].roughLength < spans[$1].roughLength }) else {
            append(last.map { Tangent(middle: $0.middle + [0.2, 0, 0], reach: $0.b - $0.middle) }
                ?? Tangent(middle: .zero, reach: [0.08, 0, 0]))
            return count - 1
        }
        let s = spans[longest]
        // The point halfway along a cubic Bezier, and the control arm that splitting it there gives.
        let middle = (s.p0 + 3 * s.c1 + 3 * s.c2 + s.p1) / 8
        let reach = (s.p1 + s.c2 - s.c1 - s.p0) / 8
        insert(Tangent(middle: middle, reach: reach), at: longest + 1)
        return longest + 1
    }
}

private extension CubicBezier {
    var roughLength: Float {
        simd_distance(p0, c1) + simd_distance(c1, c2) + simd_distance(c2, p1)
    }
}
