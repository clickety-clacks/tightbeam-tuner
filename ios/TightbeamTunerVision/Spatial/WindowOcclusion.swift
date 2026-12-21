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

    /// A panel at `position` turned by `orientation`, `size` points across.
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

    func hitDistance(from eye: SIMD3<Float>, along direction: SIMD3<Float>) -> Float? {
        let distance = simd_dot(center - eye, normal) / simd_dot(direction, normal)
        guard distance.isFinite, distance > 0 else { return nil }
        let point = planeCoordinates(of: eye + direction * distance)
        return abs(point.x) <= halfWidth && abs(point.y) <= halfHeight ? distance : nil
    }

    /// The panel's own rectangle, in its plane coordinates.
    var rectangle: [SIMD2<Float>] {
        [SIMD2(-halfWidth, -halfHeight), SIMD2(halfWidth, -halfHeight),
         SIMD2(halfWidth, halfHeight), SIMD2(-halfWidth, halfHeight)]
    }

    /// The panel grown by `margin` meters on every side.
    func grown(by margin: Float) -> WindowQuad {
        var grown = self
        grown.halfWidth += margin
        grown.halfHeight += margin
        return grown
    }
}

/// The body of a window and its separate Settings tab strip, if present.
struct WindowFootprint: Sendable {
    var panel: WindowQuad
    var tabs: WindowQuad?

    var quads: [WindowQuad] { tabs.map { [panel, $0] } ?? [panel] }

    init(window: SpatialChatWindow, orientation: simd_quatf, scale: Float = 1) {
        let size = CGSize(width: window.size.width * CGFloat(scale), height: window.size.height * CGFloat(scale))
        panel = WindowQuad(position: window.localPosition, orientation: orientation, size: size)
        if window.hasSettingsTabs {
            let bounds = VisionSettingsTabStrip.spatialBounds(windowWidth: window.size.width)
            let center = (bounds.lower + bounds.upper) * (scale / 2)
            let half = (bounds.upper - bounds.lower) * (scale / 2)
            tabs = WindowQuad(
                center: panel.center + orientation.act(SIMD3(center, ChatWindowControlLayout.frontOffset * scale)),
                right: panel.right, up: panel.up, halfWidth: half.x, halfHeight: half.y
            )
        }
    }
}

/// A way around the eye for a window to move aside, as the eye sees it.
enum AsideWay: CaseIterable, Sendable {
    case right, left, up, down

    /// How much an angle this way counts against one toward the side the window is already on:
    /// `across` is the other side of what is in the way (Scottland's WK13: it counts double). Up
    /// and down are for when there is little room to either side.
    static let acrossWeight: Float = 2
    static let uprightWeight: Float = 4
}

/// How far a window is drawn from its own place to stay in sight: `angle` radians around the eye.
struct WindowPeek: Equatable, Sendable {
    var way: AsideWay
    var angle: Float
}

/// What the eye cannot see of one window because another is in the way, worked out in true 3D:
/// rays from the eye through the real panels, with no flattening into angles.
enum WindowOcclusion {
    /// How many points of window content one meter of panel holds.
    nonisolated static let pointsPerMeter: Float = 1360
    /// How wide a strip of a window's side edge peeking keeps in sight, as seen from the eye, so it
    /// looks the same near and far: wide enough to look at and pinch.
    static let peekStripAngle: Float = 2.5 * .pi / 180

    /// How much of `window` a peek shows, in square meters: as much as a strip of its side edge, or
    /// all of a window narrower than the strip.
    static func peekArea(of window: WindowQuad, from eye: SIMD3<Float>) -> Float {
        min(peekStripWidth(of: window, from: eye), 2 * window.halfWidth) * 2 * window.halfHeight
    }

    /// How many meters wide a peek strip is as far away as `window`.
    static func peekStripWidth(of window: WindowQuad, from eye: SIMD3<Float>) -> Float {
        2 * tan(peekStripAngle / 2) * simd_distance(window.center, eye)
    }

