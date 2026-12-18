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
