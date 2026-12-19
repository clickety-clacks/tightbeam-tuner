import RealityKit
import simd

/// Identifies which draggable spatial target a RealityKit grab handle controls.
struct SpatialDragTargetComponent: Component {
    enum Role: Equatable, Sendable {
        case chatWindow(agentID: String)
        case chatResize(agentID: String, corner: ChatResizeCorner)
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
        root.orientation = simd_quatf(angle: controller.turntableYaw, axis: SIMD3<Float>(0, 1, 0))
        for window in controller.windows {
            guard let container = containers[window.agentID] else { continue }
            // Where the layout model draws it, on its spring; where it is is its own business.
            container.position = controller.drawnWindow(window).localPosition
            container.orientation = controller.drawnOrientation(window)
            container.scale = SIMD3(repeating: controller.drawnScale(window.agentID))
        }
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
