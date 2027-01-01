import Foundation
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
        if root.position != controller.turntableOrigin { root.position = controller.turntableOrigin }
        #if DEBUG
        uiTestAsked.origin = controller.turntableOrigin
        uiTestAsked.frames += 1
        #endif
        for window in controller.windows {
            apply(window, from: controller)
        }
    }

    /// The steps a window's drawn size moves in. One step moves the edge of a chat window less than
    /// a tenth of a millimeter, well under a pixel of the display at any distance a window stands.
    static let scaleStep: Float = 1 / 4096

    /// A new hand sample can pose its own window immediately. The scene frame poses every
    /// window after the model has updated facing, scale, and the neighbours' peeks.
    ///
    /// Moving a container makes SwiftUI work through every view attached under it again, on the
    /// main thread, and the head's direction sizes every window, so a head that is never quite
    /// still would move them all every frame. A container is therefore moved only when its pose
    /// has changed, and its size only a step at a time.
    func apply(_ window: SpatialChatWindow, from controller: SpatialTurntableController) {
        guard let container = containers[window.agentID] else { return }
        let scale = (controller.drawnScale(window.agentID) / Self.scaleStep).rounded() * Self.scaleStep
        let pose = Transform(
            scale: SIMD3(repeating: scale),
            rotation: controller.drawnOrientation(window),
            translation: controller.drawnWindow(window).localPosition
        )
        if container.transform != pose { container.transform = pose }
        #if DEBUG
        uiTestAsked.windows[window.agentID] = Transform(
            scale: SIMD3(repeating: controller.drawnScale(window.agentID)), rotation: pose.rotation, translation: pose.translation
        )
        #endif
    }

    #if DEBUG
    /// For UI tests: the pose the controller last asked of the root and of each window, with the
    /// window's size before it is stepped, and how many scene frames have posed them.
    private var uiTestAsked = (origin: SIMD3<Float>?.none, windows: [String: Transform](), frames: 0)

    /// For UI tests: how many scene frames have posed the windows.
    var uiTestFrames: Int { uiTestAsked.frames }

    /// For UI tests: how far each window's container, as RealityKit has it, is from the pose the
    /// controller last asked of it: in meters, as a share of the window's size, and in radians.
    func uiTestGaps() -> [String: [Double]] {
        let rootGap = uiTestAsked.origin.map { simd_distance(root.position, $0) } ?? 0
        return containers.reduce(into: [:]) { gaps, entry in
            guard let asked = uiTestAsked.windows[entry.key] else { return }
            let drawn = entry.value.transform
            let turn = min(1, abs(simd_dot(drawn.rotation.normalized.vector, asked.rotation.normalized.vector)))
            gaps[entry.key] = [
                Double(max(rootGap, simd_distance(drawn.translation, asked.translation))),
                Double(simd_reduce_max(simd_abs(drawn.scale - asked.scale))),
                Double(2 * acos(turn)),
            ]
        }
    }
    #endif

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
        let collider: ShapeResource
        if case .chatWindow = role {
            collider = ChatWindowControlLayout.collider(ChatWindowControlLayout.barTarget)
        } else {
            collider = .generateBox(size: SIMD3<Float>(width + 0.02, 0.04, 0.03))
        }
        handle.components.set(CollisionComponent(shapes: [collider]))
        handle.components.set(InputTargetComponent(allowedInputTypes: .all))
        handle.components.set(HoverEffectComponent(.highlight(.init(color: .white, strength: 1))))
        handle.components.set(SpatialDragTargetComponent(role: role))
        return handle
    }
}

struct GapCloserTarget: Component {
    let marker: SpatialTurntableController.RowMarker.ID
}

/// One gesture owns both actions, so an interrupted or completed hold cannot close a gap.
struct RowMarkerPress {
    typealias ID = SpatialTurntableController.RowMarker.ID
    enum Action: Equatable { case close(WindowPair), tile(ID) }
    static let growthDelay: TimeInterval = 0.18
    let marker: ID
    let began: TimeInterval
    private(set) var consumed = false

    init(marker: ID, began: TimeInterval) {
        self.marker = marker
        self.began = began
    }

    func growth(at time: TimeInterval) -> Float? {
        guard !consumed, case .gap = marker, time - began >= Self.growthDelay else { return nil }
        return min(1, Float((time - began - Self.growthDelay) / (IndicatorPinchHold.holdDuration - Self.growthDelay)))
    }

