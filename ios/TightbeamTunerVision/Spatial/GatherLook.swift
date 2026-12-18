import Foundation
import RealityKit
import simd

/// How the scene looks while a fist gathers the indicators: everything else fades back to a
/// quarter of its opacity and a thin white circle is drawn round the fist, flat on the arm under
/// the indicators, easing in as the fist closes and back out when it opens.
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

/// The thin white line of the ring round the fist (`GatherRing`).
@MainActor
final class GatherRingEntity {
    /// Width of the line at the fist, as an angle seen from the head.
    nonisolated static let strokeAngle: Float = 0.2 * .pi / 180
    /// Opacity of the line once gathered.
    nonisolated static let opacity: Float = 0.25

    let entity = ModelEntity()
    private var meshThickness: Float?

    init() {
        entity.name = "gather-ring"
        entity.isEnabled = false
        var material = UnlitMaterial(color: .white)
        material.blending = .transparent(opacity: .init(scale: 1))
        entity.model = ModelComponent(mesh: .generateSphere(radius: 0.001), materials: [material])
    }

    /// Draws `ring`, `amount` of the way faded in.
    func update(_ ring: GatherRing, amount: Float) {
        guard amount > 0 else {
            entity.isEnabled = false
            return
        }
        // Built for a ring of radius one.
        let thickness = simd_length(ring.center) * Self.strokeAngle / ring.radius
        if meshThickness.map({ abs($0 - thickness) > 0.02 * thickness }) ?? true,
           let mesh = Self.circleMesh(thickness: thickness) {
            entity.model?.mesh = mesh
            meshThickness = thickness
        }
        entity.position = ring.center
        // Either side of the plane will do, and turning to the nearer one is never a half turn.
        entity.orientation = simd_quatf(from: SIMD3(0, 0, 1), to: ring.normal.z < 0 ? -ring.normal : ring.normal)
        entity.scale = SIMD3(repeating: ring.radius)
        entity.components.set(OpacityComponent(opacity: amount * Self.opacity))
        entity.isEnabled = true
    }

    /// The line as drawn, in world space. Nil while it is not drawn.
    var line: GatherBadgeClearance.Line? {
        guard entity.isEnabled, let meshThickness else { return nil }
        let toWorld = entity.transformMatrix(relativeTo: nil)
        return GatherBadgeClearance.Line(
            points: (0..<24).map { step in
                let angle = 2 * Float.pi * Float(step) / 24
                let point = toWorld * SIMD4(cos(angle), sin(angle), 0, 1)
                return SIMD3(point.x, point.y, point.z)
            },
            halfWidth: meshThickness / 2 * entity.scale(relativeTo: nil).x
        )
    }

    /// A circle of radius one facing +Z, round in section so it is as wide seen from any side.
    static func circleMesh(thickness: Float) -> MeshResource? {
        let segments = 160, sides = 8
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        for step in 0..<segments {
            let angle = 2 * Float.pi * Float(step) / Float(segments)
            let outward = SIMD3(cos(angle), sin(angle), 0)
            for side in 0..<sides {
                let turn = 2 * Float.pi * Float(side) / Float(sides)
                let normal = outward * cos(turn) + SIMD3(0, 0, sin(turn))
                positions.append(outward + normal * thickness / 2)
                normals.append(normal)
                let next = ((step + 1) % segments) * sides, here = step * sides, beside = (side + 1) % sides
                indices += [here + side, next + side, next + beside, here + side, next + beside, here + beside].map(UInt32.init)
            }
        }
        var descriptor = MeshDescriptor(name: "gather-ring")
        descriptor.positions = MeshBuffers.Positions(positions)
        descriptor.normals = MeshBuffers.Normals(normals)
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
