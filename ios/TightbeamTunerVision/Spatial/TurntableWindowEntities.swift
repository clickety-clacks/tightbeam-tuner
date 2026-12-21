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
    private struct Marker {
        let root: Entity
        let border: ModelEntity
        let label: Label?
        let gap: SpatialTurntableController.GapCloser
        let dots: [SIMD2<Float>]
        var covered: Set<Int> = []
    }

    private var markers: [WindowPair: Marker] = [:]
    var visiblePair: WindowPair? { markers.keys.first }
    private static let stroke = ChatWindowControlLayout.strokeWidth
    private static let labelPadding: Float = 0.035
    private static let minimumLetterHeight: Float = 0.04
    private static let labelMesh = MeshResource.generateText(
        "collapse", extrusionDepth: 0.001, font: .systemFont(ofSize: 1, weight: .semibold)
    )

    private struct Label {
        let entity: ModelEntity
        let halfSize: SIMD2<Float>
    }

    func apply(_ gaps: [SpatialTurntableController.GapCloser], eye: SIMD3<Float> = .zero, peeks: [WindowQuad] = []) {
        let drawable = gaps.filter { $0.border.width * $0.radius > Self.stroke && 2 * $0.halfHeight > Self.stroke }
        let pairs = Set(drawable.map(\.pair))
        for pair in Array(markers.keys) where !pairs.contains(pair) {
            markers.removeValue(forKey: pair)?.root.removeFromParent()
        }
        for gap in drawable {
            var marker: Marker
            if let old = markers[gap.pair], abs(old.gap.radius - gap.radius) < 0.002,
               abs(old.gap.border.width - gap.border.width) < 0.002,
               abs(old.gap.halfHeight - gap.halfHeight) < 0.002 {
                marker = old
            } else {
                markers.removeValue(forKey: gap.pair)?.root.removeFromParent()
                guard let replacement = Self.makeMarker(gap) else { continue }
                marker = replacement
                root.addChild(marker.root)
            }
            let middle = (gap.border.start + gap.border.end) / 2
            let turn = simd_quatf(angle: -middle, axis: SIMD3(0, 1, 0))
            marker.root.position = gap.center
            marker.root.orientation = turn
            if let label = marker.label {
                label.entity.isEnabled = !Self.labelIsCovered(label, at: gap.center, turned: turn,
                                                             radius: marker.gap.radius, eye: eye, peeks: peeks)
            }

            // Give a peeking panel priority in projection, even if its real radius is larger.
            // The marker stays on its own circle and the exposed dots remain in place.
            let radius = marker.gap.radius
            let covered = peeks.isEmpty ? Set<Int>() : Set(marker.dots.indices.filter { index in
                let dot = marker.dots[index]
                let local = SpatialTurntableController.arcPosition(azimuth: dot.x / radius, radius: radius, height: dot.y)
                let ray = gap.center + turn.act(local) - eye
                return peeks.contains { $0.hitDistance(from: eye, along: ray) != nil }
            })
            if covered != marker.covered {
                let mesh = Self.borderMesh(marker.dots, radius: radius, excluding: covered)
                if let mesh { marker.border.model?.mesh = mesh }
                marker.border.isEnabled = mesh != nil
                marker.covered = covered
            }
            markers[gap.pair] = marker
        }
    }

    private static func makeMarker(_ gap: SpatialTurntableController.GapCloser) -> Marker? {
        let span = gap.border.width, radius = gap.radius, halfHeight = gap.halfHeight
        let dots = borderDots(halfWidth: gap.halfWidth - stroke / 2, halfHeight: halfHeight - stroke / 2,
                              corner: max(0, gap.cornerRadius - stroke / 2))
        var material = UnlitMaterial(color: .white)
        material.faceCulling = .none
        material.writesDepth = false
        guard let mesh = borderMesh(dots, radius: radius, excluding: []) else { return nil }
        let border = ModelEntity(mesh: mesh, materials: [material])
        let root = Entity()
        root.addChild(border)
        let label = makeLabel(for: gap, material: material)
        if let label { root.addChild(label.entity) }

        // The text has no input target. The existing tangent collision targets handle the tap.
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
            target.components.set(GapCloserTarget(pair: gap.pair))
            root.addChild(target)
        }
        return Marker(root: root, border: border, label: label, gap: gap, dots: dots)
    }

    private static func makeLabel(for gap: SpatialTurntableController.GapCloser, material: UnlitMaterial) -> Label? {
        // Fit the flat text within the arc's chord, leaving room between the glyphs and dots.
        let width = 2 * gap.radius * sin(min(gap.border.width / 2, .pi / 2))
        let usable = SIMD2(width, 2 * gap.halfHeight) - 2 * labelPadding
        let bounds = labelMesh.bounds
        let size = SIMD2(bounds.extents.x, bounds.extents.y)
        let scale = min(usable.x / size.x, usable.y / size.y)
        guard size.y * scale >= minimumLetterHeight else { return nil }

        let label = ModelEntity(mesh: labelMesh, materials: [material])
        label.name = "gap-closer-label"
        label.scale = SIMD3(repeating: scale)
        label.position = SIMD3(0, 0, -gap.radius) - bounds.center * scale
        return Label(entity: label, halfSize: size * scale / 2)
    }

    private static func labelIsCovered(
        _ label: Label, at center: SIMD3<Float>, turned turn: simd_quatf, radius: Float,
        eye: SIMD3<Float>, peeks: [WindowQuad]
    ) -> Bool {
        guard !peeks.isEmpty else { return false }
        let offset = center + turn.act(SIMD3(0, 0, -radius)) - eye
        let right = turn.act(SIMD3(1, 0, 0)), up = SIMD3<Float>(0, 1, 0)
        let normal = simd_cross(right, up)
        let depth = simd_dot(offset, normal)
        guard abs(depth) > 1e-7 else { return false }
        // As for the dots, a peek wins in projection at any radius. Move the text's
        // bounds back along the same rays for the overlap check, keeping the entity fixed.
        let furthest = peeks.flatMap(\.corners).map { simd_dot($0 - eye, normal) / depth }.max() ?? 1
        let stretch = max(1, furthest)
        let panel = WindowQuad(center: eye + offset * stretch, right: right, up: up,
                               halfWidth: label.halfSize.x * stretch, halfHeight: label.halfSize.y * stretch)
        return peeks.contains { WindowOcclusion.covers($0, panel, from: eye) }
    }

    /// Evenly spaced dots on the rounded rectangle in unrolled arc length and height.
    private static func borderDots(halfWidth: Float, halfHeight: Float, corner: Float) -> [SIMD2<Float>] {
        let x = halfWidth - corner, y = halfHeight - corner
        let corners = [SIMD2(x, y), SIMD2(-x, y), SIMD2(-x, -y), SIMD2(x, -y)]
        let path = corners.enumerated().flatMap { index, middle in
            (0...6).map { step in
                let angle = (Float(index) + Float(step) / 6) * .pi / 2
                return middle + corner * SIMD2(cos(angle), sin(angle))
            }
        }
        let segments = zip(path, path.dropFirst() + path.prefix(1)).map { ($0, $1, simd_distance($0, $1)) }
        let length = segments.reduce(Float(0)) { $0 + $1.2 }
        let count = max(1, Int((length / (2 * stroke)).rounded()))
        let spacing = length / Float(count)
        var passed: Float = 0
        var next: Float = 0
        var dots: [SIMD2<Float>] = []
        for (from, to, distance) in segments {
            while dots.count < count, next < passed + distance {
                dots.append(from + (to - from) * ((next - passed) / distance))
                next = Float(dots.count) * spacing
            }
            passed += distance
        }
        return dots
    }

    private static func borderMesh(_ dots: [SIMD2<Float>], radius: Float, excluding covered: Set<Int>) -> MeshResource? {
        let sides = 8
        var positions: [SIMD3<Float>] = [], triangles: [UInt32] = []
        func project(_ point: SIMD2<Float>) -> SIMD3<Float> {
            SpatialTurntableController.arcPosition(azimuth: point.x / radius, radius: radius, height: point.y)
        }
        for (index, dot) in dots.enumerated() where !covered.contains(index) {
            let center = UInt32(positions.count)
            positions.append(project(dot))
            for vertex in 0..<sides {
                let t = 2 * Float.pi * Float(vertex) / Float(sides)
                positions.append(project(dot + stroke / 2 * SIMD2(cos(t), sin(t))))
                triangles += [center, center + 1 + UInt32(vertex), center + 1 + UInt32((vertex + 1) % sides)]
            }
        }
        guard !positions.isEmpty else { return nil }
        var descriptor = MeshDescriptor(name: "Dotted row gap")
        descriptor.positions = MeshBuffers.Positions(positions)
        descriptor.primitives = .triangles(triangles)
        return try? MeshResource.generate(from: [descriptor])
    }
}
