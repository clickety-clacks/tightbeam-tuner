import Lines3D
import RealityKit
import UIKit
import simd

/// Applies one complete script frame in a single main-actor turn.
@MainActor
final class SceneDrawing {
    struct Frame {
        let script: SceneScript.Frame
        let meshes: [String: MeshResource]
    }

    private struct Drawing {
        var part: SceneScript.Part
        let entity: Entity
        let label: SceneLabel?
        let mesh: MeshResource?
    }

    let root = Entity()
    private var drawings: [String: Drawing] = [:]
    private(set) var handles: [String: Entity] = [:]

    func apply(_ prepared: Frame, grab: @escaping (String, RoomGrab.Phase) -> Void) {
        let frame = prepared.script
        let ids = Set(frame.parts.map(\.id))
        for id in drawings.keys where !ids.contains(id) {
            drawings.removeValue(forKey: id)?.entity.removeFromParent()
        }
        let billboardMatrices = Dictionary(uniqueKeysWithValues: frame.parts.filter { $0.kind == "billboard" }.map {
            ($0.id, Self.matrix($0.matrix))
        })
        // The traversal gives every billboard before its contents.
        for part in frame.parts {
            if drawings[part.id]?.part == part,
               part.billboard == nil, part.kind != "billboard", drawings[part.id]?.entity.parent === root { continue }
            let existing = drawings[part.id]
            let label: SceneLabel?
            let entity: Entity
            if ["text", "curveText", "icon"].contains(part.kind) {
                if let existing, let cached = existing.label, sameLabel(existing.part, part) {
                    label = cached
                    entity = cached.entity
                } else {
                    existing?.entity.removeFromParent()
                    let made = SceneLabel(part, color: color(part))
                    label = made
                    entity = made.entity
                }
            } else {
                label = nil
                if let existing, existing.part.kind == part.kind {
                    entity = existing.entity
                    update(entity, from: existing.part, to: part, mesh: prepared.meshes[part.id])
                } else {
                    existing?.entity.removeFromParent()
                    entity = make(part, mesh: prepared.meshes[part.id])
                }
            }
            let matrix = Self.matrix(part.matrix)
            if let billboard = part.billboard, let parent = drawings[billboard]?.entity, let pose = billboardMatrices[billboard] {
                if entity.parent !== parent { parent.addChild(entity) }
                entity.transform = Transform(matrix: pose.inverse * matrix)
            } else {
                if entity.parent !== root { root.addChild(entity) }
                entity.transform = Transform(matrix: matrix)
            }
            drawings[part.id] = Drawing(part: part, entity: entity, label: label, mesh: prepared.meshes[part.id])
        }

        let visibleHandles = Set(frame.parts.compactMap(\.handle))
        for name in handles.keys where !visibleHandles.contains(name) {
            guard let handle = handles.removeValue(forKey: name) else { continue }
            RoomGrab.shared.release(handle)
            handle.removeFromParent()
        }
        for name in visibleHandles {
            guard let values = frame.positions[name], values.count == 3 else { continue }
            let handle = handles[name] ?? Entity()
            if handles[name] == nil {
                handle.name = "scene-handle-\(name)"
                handles[name] = handle
                root.addChild(handle)
            }
            handle.position = SIMD3(Float(values[0]), Float(values[1]), Float(values[2]))
            let parts = frame.parts.filter { $0.handle == name }
            let shapes = parts.flatMap { part -> [ShapeResource] in
                let pose = Self.matrix(part.matrix)
                if let mesh = prepared.meshes[part.id] {
                    let bounds = mesh.bounds.transformed(by: pose)
                    let minimum = SIMD3<Float>(repeating: 2 * RoomGrab.smallestReach)
                    return [.generateBox(size: simd_max(bounds.extents, minimum))
                        .offsetBy(translation: bounds.center - handle.position)]
                }
                if let radius = part.radius {
                    let size = radius * max(
                        simd_length(pose.columns.0.xyz),
                        simd_length(pose.columns.1.xyz),
                        simd_length(pose.columns.2.xyz)
                    )
                    return [.generateSphere(radius: max(RoomGrab.smallestReach, size))
                        .offsetBy(translation: pose.columns.3.xyz - handle.position)]
                }
                if part.kind == "text" || part.kind == "icon" || part.kind == "PlaneGeometry" {
                    let size = part.size ?? max(part.width ?? 0, part.height ?? 0)
                    let radius = max(RoomGrab.smallestReach, size / 2)
                    if let text = part.text {
                        let width = (SceneGlyphs.layOut(text).map(\.width).max() ?? 0) * size
                        return [.generateCapsule(height: max(width, 2 * radius), radius: radius)
                            .offsetBy(rotation: simd_quatf(angle: .pi / 2, axis: SIMD3(0, 0, 1)),
                                      translation: pose.columns.3.xyz - handle.position)]
                    }
                    return [.generateSphere(radius: radius)
                        .offsetBy(translation: pose.columns.3.xyz - handle.position)]
                }
                let points = (part.points ?? []).map(Self.point).map { (pose * SIMD4($0, 1)).xyz }
                return zip(points, points.dropFirst()).compactMap { start, end in
                    let delta = end - start
                    let length = simd_length(delta)
                    guard length > 0 else { return nil }
                    let radius = max(RoomGrab.smallestReach, (part.width ?? 0) / 2)
                    return .generateCapsule(height: length + radius * 2, radius: radius)
                        .offsetBy(rotation: simd_quatf(from: SIMD3(0, 1, 0), to: delta / length),
                                  translation: (start + end) / 2 - handle.position)
                }
            }
            RoomGrab.shared.makeGrabbable(handle, shapes: shapes) { phase in grab(name, phase) }
        }
    }

