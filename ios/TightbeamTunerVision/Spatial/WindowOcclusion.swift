import CoreGraphics
import Foundation
import simd

/// A window's flat panel in 3D: its center, its own right and up directions, and its half size in
/// meters. All quads and the eye in one computation share one coordinate space.
struct WindowQuad: Equatable, Sendable {
    var center: SIMD3<Float>
    /// Unit vector along the panel's width, toward its right as it faces you.
    var right: SIMD3<Float>
    /// Unit vector along the panel's height.
    var up: SIMD3<Float>
    var halfWidth: Float
    var halfHeight: Float

    /// The side the panel's content faces.
    var normal: SIMD3<Float> { simd_cross(right, up) }

    init(center: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float>, halfWidth: Float, halfHeight: Float) {
        self.center = center
        self.right = simd_normalize(right)
        self.up = simd_normalize(up)
        self.halfWidth = halfWidth
        self.halfHeight = halfHeight
    }

    /// A panel at `position` turned by `orientation`, `size` points across, as it is drawn.
    init(position: SIMD3<Float>, orientation: simd_quatf, size: CGSize) {
        self.init(
            center: position,
            right: orientation.act(SIMD3(1, 0, 0)),
            up: orientation.act(SIMD3(0, 1, 0)),
            halfWidth: Float(size.width) / WindowOcclusion.pointsPerMeter / 2,
            halfHeight: Float(size.height) / WindowOcclusion.pointsPerMeter / 2
        )
    }

    var corners: [SIMD3<Float>] {
        let x = right * halfWidth, y = up * halfHeight
        return [center - x - y, center + x - y, center + x + y, center - x + y]
    }

    /// A point of the panel's plane in the panel's own coordinates, in meters from its center.
    func planeCoordinates(of point: SIMD3<Float>) -> SIMD2<Float> {
        let offset = point - center
        return SIMD2(simd_dot(offset, right), simd_dot(offset, up))
    }

    /// The panel's own rectangle, in its plane coordinates.
    var rectangle: [SIMD2<Float>] {
        [SIMD2(-halfWidth, -halfHeight), SIMD2(halfWidth, -halfHeight),
         SIMD2(halfWidth, halfHeight), SIMD2(-halfWidth, halfHeight)]
    }

    /// The panel turned by `angle` radians around the vertical line through `pivot`, to the
    /// right as seen from above looking down -Z (clockwise from above), as a window peeks.
    func turned(by angle: Float, around pivot: SIMD3<Float>) -> WindowQuad {
        let rotation = simd_quatf(angle: -angle, axis: SIMD3(0, 1, 0))
        var turned = self
        turned.center = pivot + rotation.act(center - pivot)
        turned.right = rotation.act(right)
        turned.up = rotation.act(up)
        return turned
    }
}

/// What the eye cannot see of one window because another is in the way, worked out in true 3D:
/// rays from the eye through the real panels, with no flattening into angles.
enum WindowOcclusion {
    /// How many points of window content one meter of panel holds.
    nonisolated static let pointsPerMeter: Float = 1360
    /// Width of the edge of a window that peeking keeps in sight: Scottland's peek strip.
    nonisolated static let peekStripPoints: Float = 24

    /// The part of `occludee`'s plane the eye cannot see because `occluder` is in the way: the
    /// central projection from `eye` onto `occludee`'s plane of the part of `occluder` between the
    /// eye and that plane. A convex polygon in `occludee`'s plane coordinates, empty when nothing
    /// of `occluder` is between them.
    static func shadow(of occluder: WindowQuad, on occludee: WindowQuad, from eye: SIMD3<Float>) -> [SIMD2<Float>] {
        let normal = occludee.normal
        let eyeToPlane = simd_dot(occludee.center - eye, normal)
        // The eye in the occludee's plane sees it edge on: there is nothing of it to hide.
        guard abs(eyeToPlane) > 1e-7 else { return [] }
        // How far along the way from the eye to the plane each point is: 0 at the eye, 1 on the plane.
        func depth(_ point: SIMD3<Float>) -> Float { simd_dot(point - eye, normal) / eyeToPlane }

        // Keep the part of the occluder strictly between the eye and the plane.
        var polygon = occluder.corners
        polygon = clip(polygon, keeping: { depth($0) - 1e-5 }, lerp: lerp)
        polygon = clip(polygon, keeping: { 1 - depth($0) }, lerp: lerp)
        guard polygon.count >= 3 else { return [] }
        return polygon.map { point in
            occludee.planeCoordinates(of: eye + (point - eye) / depth(point))
        }
    }

