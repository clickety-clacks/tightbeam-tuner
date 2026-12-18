import Foundation
import RealityKit
import simd

/// How the scene looks while a fist gathers the indicators: everything else fades back to a
/// quarter of its opacity and a thin white circle is drawn round the fist where the indicators
/// sit, easing in as the fist closes and back out when it opens.
struct GatherLook: Sendable {
    enum Change: Sendable {
        case began
        case ended
    }

    /// How long the fade takes each way, in seconds.
    static let fadeDuration: Float = 0.3
    /// Opacity of everything but the gathered indicators during a gather.
    static let dimmedOpacity: Float = 0.25

    private(set) var isGathering = false
    /// `0` no gather to `1` gathered, linear in time.
    private var progress: Float = 0

    mutating func reset() {
        isGathering = false
        progress = 0
    }

    /// Moves the fade one frame toward `gathering`. Returns the change when a gather begins or
    /// ends this frame.
    @discardableResult
    mutating func step(gathering: Bool, deltaTime: Float) -> Change? {
        let step = deltaTime / Self.fadeDuration
        progress = gathering ? min(1, progress + step) : max(0, progress - step)
        guard gathering != isGathering else { return nil }
        isGathering = gathering
        return gathering ? .began : .ended
    }

    /// `0` to `1`, eased in and out.
    var amount: Float { progress * progress * (3 - 2 * progress) }

    /// The opacity of everything other than the gathered indicators.
    var sceneOpacity: Float { 1 - (1 - Self.dimmedOpacity) * amount }
}

/// The white circle round the fist that the gathered indicators sit on.
@MainActor
final class GatherRingEntity {
    /// Width of the line, as an angle seen from the head.
    static let strokeAngle: Float = 0.2 * .pi / 180

    let entity = ModelEntity()
    private var meshRadius: Float?

    init() {
        entity.name = "gather-ring"
        entity.isEnabled = false
        var material = UnlitMaterial(color: .white)
        material.blending = .transparent(opacity: .init(scale: 1))
        material.faceCulling = .none
        entity.model = ModelComponent(mesh: .generateSphere(radius: 0.001), materials: [material])
    }

    /// Draws the circle the ring layout puts the indicators' nearest edges on: angular `radius`
    /// round `center` (head-space angles) at `distance`, facing the head, at `opacity`.
    func update(center: SIMD2<Float>, radius: Float, distance: Float, opacity: Float, head: simd_float4x4) {
        guard opacity > 0 else {
            entity.isEnabled = false
            return
        }
        if meshRadius.map({ abs($0 - radius) > 0.0005 }) ?? true,
           let mesh = Self.circleMesh(radius: sin(radius), thickness: Self.strokeAngle) {
            entity.model?.mesh = mesh
            meshRadius = radius
        }
        // Built for a unit distance and scaled out, so the line keeps its apparent width. Across,
        // an azimuth step is narrower the further up or down the ring is, as the indicators' are.
        let position = HeadSpace.point(at: center, distance: distance * cos(radius))
        entity.position = position
        entity.orientation = HeadSpace.levelOrientationFacingHead(from: position, in: head)
        entity.scale = SIMD3(distance * cos(center.y), distance, distance)
        entity.components.set(OpacityComponent(opacity: opacity))
        entity.isEnabled = true
    }

    /// The outer edge of the line as drawn, in world space and in order round it. Nil while it is
    /// not drawn.
    var outline: [SIMD3<Float>]? {
        guard entity.isEnabled, let meshRadius else { return nil }
        let toWorld = entity.transformMatrix(relativeTo: nil)
        let radius = sin(meshRadius) + Self.strokeAngle / 2
        return (0..<48).map { step in
            let angle = 2 * Float.pi * Float(step) / 48
            let point = toWorld * SIMD4(cos(angle) * radius, sin(angle) * radius, 0, 1)
            return SIMD3(point.x, point.y, point.z)
        }
    }

    /// A flat closed ring facing +Z.
    static func circleMesh(radius: Float, thickness: Float) -> MeshResource? {
        let segments = 160
        let inner = radius - thickness / 2
        let outer = radius + thickness / 2
        var positions: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        for step in 0..<segments {
            let angle = 2 * Float.pi * Float(step) / Float(segments)
            let direction = SIMD3(cos(angle), sin(angle), 0)
            positions.append(direction * inner)
            positions.append(direction * outer)
            let base = UInt32(step * 2)
            let next = UInt32(((step + 1) % segments) * 2)
            indices += [base, base + 1, next + 1, base, next + 1, next]
        }
        var descriptor = MeshDescriptor(name: "gather-ring")
        descriptor.positions = MeshBuffers.Positions(positions)
        descriptor.normals = MeshBuffers.Normals(Array(repeating: SIMD3<Float>(0, 0, 1), count: positions.count))
        descriptor.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [descriptor])
    }
}

/// While a fist gathers the indicators, each window in the field of view shows its agent's or site's
/// name on an opaque badge over the dimmed window. Badges fade in as windows come into view and
/// out as they leave it, and all fade out when the fist opens.
enum GatherBadges {
    /// Whether any part of `panel` is in the headset's field of view from `headTransform`: the
    /// panel's rectangle, clipped to the space in front of the head and inside the view's edges,
    /// is not empty.
    static func isInView(_ panel: SpatialPanel, headTransform: simd_float4x4) -> Bool {
        let headFromPanel = headTransform.inverse * panel.transform
        var polygon = [
            SIMD2(panel.lower.x, panel.lower.y), SIMD2(panel.upper.x, panel.lower.y),
            SIMD2(panel.upper.x, panel.upper.y), SIMD2(panel.lower.x, panel.upper.y)
        ].map { corner -> SIMD3<Float> in
            let point = headFromPanel * SIMD4(corner.x, corner.y, 0, 1)
            return SIMD3(point.x, point.y, point.z)
        }
        let slope = SIMD2(tan(PeripheralIndicatorLayout.viewHalfAngles.x), tan(PeripheralIndicatorLayout.viewHalfAngles.y))
        // Each edge of the view as a test that is positive inside it; the head looks down -z.
        let inside: [(SIMD3<Float>) -> Float] = [
            { -$0.z - 0.01 },
            { slope.x * -$0.z - $0.x },
            { slope.x * -$0.z + $0.x },
            { slope.y * -$0.z - $0.y },
            { slope.y * -$0.z + $0.y },
        ]
        for test in inside {
            var clipped: [SIMD3<Float>] = []
            for (index, point) in polygon.enumerated() {
                let next = polygon[(index + 1) % polygon.count]
                let here = test(point)
                let there = test(next)
                if here >= 0 { clipped.append(point) }
                if (here >= 0) != (there >= 0) {
                    clipped.append(point + (next - point) * (here / (here - there)))
                }
            }
            polygon = clipped
            if polygon.isEmpty { return false }
        }
        return true
    }
}

/// How far each window's badge has faded in, `0` to `1`, eased.
struct GatherBadgeFades: Sendable {
    private var progress: [String: Float] = [:]

    mutating func reset() { progress = [:] }

    /// Fades the badges of `shown` in and every other badge out, one frame.
    mutating func step(shown: Set<String>, deltaTime: Float) {
        let step = deltaTime / GatherLook.fadeDuration
        for key in Set(progress.keys).union(shown) {
            let value = shown.contains(key) ? min(1, (progress[key] ?? 0) + step) : max(0, (progress[key] ?? 0) - step)
            progress[key] = value > 0 ? value : nil
        }
    }

    func amount(for key: String) -> Float {
        let value = progress[key] ?? 0
        return value * value * (3 - 2 * value)
    }
}