    func updateViewpoint(_ head: SIMD3<Float>) {
        for drawing in drawings.values where drawing.part.kind == "curveText" {
            drawing.label?.faceViewer(head)
        }
    }

    func validate(_ frame: SceneScript.Frame) -> Result<Frame, SceneScript.Failure> {
        var meshes: [String: MeshResource] = [:]
        for part in frame.parts {
            if let name = part.icon, UIImage(systemName: name) == nil {
                return .failure(.init(message: "SF Symbols has no icon named '\(name)'"))
            }
            guard let triangles = part.triangles else { continue }
            if let drawn = drawings[part.id], drawn.part.triangles == triangles,
               let mesh = drawn.mesh {
                meshes[part.id] = mesh
                continue
            }
            do {
                meshes[part.id] = try makeTriangleMesh(triangles)
            } catch {
                return .failure(.init(message: "Could not draw BufferGeometry: \(error.localizedDescription)"))
            }
        }
        return .success(Frame(script: frame, meshes: meshes))
    }

    private func makeTriangleMesh(_ triangles: SceneScript.Triangles) throws -> MeshResource {
        var descriptor = MeshDescriptor(name: "Scene triangles")
        descriptor.positions = MeshBuffers.Positions(triangles.positions.map(Self.point))
        if let normals = triangles.normals {
            descriptor.normals = MeshBuffers.Normals(normals.map(Self.point))
        }
        descriptor.primitives = .triangles(triangles.indices ?? triangles.positions.indices.map(UInt32.init))
        return try .generate(from: [descriptor])
    }

    #if DEBUG
    struct TriangleReport: Codable {
        let resource: String
        let position: [Float]
        let vertices: [[Float]]
        let normals: [[Float]]?
        let indices: [UInt32]?
    }

    var uiTestTriangles: [TriangleReport] {
        drawings.values.compactMap { drawing in
            guard let generated = drawing.mesh,
                  let mesh = (drawing.entity as? ModelEntity)?.model?.mesh,
                  let part = mesh.contents.models.first?.parts.first else { return nil }
            func vector(_ v: SIMD3<Float>) -> [Float] { [v.x, v.y, v.z] }
            return TriangleReport(
                resource: String(describing: ObjectIdentifier(generated)),
                position: vector(drawing.entity.position(relativeTo: root)),
                vertices: part.positions.map(vector),
                normals: part.normals?.map(vector),
                indices: part.triangleIndices.map { Array($0) }
            )
        }
    }
    #endif

