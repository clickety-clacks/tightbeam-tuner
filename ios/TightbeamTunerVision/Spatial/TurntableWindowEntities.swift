import RealityKit
import simd

/// Identifies which draggable spatial target a RealityKit grab handle controls.
struct SpatialDragTargetComponent: Component {
    enum Role: Equatable, Sendable {
        case chatWindow(agentID: String)
        case chatResize(agentID: String, corner: ChatResizeCorner)
        case playgroundScene(id: String)
        case spotlightHUD
    }

    let role: Role
}

/// The bottom corner of a chat window that a resize handle sits at.
enum ChatResizeCorner: Equatable, Sendable {
    case bottomLeading
    case bottomTrailing

    /// Which way the corner moves along the window's width as the window grows.
    var outward: Float { self == .bottomTrailing ? 1 : -1 }
}

/// The turntable's part of the Immersive scene: its root, and one container entity for each open
/// chat or browser window, posed from `SpatialTurntableController` every frame. A window's
/// container is made when the window opens, is a child of the root for as long as the window is
/// open, whatever the window is doing, and leaves when the window closes. Nothing else adds,
/// moves or removes them.
@MainActor
final class TurntableWindowEntities {
    let root = Entity()
    /// By agent ID or browser window key.
    private(set) var containers: [String: Entity] = [:]

    init() {
        root.name = "turntable-root"
    }

    /// Removes the containers of windows that have closed and adds one, made by `make`, for each
    /// window that has opened.
    func sync(with windows: [SpatialChatWindow], make: (SpatialChatWindow) -> Entity) {
        let open = Set(windows.map(\.agentID))
        for (agentID, container) in containers where !open.contains(agentID) {
            container.takeOffWebPages()
            container.removeFromParent()
            containers[agentID] = nil
        }
        for window in windows where containers[window.agentID] == nil {
            let container = make(window)
            root.addChild(container)
            containers[window.agentID] = container
        }
    }

    /// Poses the root and every window's container as the controller has them now.
    func apply(_ controller: SpatialTurntableController) {
        root.position = controller.turntableOrigin
        for window in controller.windows {
            apply(window, from: controller)
        }
    }

    /// A new hand sample can pose its own window immediately. The scene frame poses every
    /// window after the model has updated facing, scale, and the neighbours' peeks.
    func apply(_ window: SpatialChatWindow, from controller: SpatialTurntableController) {
        guard let container = containers[window.agentID] else { return }
        container.position = controller.drawnWindow(window).localPosition
        container.orientation = controller.drawnOrientation(window)
        container.scale = SIMD3(repeating: controller.drawnScale(window.agentID))
    }

    /// Lets go of every window's container, as the Immersive Space closes.
    func removeAll() {
        for container in containers.values { container.removeFromParent() }
        containers = [:]
    }

    /// The bar a window is dragged by, if its container has one that can be looked at and pinched.
    func dragHandle(of agentID: String) -> Entity? {
        guard let container = containers[agentID] else { return nil }
        return Self.firstDescendant(of: container) { entity in
            entity.components[SpatialDragTargetComponent.self]?.role == .chatWindow(agentID: agentID)
                && entity.components.has(InputTargetComponent.self)
                && entity.components.has(CollisionComponent.self)
        }
    }

    private static func firstDescendant(of entity: Entity, where matches: (Entity) -> Bool) -> Entity? {
        for child in entity.children {
            if matches(child) { return child }
            if let found = firstDescendant(of: child, where: matches) { return found }
        }
        return nil
    }

    /// The standard flat window bar: a pill with rounded ends that brightens when looked at.
    static func makeGrabHandle(
        name: String,
        width: Float,
        height: Float,
        role: SpatialDragTargetComponent.Role
    ) -> ModelEntity {
        let mesh = MeshResource.generatePlane(width: width, height: height, cornerRadius: height / 2)
        var material = UnlitMaterial(color: .white)
        material.blending = .transparent(opacity: .init(scale: 0.55))

        let handle = ModelEntity(mesh: mesh, materials: [material])
        handle.name = name
        // A generous hit target around the thin bar for easy look-and-pinch grabbing.
        handle.components.set(
            CollisionComponent(
                shapes: [.generateBox(size: SIMD3<Float>(width + 0.02, 0.04, 0.03))]
            )
        )
        handle.components.set(InputTargetComponent(allowedInputTypes: .all))
        handle.components.set(HoverEffectComponent(.highlight(.init(color: .white, strength: 1))))
        handle.components.set(SpatialDragTargetComponent(role: role))
        return handle
    }
}

