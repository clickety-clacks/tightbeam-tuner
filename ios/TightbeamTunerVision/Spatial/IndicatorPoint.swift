import SwiftUI
import simd

/// A rectangle with rounded corners around the origin.
struct RoundedBox: Equatable, Sendable {
    var half: SIMD2<Float>
    var radius: Float

    /// How far it is to the edge from `start`, inside, going in `direction` (of length 1).
    func exit(from start: SIMD2<Float>, toward direction: SIMD2<Float>) -> Float {
        let ahead = simd_abs(direction)
        // As if `direction` led right and up: the box is the same all round.
        let from = SIMD2(direction.x < 0 ? -start.x : start.x, direction.y < 0 ? -start.y : start.y)
        let sides = SIMD2(
            ahead.x > 1e-6 ? (half.x - from.x) / ahead.x : .infinity,
            ahead.y > 1e-6 ? (half.y - from.y) / ahead.y : .infinity
        )
        let straight = min(sides.x, sides.y)
        let corner = half - radius, end = from + ahead * straight
        guard end.x > corner.x, end.y > corner.y else { return straight }
        // Out through a rounded corner, a circle round `corner`.
        let offset = from - corner, along = simd_dot(offset, ahead)
        return -along + max(along * along + radius * radius - simd_length_squared(offset), 0).squareRoot()
    }
}

/// The triangular point of an off-screen indicator. It grows out of the indicator's body toward the
/// window, at any angle, while the body stays upright. Everything is in points from the body's
/// center, with +Y down.
struct IndicatorPoint: Equatable, Sendable {
    /// How far the tip reaches out of the body.
    static let length: CGFloat = 22
    /// The point turns about the body's round end while it points this near to level, in radians,
    /// and moves along the body's top or bottom edge while it is steeper.
    private static let levelReach: Float = 45 * .pi / 180

    /// Center and radius of the circle in the body that the point's sides run from.
    let root: SIMD2<Float>
    let radius: Float
    let tip: SIMD2<Float>

    /// `direction` is the way to the window as seen, +X right and +Y up.
    init(toward direction: SIMD2<Float>, body: RoundedBox, length: Float = Float(Self.length)) {
        let way = SIMD2(direction.x, -direction.y)
        // The largest circles in the body have their centers within this of its own.
        let circle = min(body.half.x, body.half.y)
        let free = body.half - circle
        root = free * simd_clamp(way / cos(Self.levelReach), SIMD2(repeating: -1), SIMD2(repeating: 1))
        // A little inside the body, so the sides cut its edge rather than graze it.
        radius = circle * 0.96
        tip = root + way * (body.exit(from: root, toward: way) + length)
    }

    /// A direction in words, +X right and +Y up: the nearest of up, down, left, right and between.
    static func name(of direction: SIMD2<Float>) -> String {
        let steep: Float = sin(22.5 * .pi / 180)
        let height = abs(direction.y) > steep ? (direction.y > 0 ? "up" : "down") : nil
        let side = abs(direction.x) > steep ? (direction.x > 0 ? "right" : "left") : nil
        return [height, side].compactMap { $0 }.joined(separator: " and ")
    }

    /// The triangle from the tip to where its sides touch the circle round `root`.
    private var triangle: Path {
        let out = tip - root, distance = max(simd_length(out), radius)
        let middle = atan2(out.y, out.x), spread = acos(radius / distance)
        func corner(_ angle: Float) -> CGPoint {
            CGPoint(x: CGFloat(root.x + radius * cos(angle)), y: CGFloat(root.y + radius * sin(angle)))
        }
        var path = Path()
        path.move(to: CGPoint(x: CGFloat(tip.x), y: CGFloat(tip.y)))
        path.addLine(to: corner(middle + spread))
        path.addLine(to: CGPoint(x: CGFloat(root.x), y: CGFloat(root.y)))
        path.addLine(to: corner(middle - spread))
        path.closeSubpath()
        return path
    }

    /// The outline of `body`, drawn round `center`, with the point.
    func outline(with body: Path, around center: CGPoint) -> Path {
        body.union(triangle.offsetBy(dx: center.x, dy: center.y))
    }
}

/// The outline of an off-screen indicator, or of its window coming out of it: a body with room all
/// round for the point.
protocol PointedOutline: Shape {
    /// The way to the window as seen, +X right and +Y up.
    var direction: SIMD2<Float> { get }
    /// From the indicator at `0` to the window at `1`: the point has drawn in and the body fills the shape.
    var progress: CGFloat { get }
    /// The shape's points for each of the indicator's own.
    var scale: CGFloat { get }
}

extension PointedOutline {
    private var indicatorShare: CGFloat { 1 - min(max(progress, 0), 1) }
    /// How far the tip reaches out of the body, and the room round the body for it.
    var pointLength: CGFloat { IndicatorPoint.length * scale * indicatorShare }

    /// The outline of the body, which fills `body` and is like `box`, with its point.
    func pointed(_ path: Path, filling body: CGRect, like box: RoundedBox) -> Path {
        guard pointLength > 0.01 else { return path }
        return IndicatorPoint(toward: direction, body: box, length: Float(pointLength))
            .outline(with: path, around: CGPoint(x: body.midX, y: body.midY))
    }
}