    private func sameLabel(_ a: SceneScript.Part, _ b: SceneScript.Part) -> Bool {
        a.kind == b.kind && a.color == b.color && a.opacity == b.opacity && a.size == b.size &&
        a.icon == b.icon && a.text == b.text && a.points == b.points && a.offset == b.offset &&
        a.anchorX == b.anchorX && a.anchorY == b.anchorY &&
        a.anchorXOffset == b.anchorXOffset && a.anchorYOffset == b.anchorYOffset
    }

    func releaseHandles() {
        for handle in handles.values { RoomGrab.shared.letGo(handle) }
    }

    private func make(_ part: SceneScript.Part, mesh native: MeshResource?) -> Entity {
        switch part.kind {
        case "billboard":
            let entity = Entity()
            entity.components.set(BillboardComponent())
            return entity
        case "line":
            return LineEntity(curve: curve(part), style: style(part))
        default:
            return ModelEntity(mesh: native ?? mesh(part), materials: [material(part)])
        }
    }

    private func update(_ entity: Entity, from old: SceneScript.Part, to part: SceneScript.Part, mesh native: MeshResource?) {
        if let line = entity as? LineEntity {
            if old.points != part.points { line.curve = curve(part) }
            if old.color != part.color || old.width != part.width || old.opacity != part.opacity
                || old.worldUnits != part.worldUnits || old.softness != part.softness || old.glow != part.glow { line.style = style(part) }
        } else if let model = entity as? ModelEntity {
            if old.triangles != part.triangles || old.radius != part.radius || old.width != part.width || old.height != part.height {
                model.model?.mesh = native ?? mesh(part)
            }
            if old.color != part.color || old.opacity != part.opacity { model.model?.materials = [material(part)] }
        }
    }

    private func curve(_ part: SceneScript.Part) -> LineCurve {
        .segments((part.points ?? []).map(Self.point))
    }

    private func style(_ part: SceneScript.Part) -> LineStyle {
        let width = part.width ?? 1
        return LineStyle(color: Self.point(part.color ?? [1, 1, 1]),
                         thickness: part.worldUnits == true ? .meters(width) : .angle(width / 1000),
                         opacity: part.opacity ?? 1, softness: part.softness ?? 0, glow: part.glow ?? 0)
    }

    private func mesh(_ part: SceneScript.Part) -> MeshResource {
        if part.kind == "PlaneGeometry" { return .generatePlane(width: part.width ?? 1, height: part.height ?? 1) }
        let radius = part.radius ?? 0.01
        if part.kind == "SphereGeometry" { return .generateSphere(radius: radius) }
        var descriptor = MeshDescriptor(name: "Scene circle")
        let perimeter = (0..<64).map { index -> SIMD3<Float> in
            let angle = Float(index) * (2 * .pi / 64)
            return SIMD3(cos(angle) * radius, sin(angle) * radius, 0)
        }
        descriptor.positions = MeshBuffers.Positions([.zero] + perimeter)
        var indices: [UInt32] = []
        for index in 0..<64 {
            indices.append(contentsOf: [0, UInt32(index + 1), UInt32((index + 1) % 64 + 1)])
        }
        descriptor.primitives = .triangles(indices)
        return (try? .generate(from: [descriptor])) ?? .generatePlane(width: radius * 2, height: radius * 2)
    }

    private func color(_ part: SceneScript.Part) -> UIColor {
        let color = Self.point(part.color ?? [1, 1, 1])
        let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let cgColor = CGColor(colorSpace: space, components: [CGFloat(color.x), CGFloat(color.y), CGFloat(color.z), 1])!
        return UIColor(cgColor: cgColor)
    }

    private func material(_ part: SceneScript.Part) -> UnlitMaterial {
        var material = UnlitMaterial(color: color(part))
        material.faceCulling = .none
        if let opacity = part.opacity, opacity < 1 {
            material.blending = .transparent(opacity: .init(floatLiteral: opacity))
        }
        return material
    }

    private static func matrix(_ values: [Float]) -> simd_float4x4 {
        func column(_ i: Int) -> SIMD4<Float> { SIMD4(values[i], values[i + 1], values[i + 2], values[i + 3]) }
        return simd_float4x4(columns: (column(0), column(4), column(8), column(12)))
    }

    private static func point(_ values: [Float]) -> SIMD3<Float> { SIMD3(values[0], values[1], values[2]) }
}

private extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}