    mutating func advance(at time: TimeInterval, matching shown: ID?) -> Action? {
        guard !consumed else { return nil }
        guard shown == marker else { consumed = true; return nil }
        guard case .gap = marker, time - began >= IndicatorPinchHold.holdDuration else { return nil }
        consumed = true
        return .tile(marker)
    }

    mutating func release(at time: TimeInterval, matching shown: ID?) -> Action? {
        guard !consumed, shown == marker else { return nil }
        defer { consumed = true }
        switch marker {
        case .edge: return .tile(marker)
        case .gap(let pair): return time - began < Self.growthDelay ? .close(pair) : nil
        }
    }
}

/// Puts the layout model's gap markers on the turntable with their windows.
@MainActor
final class GapCloserEntities {
    typealias RowMarker = SpatialTurntableController.RowMarker
    let root = Entity()
    private struct Marker {
        let root: Entity
        let border: ModelEntity?
        let label: Label?
        let tile: Label?
        let surface: SpatialTurntableController.RowMarkerSurface
        let dots: [SIMD2<Float>]
        var covered: Set<Int> = []
        var opacity: Float
        var velocity: Float = 0
    }

    private var markers: [RowMarker.ID: Marker] = [:]
    private(set) var visibleID: RowMarker.ID?
    var visiblePair: WindowPair? {
        if case .gap(let pair) = visibleID { return pair }
        return nil
    }
    private var pop: (id: RowMarker.ID, elapsed: Float)?
    private static let popDuration: Float = 0.22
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
        present(gaps.first.map(RowMarker.gap), eye: eye, peeks: peeks)
    }

    func clear() {
        for marker in markers.values { marker.root.removeFromParent() }
        markers.removeAll()
        visibleID = nil
        pop = nil
    }

    func popTile(_ id: RowMarker.ID) {
        pop = (id, 0)
    }

    func present(
        _ selected: RowMarker?, eye: SIMD3<Float>, peeks: [WindowQuad],
        growth: Float? = nil, deltaTime: Float = 0
    ) {
        visibleID = selected?.id
        if let active = pop {
            pop = active.elapsed + deltaTime < Self.popDuration ? (active.id, active.elapsed + deltaTime) : nil
        }
        if let selected {
            let surface = selected.surface
            let matches = markers[selected.id].map {
                abs($0.surface.radius - surface.radius) < 0.002
                    && abs($0.surface.border.width - surface.border.width) < 0.002
                    && abs($0.surface.halfHeight - surface.halfHeight) < 0.002
            } ?? false
            if !matches {
                markers.removeValue(forKey: selected.id)?.root.removeFromParent()
                if let marker = Self.makeMarker(selected) {
                    markers[selected.id] = marker
                    root.addChild(marker.root)
                } else {
                    visibleID = nil
                }
            }
            markers[selected.id]?.root.position = surface.center
            let middle = (surface.border.start + surface.border.end) / 2
            markers[selected.id]?.root.orientation = simd_quatf(angle: -middle, axis: SIMD3(0, 1, 0))
        }
        for id in Array(markers.keys) {
            guard var marker = markers[id] else { continue }
            let current = id == visibleID
            let popping = pop.flatMap { $0.id == id ? $0.elapsed / Self.popDuration : nil }
            if marker.border == nil {
                LayoutSpring.step(&marker.opacity, &marker.velocity, toward: current ? 1 : 0,
                                  omega: 24, deltaTime: deltaTime)
            } else {
                marker.opacity = current ? 1 : 0
            }
            let opacity = popping.map { 1 - $0 } ?? min(max(marker.opacity, 0), 1)
            if !current, opacity < 0.01 {
                markers.removeValue(forKey: id)?.root.removeFromParent()
                continue
            }
            marker.root.components.set(OpacityComponent(opacity: opacity))
            for target in marker.root.children where target.components.has(GapCloserTarget.self) {
                target.isEnabled = current && popping == nil
            }
            let center = marker.root.position, turn = marker.root.orientation, radius = marker.surface.radius
            let tileScale = popping.map { 1 + 0.36 * sin(.pi * $0) }
                ?? (current ? growth : nil).map { 0.45 + 0.55 * $0 }
            if let label = marker.label {
                label.entity.isEnabled = tileScale == nil && !Self.centerIsCovered(
                    label.halfSize, at: center, turned: turn, radius: radius, eye: eye, peeks: peeks
                )
            }
            if let tile = marker.tile {
                let scale = tileScale ?? 1
                tile.entity.isEnabled = (marker.border == nil || tileScale != nil) && !Self.centerIsCovered(
                    tile.halfSize * scale, at: center, turned: turn, radius: radius, eye: eye, peeks: peeks
                )
                tile.entity.scale = SIMD3(repeating: scale)
                tile.entity.position.z = (scale - 1) * radius
            }

            // Give a peeking panel priority in projection, even if its real radius is larger.
            // The marker stays on its own circle and the exposed dots remain in place.
            let covered = peeks.isEmpty ? Set<Int>() : Set(marker.dots.indices.filter { index in
                let dot = marker.dots[index]
                let local = SpatialTurntableController.arcPosition(azimuth: dot.x / radius, radius: radius, height: dot.y)
                let ray = center + turn.act(local) - eye
                return peeks.contains { $0.hitDistance(from: eye, along: ray) != nil }
            })
            if let border = marker.border, covered != marker.covered {
                let mesh = Self.borderMesh(marker.dots, radius: radius, excluding: covered)
                if let mesh { border.model?.mesh = mesh }
                border.isEnabled = mesh != nil
                marker.covered = covered
            }
            markers[id] = marker
        }
    }

    private static func makeMarker(_ marker: RowMarker) -> Marker? {
        let surface = marker.surface
        let span = surface.border.width, radius = surface.radius, halfHeight = surface.halfHeight
        guard surface.halfWidth > stroke / 2, halfHeight > stroke / 2 else { return nil }
        var material = UnlitMaterial(color: .white)
        material.faceCulling = .none
        material.writesDepth = false
        let root = Entity()
        var dots: [SIMD2<Float>] = []
        var border: ModelEntity?
        var label: Label?
        if case .gap(let gap) = marker {
            dots = borderDots(halfWidth: gap.halfWidth - stroke / 2, halfHeight: halfHeight - stroke / 2,
                              corner: max(0, gap.cornerRadius - stroke / 2))
            guard let mesh = borderMesh(dots, radius: radius, excluding: []) else { return nil }
            let outline = ModelEntity(mesh: mesh, materials: [material])
            root.addChild(outline)
            border = outline
            label = makeLabel(for: gap, material: material)
            if let label { root.addChild(label.entity) }
        }
        let tile = makeTile(for: surface, material: material)
        if let tile { root.addChild(tile.entity) }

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
            target.components.set(GapCloserTarget(marker: marker.id))
            root.addChild(target)
        }
        return Marker(root: root, border: border, label: label, tile: tile, surface: surface, dots: dots,
                      opacity: border == nil ? 0 : 1)
    }

    private static func makeTile(
        for surface: SpatialTurntableController.RowMarkerSurface, material: UnlitMaterial
    ) -> Label? {
        let width = min(surface.halfWidth * 1.72, surface.halfHeight * 2)
        let box = width * 0.26, spacing = width * 0.34
        let line = min(stroke, box / 4)
        var vertices: [SIMD3<Float>] = [], indices: [UInt32] = []
        func strip(_ x: Float, _ y: Float, _ w: Float, _ h: Float) {
            let steps = max(1, Int(ceil(w / 0.02)))
            let base = UInt32(vertices.count)
            for step in 0...steps {
                let u = (x + w * Float(step) / Float(steps)) / surface.radius
                vertices.append(SpatialTurntableController.arcPosition(azimuth: u, radius: surface.radius, height: y))
                vertices.append(SpatialTurntableController.arcPosition(azimuth: u, radius: surface.radius, height: y + h))
                if step > 0 {
                    let i = base + UInt32(2 * step)
                    indices += [i - 2, i, i - 1, i, i + 1, i - 1]
                }
            }
        }
        for column in -1...1 {
            let x = Float(column) * spacing - box / 2
            let h = width * (column == 0 ? 0.72 : 0.55)
            strip(x, -h / 2, box, line)
            strip(x, h / 2 - line, box, line)
            strip(x, -h / 2 + line, line, h - 2 * line)
            strip(x + box - line, -h / 2 + line, line, h - 2 * line)
        }
        var mesh = MeshDescriptor(name: "Tile row icon")
        mesh.positions = MeshBuffers.Positions(vertices)
        mesh.primitives = .triangles(indices)
        guard let resource = try? MeshResource.generate(from: [mesh]) else { return nil }
        let tile = ModelEntity(mesh: resource, materials: [material])
        tile.name = "tile-row-marker-icon"
        return Label(entity: tile, halfSize: SIMD2(width / 2, width * 0.36))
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

    private static func centerIsCovered(
        _ halfSize: SIMD2<Float>, at center: SIMD3<Float>, turned turn: simd_quatf, radius: Float,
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
                               halfWidth: halfSize.x * stretch, halfHeight: halfSize.y * stretch)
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
