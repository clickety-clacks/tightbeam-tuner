import Combine
import Lines3D
import RealityKit
import UIKit
import simd

/// Applies one script frame in a single main-actor turn.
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

    @MainActor
    private struct Manipulation {
        let authored = Entity()
        let moved = Entity()

        init(name: String) {
            moved.name = "scene-manipulation-\(name)"
            authored.addChild(moved)
            var component = ManipulationComponent()
            component.releaseBehavior = .stay
            component.dynamics.translationBehavior = .unconstrained
            component.dynamics.primaryRotationBehavior = .unconstrained
            component.dynamics.secondaryRotationBehavior = .unconstrained
            component.dynamics.scalingBehavior = .unconstrained
            moved.components.set(component)
        }
    }

    let root = Entity()
    private var drawings: [String: Drawing] = [:]
    private(set) var handles: [String: Entity] = [:]

    private var manipulations: [String: Manipulation] = [:]
    private var groupedHandles: Set<String> = []
    private var heldManipulations: Set<Entity.ID> = []
    private var manipulationEvents: [any Cancellable] = []
    var isManipulating: Bool { !heldManipulations.isEmpty }

    func observeManipulation(onEnd: @escaping () -> Void) {
        guard !manipulations.isEmpty, manipulationEvents.isEmpty, let scene = root.scene else { return }
        manipulationEvents = [
            scene.subscribe(to: ManipulationEvents.WillBegin.self) { [weak self] event in
                guard let self, manipulations.values.contains(where: { $0.moved === event.entity }) else { return }
                heldManipulations.insert(event.entity.id)
            },
            scene.subscribe(to: ManipulationEvents.WillEnd.self) { [weak self] event in
                guard self?.heldManipulations.remove(event.entity.id) != nil else { return }
                onEnd()
            },
        ]
    }

    func stopObservingManipulation() {
        for subscription in manipulationEvents { subscription.cancel() }
        manipulationEvents.removeAll()
        heldManipulations.removeAll()
    }

    func positions(_ authored: [String: SIMD3<Double>]) -> [String: SIMD3<Double>] {
        var positions = authored
        for name in groupedHandles {
            if let handle = handles[name] { positions[name] = SIMD3<Double>(handle.position(relativeTo: root)) }
        }
        for (name, group) in manipulations {
            positions[name] = SIMD3<Double>(group.moved.position(relativeTo: root))
        }
        return positions
    }

    func apply(_ prepared: Frame, grab: @escaping (String, RoomGrab.Phase) -> Void) {
        let frame = prepared.script
        let groupParts = frame.parts.filter { $0.kind == "manipulation" }
        let groupNames = Set(groupParts.compactMap(\.name))
        for name in manipulations.keys where !groupNames.contains(name) {
            guard let group = manipulations.removeValue(forKey: name) else { continue }
            heldManipulations.remove(group.moved.id)
            group.authored.removeFromParent()
        }
        if manipulations.isEmpty { stopObservingManipulation() }
        var groups: [String: (entity: Entity, matrix: simd_float4x4)] = [:]
        for part in groupParts {
            guard let name = part.name else { continue }
            let group = manipulations[name] ?? Manipulation(name: name)
            // Author the pivot in scene axes. Baked child transforms keep their
            // rotation and scale, so a native rotation stays rigid even for authored nonuniform scale.
            let pivot = Self.matrix(part.matrix).columns.3.xyz
            var matrix = matrix_identity_float4x4
            matrix.columns.3 = SIMD4(pivot, 1)
            if group.authored.parent == nil { root.addChild(group.authored) }
            if group.authored.position != pivot { group.authored.position = pivot }
            manipulations[name] = group
            groups[part.id] = (group.moved, matrix)
        }

        if let changes = frame.transforms {
            // The script only sends patches for flat drawings with unchanged membership.
            for (id, values) in changes {
                guard let drawing = drawings[id], drawing.part.matrix != values else { continue }
                let local = Transform(matrix: Self.matrix(values))
                if drawing.entity.transform != local { drawing.entity.transform = local }
                drawings[id]?.part.matrix = values
            }
        } else {
            let ids = Set(frame.parts.lazy.filter { $0.kind != "manipulation" }.map(\.id))
            for id in drawings.keys where !ids.contains(id) {
                drawings.removeValue(forKey: id)?.entity.removeFromParent()
            }
        }
        let billboardMatrices = Dictionary(uniqueKeysWithValues: frame.parts.filter { $0.kind == "billboard" }.map {
            ($0.id, Self.matrix($0.matrix))
        })
        // The traversal gives every billboard before its contents.
        for part in frame.parts where part.kind != "manipulation" {
            let group = part.manipulation.flatMap { groups[$0] }
            let billboard = part.billboard.flatMap { drawings[$0]?.entity }
            let parent = billboard ?? group?.entity ?? root
            let pose = part.billboard.flatMap { billboardMatrices[$0] } ?? group?.matrix
            let existing = drawings[part.id]
            let target = part.handle == nil && part.kind != "billboard" ? group?.entity : nil
            if pose == nil, let existing, existing.part == part, existing.entity.parent === parent { continue }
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
                setJoints(entity, part)
            }
            let matrix = Self.matrix(part.matrix)
            if entity.parent !== parent { parent.addChild(entity) }
            let local = Transform(matrix: pose.map { $0.inverse * matrix } ?? matrix)
            if entity.transform != local { entity.transform = local }
            updateManipulationHit(entity, target: target, old: existing?.part, part: part,
                                  mesh: prepared.meshes[part.id])
            drawings[part.id] = Drawing(part: part, entity: entity, label: label, mesh: prepared.meshes[part.id])
        }

        var handleParts: [String: [SceneScript.Part]] = [:]
        for part in frame.parts {
            if let handle = part.handle { handleParts[handle, default: []].append(part) }
        }
        groupedHandles.removeAll(keepingCapacity: true)
        let visibleHandles = Set(handleParts.keys)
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
            }
            let parts = handleParts[name] ?? []
            let group = parts.first?.manipulation.flatMap { groups[$0] }
            let parent = group?.entity ?? root
            if handle.parent !== parent {
                RoomGrab.shared.letGo(handle)
                parent.addChild(handle)
            }
            let point = SIMD4(Float(values[0]), Float(values[1]), Float(values[2]), 1)
            let toParent = group?.matrix.inverse ?? matrix_identity_float4x4
            if group != nil { groupedHandles.insert(name) }
            handle.position = (toParent * point).xyz
            let shapes = parts.flatMap { part in
                hitShapes(part, mesh: prepared.meshes[part.id], pose: toParent * Self.matrix(part.matrix),
                          origin: handle.position)
            }
            RoomGrab.shared.makeGrabbable(handle, shapes: shapes) { phase in grab(name, phase) }
        }
    }

    private func updateManipulationHit(_ entity: Entity, target: Entity?, old: SceneScript.Part?,
                                       part: SceneScript.Part, mesh: MeshResource?) {
        let hit = entity.components[ManipulationComponent.HitTarget.self]
        guard let target else {
            if hit != nil {
                entity.components.remove(ManipulationComponent.HitTarget.self)
                entity.components.remove(InputTargetComponent.self)
                entity.components.remove(CollisionComponent.self)
            }
            return
        }
        if hit?.redirectedEntity === target, old?.points == part.points, old?.width == part.width,
           old?.height == part.height, old?.radius == part.radius, old?.size == part.size,
           old?.text == part.text, old?.triangles == part.triangles { return }
        let shapes: [ShapeResource]
        if part.kind == "PlaneGeometry", let width = part.width, let height = part.height {
            // A broad, thin surface should only catch a pinch near its face.
            shapes = [.generateBox(width: width, height: height, depth: 2 * RoomGrab.smallestReach)]
        } else {
            shapes = hitShapes(part, mesh: mesh, pose: matrix_identity_float4x4, origin: .zero)
        }
        entity.components.set(CollisionComponent(shapes: shapes, filter: CollisionFilter(group: [], mask: [])))
        entity.components.set(InputTargetComponent(allowedInputTypes: .all))
        entity.components.set(ManipulationComponent.HitTarget(redirectedEntity: target))
    }

    private func hitShapes(_ part: SceneScript.Part, mesh: MeshResource?, pose: simd_float4x4,
                           origin: SIMD3<Float>) -> [ShapeResource] {
        if let mesh {
            let bounds = mesh.bounds.transformed(by: pose)
            let minimum = SIMD3<Float>(repeating: 2 * RoomGrab.smallestReach)
            return [.generateBox(size: simd_max(bounds.extents, minimum))
                .offsetBy(translation: bounds.center - origin)]
        }
        if let radius = part.radius {
            let size = radius * max(
                simd_length(pose.columns.0.xyz),
                simd_length(pose.columns.1.xyz),
                simd_length(pose.columns.2.xyz)
            )
            return [.generateSphere(radius: max(RoomGrab.smallestReach, size))
                .offsetBy(translation: pose.columns.3.xyz - origin)]
        }
        if part.kind == "text" || part.kind == "icon" || part.kind == "PlaneGeometry" {
            let size = part.size ?? max(part.width ?? 0, part.height ?? 0)
            let radius = max(RoomGrab.smallestReach, size / 2)
            if let text = part.text {
                let width = (SceneGlyphs.layOut(text).map(\.width).max() ?? 0) * size
                return [.generateCapsule(height: max(width, 2 * radius), radius: radius)
                    .offsetBy(rotation: simd_quatf(angle: .pi / 2, axis: SIMD3(0, 0, 1)),
                              translation: pose.columns.3.xyz - origin)]
            }
            return [.generateSphere(radius: radius)
                .offsetBy(translation: pose.columns.3.xyz - origin)]
        }
        let points = (part.points ?? []).map(Self.point).map { (pose * SIMD4($0, 1)).xyz }
        return zip(points, points.dropFirst()).compactMap { start, end in
            let delta = end - start
            let length = simd_length(delta)
            guard length > 0 else { return nil }
            let radius = max(RoomGrab.smallestReach, (part.width ?? 0) / 2)
            return .generateCapsule(height: length + radius * 2, radius: radius)
                .offsetBy(rotation: simd_quatf(from: SIMD3(0, 1, 0), to: delta / length),
                          translation: (start + end) / 2 - origin)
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
        let indices = triangles.indices ?? triangles.positions.indices.map(UInt32.init)
        guard let skin = triangles.skin else {
            var descriptor = MeshDescriptor(name: "Scene triangles")
            descriptor.positions = MeshBuffers.Positions(triangles.positions.map(Self.point))
            if let normals = triangles.normals {
                descriptor.normals = MeshBuffers.Normals(normals.map(Self.point))
            }
            descriptor.primitives = .triangles(indices)
            return try .generate(from: [descriptor])
        }
        // RealityKit deforms the positions and normals on the GPU from the joint transforms,
        // so the vertex buffers stay as authored. Joints have no parents: each frame gives
        // every joint's pose relative to the mesh.
        let joints = skin.inverseBindPoses.enumerated().map { index, values in
            let inverseBindPose = Self.matrix(values)
            return MeshResource.Skeleton.Joint(name: "joint\(index)", parentIndex: nil, inverseBindPoseMatrix: inverseBindPose,
                                               restPoseTransform: Transform(matrix: inverseBindPose.inverse))
        }
        let skeleton = MeshResource.Skeleton(id: "Scene skeleton", joints: joints)
        var part = MeshResource.Part(id: "Scene skinned triangles", materialIndex: 0)
        part[MeshBuffers.positions] = MeshBuffers.Positions(triangles.positions.map(Self.point))
        if let normals = triangles.normals {
            part[MeshBuffers.normals] = MeshBuffers.Normals(normals.map(Self.point))
        }
        part.triangleIndices = MeshBuffers.TriangleIndices(indices)
        let influences = zip(skin.joints, skin.weights).flatMap { joints, weights in
            zip(joints, weights).map { MeshJointInfluence(jointIndex: $0, weight: $1) }
        }
        part.jointInfluences = .init(influences: MeshBuffers.JointInfluences(influences), influencesPerVertex: 4)
        part.skeletonID = skeleton.id
        var contents = MeshResource.Contents()
        contents.models = [MeshResource.Model(id: "Scene skinned model", parts: [part])]
        contents.instances = [MeshResource.Instance(id: "Scene skinned instance", model: "Scene skinned model")]
        contents.skeletons = [skeleton]
        return try .generate(from: contents)
    }

    private func setJoints(_ entity: Entity, _ part: SceneScript.Part) {
        guard let joints = part.joints, let model = entity as? ModelEntity,
              model.jointNames.count == joints.count else { return }
        let transforms = joints.map { Transform(matrix: Self.matrix($0)) }
        if model.jointTransforms != transforms { model.jointTransforms = transforms }
    }

    #if DEBUG
    struct TriangleReport: Codable {
        let resource: String
        let position: [Float]
        let vertices: [[Float]]
        let normals: [[Float]]?
        let indices: [UInt32]?
        let skin: SkinReport?
    }

    /// The material RealityKit draws a mesh with, read back from its model.
    struct MaterialReport: Codable {
        let id: String
        let kind: String
        let color: [Float]
        let faceCulling: String
        let opacity: Float?
        let roughness: Float?
        let metallic: Float?
        let emissive: [Float]?
        let emissiveIntensity: Float?
        let hasNormals: Bool
    }

    var uiTestMaterials: [MaterialReport] {
        func linear(_ color: UIColor) -> [Float] {
            let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
            let components = color.cgColor.converted(to: space, intent: .defaultIntent, options: nil)?.components ?? []
            return components.prefix(3).map { Float($0) }
        }
        func culling(_ value: MaterialParameterTypes.FaceCulling) -> String {
            switch value { case .none: "none"; case .front: "front"; case .back: "back"; @unknown default: "other" }
        }
        return drawings.compactMap { id, drawing in
            guard let model = (drawing.entity as? ModelEntity)?.model, let first = model.materials.first else { return nil }
            let hasNormals = model.mesh.contents.models.first?.parts.first?.normals != nil
            if let lit = first as? PhysicallyBasedMaterial {
                var opacity: Float?
                if case .transparent(let value) = lit.blending { opacity = value.scale }
                return MaterialReport(id: id, kind: "pbr", color: linear(lit.baseColor.tint), faceCulling: culling(lit.faceCulling),
                                      opacity: opacity, roughness: lit.roughness.scale, metallic: lit.metallic.scale,
                                      emissive: linear(lit.emissiveColor.color), emissiveIntensity: lit.emissiveIntensity,
                                      hasNormals: hasNormals)
            }
            if let unlit = first as? UnlitMaterial {
                var opacity: Float?
                if case .transparent(let value) = unlit.blending { opacity = value.scale }
                return MaterialReport(id: id, kind: "unlit", color: linear(unlit.color.tint), faceCulling: culling(unlit.faceCulling),
                                      opacity: opacity, roughness: nil, metallic: nil, emissive: nil, emissiveIntensity: nil,
                                      hasNormals: hasNormals)
            }
            return nil
        }
    }

    /// What RealityKit holds for a skinned mesh, and the vertices it deforms to in scene space.
    struct SkinReport: Codable {
        let joints: Int
        let influencesPerVertex: Int
        let jointTransforms: [[Float]]
        let deformed: [[Float]]
    }

    /// Inject the result of a manipulation. The simulator does not supply tracked hands.
    func uiTestManipulate(_ name: String, pose: Transform, planeHitSize: SIMD3<Float>) -> Bool {
        guard let group = manipulations[name]?.moved,
              let component = group.components[ManipulationComponent.self],
              component.releaseBehavior == .stay,
              component.dynamics.translationBehavior == .unconstrained,
              component.dynamics.primaryRotationBehavior == .unconstrained,
              component.dynamics.secondaryRotationBehavior == .unconstrained,
              component.dynamics.scalingBehavior == .unconstrained,
              !group.components.has(GestureComponent.self),
              !group.components.has(SpatialDragTargetComponent.self),
              group.children.contains(where: {
                  $0.components[ManipulationComponent.HitTarget.self]?.redirectedEntity === group
                      && $0.components.has(InputTargetComponent.self)
                      && $0.components[CollisionComponent.self]?.shapes.contains(where: {
                          simd_distance($0.bounds.extents, planeHitSize) < 0.001
                      }) == true
              })
        else { return false }
        group.transform = pose
        return true
    }

    var uiTestTriangles: [TriangleReport] {
        drawings.values.compactMap { drawing in
            guard let generated = drawing.mesh,
                  let mesh = (drawing.entity as? ModelEntity)?.model?.mesh,
                  let part = mesh.contents.models.first?.parts.first else { return nil }
            func vector(_ v: SIMD3<Float>) -> [Float] { [v.x, v.y, v.z] }
            var skin: SkinReport?
            if let model = drawing.entity as? ModelEntity, let skeleton = mesh.contents.skeletons.first,
               let influences = part.jointInfluences?.influences.elements {
                // Linear blend skinning from the buffers RealityKit holds and the joint transforms it was given.
                let perVertex = influences.count / max(1, part.positions.count)
                let transforms = model.jointTransforms
                let toRoot = model.transformMatrix(relativeTo: root)
                let deformed = part.positions.elements.enumerated().map { index, position in
                    var blended = SIMD4<Float>.zero
                    for influence in influences[index * perVertex ..< (index + 1) * perVertex] where influence.weight != 0 {
                        let joint = transforms[influence.jointIndex].matrix
                            * skeleton.joints[influence.jointIndex].inverseBindPoseMatrix
                        blended += influence.weight * (joint * SIMD4(position, 1))
                    }
                    return vector((toRoot * SIMD4(blended.xyz, 1)).xyz)
                }
                skin = SkinReport(joints: skeleton.joints.count, influencesPerVertex: perVertex,
                                  jointTransforms: transforms.map { transform in
                                      let m = transform.matrix
                                      return [m.columns.0, m.columns.1, m.columns.2, m.columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }
                                  },
                                  deformed: deformed)
            }
            return TriangleReport(
                resource: String(describing: ObjectIdentifier(generated)),
                position: vector(drawing.entity.position(relativeTo: root)),
                vertices: part.positions.map(vector),
                normals: part.normals?.map(vector),
                indices: part.triangleIndices.map { Array($0) },
                skin: skin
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
            if old.color != part.color || old.opacity != part.opacity || old.material != part.material
                || old.roughness != part.roughness || old.metalness != part.metalness
                || old.emissive != part.emissive || old.emissiveIntensity != part.emissiveIntensity {
                model.model?.materials = [material(part)]
            }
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
        // Lit circles face +Z like the plane; unlit drawing ignores normals.
        descriptor.normals = MeshBuffers.Normals(Array(repeating: SIMD3(0, 0, 1), count: perimeter.count + 1))
        var indices: [UInt32] = []
        for index in 0..<64 {
            indices.append(contentsOf: [0, UInt32(index + 1), UInt32((index + 1) % 64 + 1)])
        }
        descriptor.primitives = .triangles(indices)
        return (try? .generate(from: [descriptor])) ?? .generatePlane(width: radius * 2, height: radius * 2)
    }

    private func color(_ part: SceneScript.Part) -> UIColor {
        Self.linearColor(part.color ?? [1, 1, 1])
    }

    private static func linearColor(_ values: [Float]) -> UIColor {
        let color = point(values)
        let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let cgColor = CGColor(colorSpace: space, components: [CGFloat(color.x), CGFloat(color.y), CGFloat(color.z), 1])!
        return UIColor(cgColor: cgColor)
    }

    private func material(_ part: SceneScript.Part) -> any RealityKit.Material {
        part.material == "standard" ? litMaterial(part) : unlitMaterial(part)
    }

    /// Three.js MeshStandardMaterial as RealityKit's physically based material, lit by the room.
    private func litMaterial(_ part: SceneScript.Part) -> PhysicallyBasedMaterial {
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: color(part))
        material.roughness = .init(floatLiteral: part.roughness ?? 1)
        material.metallic = .init(floatLiteral: part.metalness ?? 0)
        material.faceCulling = .none
        if let opacity = part.opacity, opacity < 1 {
            material.blending = .transparent(opacity: .init(floatLiteral: opacity))
        }
        if let emissive = part.emissive {
            material.emissiveColor = .init(color: Self.linearColor(emissive))
            material.emissiveIntensity = part.emissiveIntensity ?? 1
        }
        return material
    }

    private func unlitMaterial(_ part: SceneScript.Part) -> UnlitMaterial {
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