    /// How much of `occludee`'s own rectangle (square meters) `occluder` hides from `eye`.
    static func hiddenArea(of occludee: WindowQuad, by occluder: WindowQuad, from eye: SIMD3<Float>) -> Float {
        let shadow = shadow(of: occluder, on: occludee, from: eye)
        guard shadow.count >= 3 else { return 0 }
        return area(clip(shadow, to: occludee.rectangle))
    }

    /// Whether `occluder` hides any of `occludee` from `eye`.
    static func covers(_ occluder: WindowQuad, _ occludee: WindowQuad, from eye: SIMD3<Float>) -> Bool {
        hiddenArea(of: occludee, by: occluder, from: eye) > areaEpsilon
    }

    /// Whether the edge strip of `window` on `side` (+1 right, -1 left, as the window faces the
    /// eye) can be seen past every one of `occluders`. Each shadow is convex, so the strip is clear
    /// of all of them together exactly when it is clear of each.
    static func isPeekStripClear(
        of window: WindowQuad, side: Float, past occluders: [WindowQuad], from eye: SIMD3<Float>
    ) -> Bool {
        let strip = min(peekStripPoints / pointsPerMeter, 2 * window.halfWidth)
        let inner = side > 0 ? window.halfWidth - strip : -window.halfWidth
        let outer = inner + strip
        let rectangle = [SIMD2(inner, -window.halfHeight), SIMD2(outer, -window.halfHeight),
                         SIMD2(outer, window.halfHeight), SIMD2(inner, window.halfHeight)]
        for occluder in occluders {
            let shadow = shadow(of: occluder, on: window, from: eye)
            if shadow.count >= 3, area(clip(shadow, to: rectangle)) > areaEpsilon { return false }
        }
        return true
    }

    /// Whether some edge strip of `window` can be seen past `occluders`: it is not all but hidden.
    static func isPeeking(_ window: WindowQuad, past occluders: [WindowQuad], from eye: SIMD3<Float>) -> Bool {
        isPeekStripClear(of: window, side: 1, past: occluders, from: eye)
            || isPeekStripClear(of: window, side: -1, past: occluders, from: eye)
    }

    /// The smallest turn (radians, `direction` +1 right or -1 left) around the vertical line
    /// through `eye` after which `holds` is true, or nil if no turn short of half a circle does.
    /// Steps out until it holds, in steps finer than any window is wide, then halves the last step
    /// down to float precision.
    static func smallestTurn(direction: Float, _ holds: (Float) -> Bool) -> Float? {
        if holds(0) { return 0 }
        var cleared: Float?
        var blocked: Float = 0
        var step: Float = 0.005
        while blocked < .pi {
            let next = min(blocked + step, .pi)
            if holds(direction * next) { cleared = next; break }
            blocked = next
            step = min(step * 2, 0.04)
        }
        guard var high = cleared else { return nil }
        var low = blocked
        while high - low > max(high, 1) * Float.ulpOfOne * 4 {
            let middle = (low + high) / 2
            if middle <= low || middle >= high { break }
            if holds(direction * middle) { high = middle } else { low = middle }
        }
        return direction * high
    }

    // MARK: - Polygons

    /// Areas below this, in square meters, are rounding noise: a millionth of a square millimeter.
    private static let areaEpsilon: Float = 1e-12

    private static func lerp(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }
    private static func lerp(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ t: Float) -> SIMD2<Float> { a + (b - a) * t }

    /// Clips a convex polygon to the half-space where `keeping` is not negative.
    static func clip<Point>(
        _ polygon: [Point], keeping value: (Point) -> Float, lerp: (Point, Point, Float) -> Point
    ) -> [Point] {
        guard !polygon.isEmpty else { return [] }
        var result: [Point] = []
        for index in polygon.indices {
            let current = polygon[index]
            let next = polygon[(index + 1) % polygon.count]
            let a = value(current), b = value(next)
            if a >= 0 { result.append(current) }
            if (a >= 0) != (b >= 0) {
                result.append(lerp(current, next, a / (a - b)))
            }
        }
        return result
    }

    /// Clips a convex polygon to a convex counterclockwise `region`.
    static func clip(_ polygon: [SIMD2<Float>], to region: [SIMD2<Float>]) -> [SIMD2<Float>] {
        var result = polygon
        for index in region.indices where result.count >= 3 {
            let a = region[index], b = region[(index + 1) % region.count]
            let edge = b - a
            result = clip(result, keeping: { point in
                let offset = point - a
                return edge.x * offset.y - edge.y * offset.x
            }, lerp: lerp)
        }
        return result.count >= 3 ? result : []
    }

    static func area(_ polygon: [SIMD2<Float>]) -> Float {
        guard polygon.count >= 3 else { return 0 }
        var twice: Float = 0
        for index in polygon.indices {
            let a = polygon[index], b = polygon[(index + 1) % polygon.count]
            twice += a.x * b.y - a.y * b.x
        }
        return abs(twice) / 2
    }
}