struct GapCloserTarget: Component {
    let pair: WindowPair
}

/// Puts the layout model's gap markers on the turntable with their windows.
@MainActor
final class GapCloserEntities {
    let root = Entity()
    private var markers: [WindowPair: (entity: ModelEntity, gap: SpatialTurntableController.GapCloser)] = [:]

    func apply(_ gaps: [SpatialTurntableController.GapCloser]) {
        let pairs = Set(gaps.map(\.pair))
        for pair in Array(markers.keys) where !pairs.contains(pair) {
            markers.removeValue(forKey: pair)?.entity.removeFromParent()
        }
        for gap in gaps {
            let entity: ModelEntity
            if let old = markers[gap.pair], abs(old.gap.radius - gap.radius) < 0.002,
               abs(old.gap.gap.width - gap.gap.width) < 0.002,
               abs(old.gap.halfHeight - gap.halfHeight) < 0.002 {
                entity = old.entity
            } else {
                guard let replacement = Self.makeMarker(gap) else { continue }
                markers.removeValue(forKey: gap.pair)?.entity.removeFromParent()
                root.addChild(replacement)
                markers[gap.pair] = (replacement, gap)
                entity = replacement
            }
            entity.position = gap.center
            entity.orientation = simd_quatf(angle: -(gap.gap.start + gap.gap.end) / 2, axis: SIMD3(0, 1, 0))
        }
    }

    private static func makeMarker(_ marker: SpatialTurntableController.GapCloser) -> ModelEntity? {
        let span = marker.gap.width, radius = marker.radius, halfHeight = marker.halfHeight
        let corner = min(0.08, span * radius / 4, halfHeight / 2)
        let shoulder = span / 2 - corner / radius
        let segments = max(12, Int(ceil(2 * shoulder / 0.05)))
        // Keep the center strips broad. Sample the two rounded ends along the quarter-circle,
        // including the almost vertical part of the curve nearest the side.
        let cornerSegments = 6
        let leading = (0..<cornerSegments).map { index in
            let t = Float.pi / 2 * Float(index) / Float(cornerSegments)
            return (angle: -shoulder - corner * cos(t) / radius, y: halfHeight - corner + corner * sin(t))
        }
        let middle = (0...segments).map { index in
            (angle: shoulder * (2 * Float(index) / Float(segments) - 1), y: halfHeight)
        }
        let trailing = leading.reversed().map { (angle: -$0.angle, y: $0.y) }
        var positions: [SIMD3<Float>] = [], triangles: [UInt32] = []
        for (index, (angle, y)) in (leading + middle + trailing).enumerated() {
            positions.append(SpatialTurntableController.arcPosition(azimuth: angle, radius: radius, height: -y))
            positions.append(SpatialTurntableController.arcPosition(azimuth: angle, radius: radius, height: y))
            if index > 0 {
                let i = UInt32(2 * index)
                triangles += [i - 2, i, i - 1, i - 1, i, i + 1]
            }
        }
        var descriptor = MeshDescriptor(name: "Row gap")
        descriptor.positions = MeshBuffers.Positions(positions)
        descriptor.primitives = .triangles(triangles)
        guard let mesh = try? MeshResource.generate(from: [descriptor]) else { return nil }
        var material = UnlitMaterial(color: .cyan)
        material.faceCulling = .none
        material.blending = .transparent(opacity: .init(scale: 0.24))
        let entity = ModelEntity(mesh: mesh, materials: [material])
        // Narrow tangent boxes follow the curved hit area without reaching across the chord.
        let slices = max(1, Int(ceil(span / 0.15)))
        for slice in 0..<slices {
            let angle = span * ((Float(slice) + 0.5) / Float(slices) - 0.5)
            let target = Entity()
            target.position = SpatialTurntableController.arcPosition(azimuth: angle, radius: radius, height: 0)
            target.orientation = simd_quatf(angle: -angle, axis: SIMD3(0, 1, 0))
            target.components.set(CollisionComponent(shapes: [
                .generateBox(size: SIMD3(radius * span / Float(slices), 2 * halfHeight, 0.025))
            ]))
            target.components.set(InputTargetComponent(allowedInputTypes: .all))
            target.components.set(GapCloserTarget(pair: marker.pair))
            entity.addChild(target)
        }
        return entity
    }
}
