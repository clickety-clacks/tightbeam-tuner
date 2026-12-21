import Foundation
import OSLog
import RealityKit
import simd

struct ForwardFloorRingTarget: Component {}

/// A unit ring in room coordinates. Its material lights up the full ring on native indirect hover.
@MainActor
final class ForwardFloorRing {
    private static let sides = 96
    private static let elevation: Float = 0.004
    let entity = ModelEntity()

    init() {
        entity.name = "general-forward-floor-ring"
        entity.isEnabled = false
    }

    func prepare() async {
        guard entity.model == nil,
              let url = Bundle.main.url(forResource: "ForwardFloorRing", withExtension: "usda") else { return }
        do {
            let material = try await ShaderGraphMaterial(named: "/Root/ForwardFloorRing", from: url)
            let mesh = try Self.makeMesh()
            entity.model = ModelComponent(mesh: mesh, materials: [material])
            entity.components.set(ForwardFloorRingTarget())
            entity.components.set(InputTargetComponent(allowedInputTypes: .indirect))
            entity.components.set(HoverEffectComponent(.shader(.default)))
            entity.components.set(CollisionComponent(
                shapes: Self.inputBand(), filter: CollisionFilter(group: .default, mask: [])
            ))
        } catch {
            Logger(subsystem: "TightbeamTuner", category: "ForwardFloorRing")
                .error("Could not load floor ring: \(error.localizedDescription, privacy: .public)")
        }
    }

    func place(feet: SIMD3<Float>, yaw: Float, radius: Float) {
        entity.position = SIMD3(feet.x, Self.elevation, feet.z)
        turn(to: yaw)
        entity.scale = SIMD3(radius, 1, radius)
        entity.isEnabled = radius > 0 && entity.model != nil
    }

    func turn(to yaw: Float) {
        entity.orientation = simd_quatf(angle: -yaw, axis: SIMD3(0, 1, 0))
    }

    #if DEBUG
    func previewHover(_ active: Bool) -> Bool {
        guard var model = entity.model, var material = model.materials.first as? ShaderGraphMaterial else { return false }
        do {
            try material.setParameter(name: "previewHover", value: .float(active ? 1 : 0))
        } catch {
            return false
        }
        model.materials = [material]
        entity.model = model
        return true
    }

    /// Verifies the actual input band before invoking the same reset as the native gesture.
    func testHitFailure(from eye: SIMD3<Float>, relativeAzimuth: Float) -> String? {
        guard entity.isActive, let scene = entity.scene else { return "ring is inactive" }
        let start = entity.parent?.convert(position: eye, to: nil) ?? eye
        let point = entity.convert(position: SpatialTurntableController.arcPosition(
            azimuth: relativeAzimuth, radius: 1, height: 0
        ), to: nil)
        let end = start + (point - start) * 1.05
        let hits = scene.raycast(from: start, to: end, query: .all)
        if hits.first?.entity === entity { return nil }
        let names = hits.map { $0.entity.name }.joined(separator: ", ")
        return "ray from \(start) to \(point), radius \(entity.scale.x), hits [\(names)]"
    }
    #endif

    private static func makeMesh() throws -> MeshResource {
        // The U coordinate is azimuth as a fraction of one turn, with Forward at U = 0.5.
        var positions: [SIMD3<Float>] = []
        var coordinates: [SIMD2<Float>] = []
        var indices: [UInt32] = []
        for step in 0...sides {
            let u = Float(step) / Float(sides)
            let azimuth = (u - 0.5) * 2 * .pi
            for (side, radius) in [Float(0.9985), 1.0015].enumerated() {
                positions.append(SpatialTurntableController.arcPosition(azimuth: azimuth, radius: radius, height: 0))
                coordinates.append(SIMD2(u, Float(side)))
            }
            if step < sides {
                let i = UInt32(step * 2)
                indices += [i, i + 2, i + 1, i + 1, i + 2, i + 3]
            }
        }
        var mesh = MeshDescriptor(name: "Forward floor ring")
        mesh.positions = .init(positions)
        mesh.normals = .init(Array(repeating: SIMD3(0, 1, 0), count: positions.count))
        mesh.textureCoordinates = .init(coordinates)
        mesh.primitives = .triangles(indices)
        return try MeshResource.generate(from: [mesh])
    }

    private static func inputBand() -> [ShapeResource] {
        let halfStep = Float.pi / Float(sides)
        let chordRadius = cos(halfStep)
        // Overlapping chords leave the interior clear. At the default row radius the
        // band spans roughly 15 cm across the floor, with only 4 cm of vertical thickness.
        let chord = ShapeResource.generateBox(size: SIMD3(2 * sin(halfStep) + 0.008, 0.04, 0.10))
        return (0..<sides).map { step in
            let azimuth = (Float(step) + 0.5) * 2 * halfStep
            return chord.offsetBy(
                rotation: simd_quatf(angle: -azimuth, axis: SIMD3(0, 1, 0)),
                translation: SpatialTurntableController.arcPosition(azimuth: azimuth, radius: chordRadius, height: 0)
            )
        }
    }
}
