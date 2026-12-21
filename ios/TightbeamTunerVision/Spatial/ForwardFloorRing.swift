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
            // One concave, upward-facing input surface follows the ring under uniform
            // scaling. A convex hull of the strip would fill the center of the circle.
            let band = Self.strip(inner: 0.95, outer: 1.05)
            let shape = try await ShapeResource.generateStaticMesh(positions: band.positions, faceIndices: band.indices)
            entity.model = ModelComponent(mesh: mesh, materials: [material])
            entity.components.set(ForwardFloorRingTarget())
            entity.components.set(InputTargetComponent(allowedInputTypes: .indirect))
            entity.components.set(HoverEffectComponent(.shader(.default)))
            entity.components.set(CollisionComponent(
                shapes: [shape], filter: CollisionFilter(group: .default, mask: [])
            ))
        } catch {
            Logger(subsystem: "TightbeamTuner", category: "ForwardFloorRing")
                .error("Could not load floor ring: \(error.localizedDescription, privacy: .public)")
        }
    }

    func place(feet: SIMD3<Float>, yaw: Float, radius: Float) {
        entity.position = SIMD3(feet.x, Self.elevation, feet.z)
        turn(to: yaw)
        entity.scale = SIMD3(repeating: radius)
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
        func hits(at radius: Float) -> [CollisionCastHit] {
            let point = entity.convert(position: SpatialTurntableController.arcPosition(
                azimuth: relativeAzimuth, radius: radius, height: 0
            ), to: nil)
            return scene.raycast(from: start, to: start + (point - start) * 1.05, query: .all)
        }
        let band = hits(at: 1)
        guard band.first?.entity === entity else {
            let names = band.map { $0.entity.name }.joined(separator: ", ")
            return "rear ray at radius \(entity.scale.x) hit [\(names)]"
        }
        if (hits(at: 0.85) + hits(at: 1.15)).contains(where: { $0.entity === entity }) {
            return "rear ray outside the band registered a hit"
        }
        return nil
    }
    #endif

    private static func makeMesh() throws -> MeshResource {
        // The U coordinate is azimuth as a fraction of one turn, with Forward at U = 0.5.
        let strip = strip(inner: 0.9985, outer: 1.0015)
        let coordinates = (0...sides).flatMap { step in
            let u = Float(step) / Float(sides)
            return [SIMD2(u, 0), SIMD2(u, 1)]
        }
        var mesh = MeshDescriptor(name: "Forward floor ring")
        mesh.positions = .init(strip.positions)
        mesh.normals = .init(Array(repeating: SIMD3(0, 1, 0), count: strip.positions.count))
        mesh.textureCoordinates = .init(coordinates)
        mesh.primitives = .triangles(strip.indices.map(UInt32.init))
        return try MeshResource.generate(from: [mesh])
    }

    private static func strip(inner: Float, outer: Float) -> (positions: [SIMD3<Float>], indices: [UInt16]) {
        var positions: [SIMD3<Float>] = []
        var indices: [UInt16] = []
        for step in 0...sides {
            let azimuth = (Float(step) / Float(sides) - 0.5) * 2 * .pi
            for radius in [inner, outer] {
                positions.append(SpatialTurntableController.arcPosition(azimuth: azimuth, radius: radius, height: 0))
            }
            if step < sides {
                let i = UInt16(step * 2)
                indices += [i, i + 2, i + 1, i + 1, i + 2, i + 3]
            }
        }
        return (positions, indices)
    }
}
