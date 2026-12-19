import RealityKit
import SwiftUI
import simd

/// What lets a window be dragged from anywhere on it while a fist gathers the indicators: an
/// invisible surface just in front of the window, its title and its name badge that takes every
/// pinch there as a pinch on the window's bar, so nothing under it is pressed, scrolled, selected
/// or typed into. The bar, its buttons and the resize corners stay in front of it.
///
/// It belongs to the window's container, so it moves with the window. A pinch lasts only as long as
/// what it landed on, so a window being dragged keeps its surface until the pinch ends, even if the
/// fist opens first.
@MainActor
final class GatherGrabSurface {
    /// How far the surface stands in front of what it covers: only just, so an indicator in front of
    /// the window always takes its own pinch.
    private static let front: Float = 0.002

    private let window = Entity()
    private let badge = Entity()
    private var coveredWindow: (size: SIMD2<Float>, title: (lower: SIMD2<Float>, upper: SIMD2<Float>))?
    private var coveredBadge: BoundingBox?

    init(agentID: String, container: Entity) {
        for (entity, name) in [(window, "gather-grab-window-"), (badge, "gather-grab-badge-")] {
            entity.name = name + agentID
            entity.isEnabled = false
            entity.components.set(InputTargetComponent(allowedInputTypes: .all))
            entity.components.set(SpatialDragTargetComponent(role: .chatWindow(agentID: agentID)))
            container.addChild(entity)
        }
    }

    /// Covers a window of `size` meters, its `title`, which floats `titleFront` in front of it, and,
    /// when it is shown, its name badge during a gather, and uncovers them after it. While the
    /// window `isDragged`, nothing changes.
    func update(
        isGathering: Bool,
        isDragged: Bool,
        size: SIMD2<Float>,
        title: (lower: SIMD2<Float>, upper: SIMD2<Float>),
        titleFront: Float,
        badge shownBadge: Entity?
    ) {
        guard !isDragged else { return }
        window.isEnabled = isGathering
        badge.isEnabled = isGathering && shownBadge != nil
        guard isGathering else { return }

        if coveredWindow.map({ $0.size != size || $0.title != title }) ?? true {
            window.components.set(CollisionComponent(shapes: [
                Self.box(-size / 2, size / 2, front: Self.front),
                Self.box(title.lower, title.upper, front: titleFront + Self.front),
            ]))
            coveredWindow = (size, title)
        }
        // A badge has no size until it has been drawn.
        if let shownBadge, let bounds = shownBadge.components[ViewAttachmentComponent.self]?.bounds, !bounds.isEmpty {
            if coveredBadge != bounds {
                badge.components.set(CollisionComponent(shapes: [
                    Self.box(SIMD2(bounds.min.x, bounds.min.y), SIMD2(bounds.max.x, bounds.max.y), front: Self.front)
                ]))
                coveredBadge = bounds
            }
            badge.setTransformMatrix(shownBadge.transformMatrix(relativeTo: nil), relativeTo: nil)
        }
    }

    /// A slab from the plane facing +Z out to `front`.
    private static func box(_ lower: SIMD2<Float>, _ upper: SIMD2<Float>, front: Float) -> ShapeResource {
        let size = simd_max(upper - lower, SIMD2(repeating: 0.001))
        let center = (lower + upper) / 2
        return .generateBox(size: SIMD3(size.x, size.y, front))
            .offsetBy(translation: SIMD3(center.x, center.y, front / 2))
    }
}