    /// The part of `occludee`'s plane the eye cannot see because `occluder` is in the way: the
    /// central projection from `eye` onto `occludee`'s plane of the part of `occluder` between the
    /// eye and that plane. A convex counterclockwise polygon in `occludee`'s plane coordinates, empty when nothing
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
        // Panels in one plane count as in front of each other, whichever way rounding falls.
        polygon = clip(polygon, keeping: { 1 + 1e-4 - depth($0) }, lerp: lerp)
        guard polygon.count >= 3 else { return [] }
        let shadow = polygon.map { point in
            occludee.planeCoordinates(of: eye + (point - eye) / depth(point))
        }
        // Counterclockwise in the occludee's plane, whichever side of the occluder the eye sees.
        return signedArea(shadow) < 0 ? shadow.reversed() : shadow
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

    /// How much of `window`, in square meters, can be seen from `eye` past all of `occluders`
    /// together: its rectangle less the union of their shadows, worked out exactly.
    static func visibleArea(of window: WindowQuad, past occluders: [WindowQuad], from eye: SIMD3<Float>) -> Float {
        let rectangle = window.rectangle
        var pieces = [rectangle]
        for occluder in occluders {
            let hidden = clip(shadow(of: occluder, on: window, from: eye), to: rectangle)
            guard area(hidden) > areaEpsilon else { continue }
            pieces = pieces.flatMap { cut(hidden, outOf: $0) }
            if pieces.isEmpty { return 0 }
        }
        return pieces.reduce(0) { $0 + area($1) }
    }

    /// The smallest angle (radians) from `start` up to `limit` at which `holds`, or nil if none
    /// does. Steps out until it holds, finely enough to find a place among windows, then halves
    /// the last step down to float precision.
    static func smallestAngle(from start: Float = 0, upTo limit: Float, _ holds: (Float) -> Bool) -> Float? {
        guard start <= limit else { return nil }
        if holds(start) { return start }
        var blocked = start
        var step: Float = 0.005
        while blocked < limit {
            let next = min(blocked + step, limit)
            if holds(next) { return narrowed(holding: next, not: blocked, holds) }
            blocked = next
            step = min(step * 2, 0.04)
        }
        return nil
    }

    /// The smallest angle reached from `angle`, where it `holds`, by going down while it does.
    static func lowestAngle(below angle: Float, _ holds: (Float) -> Bool) -> Float {
        var high = angle
        var step: Float = 0.005
        while high > 0 {
            let next = max(high - step, 0)
            guard holds(next) else { return narrowed(holding: high, not: next, holds) }
            high = next
            step = min(step * 2, 0.04)
        }
        return 0
    }

    private static func narrowed(holding: Float, not blocked: Float, _ holds: (Float) -> Bool) -> Float {
        var high = holding, low = blocked
        while high - low > max(high, 1) * Float.ulpOfOne * 4 {
            let middle = (low + high) / 2
            if middle <= low || middle >= high { break }
            if holds(middle) { high = middle } else { low = middle }
        }
        return high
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

    /// What is left of a convex `polygon` with a convex `hole` cut out of it, in convex pieces.
    private static func cut(_ hole: [SIMD2<Float>], outOf polygon: [SIMD2<Float>]) -> [[SIMD2<Float>]] {
        var pieces: [[SIMD2<Float>]] = []
        var rest = polygon
        for index in hole.indices where rest.count >= 3 {
            let a = hole[index], edge = hole[(index + 1) % hole.count] - a
            func inside(_ point: SIMD2<Float>) -> Float {
                let offset = point - a
                return edge.x * offset.y - edge.y * offset.x
            }
            let outside = clip(rest, keeping: { -inside($0) }, lerp: lerp)
            if area(outside) > areaEpsilon { pieces.append(outside) }
            rest = clip(rest, keeping: inside, lerp: lerp)
        }
        return pieces
    }

    static func area(_ polygon: [SIMD2<Float>]) -> Float { abs(signedArea(polygon)) }

    /// Positive when the polygon runs counterclockwise.
    private static func signedArea(_ polygon: [SIMD2<Float>]) -> Float {
        guard polygon.count >= 3 else { return 0 }
        var twice: Float = 0
        for index in polygon.indices {
            let a = polygon[index], b = polygon[(index + 1) % polygon.count]
            twice += a.x * b.y - a.y * b.x
        }
        return twice / 2
    }
}
