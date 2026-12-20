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
    /// How far the hand moves before the window goes with it, in meters, so a pinch that only
    /// misses an indicator does nothing to the window behind it.
    static let pickUpDistance: Float = 0.01
    private static let namePrefix = "gather-grab-"

    private let window = Entity()
    private let badge = Entity()
    private var coveredWindow: (size: SIMD2<Float>, title: (lower: SIMD2<Float>, upper: SIMD2<Float>), leadingReach: Float)?
    private var coveredBadge: SIMD2<Float>?

    init(agentID: String, container: Entity) {
        for (entity, name) in [(window, "window-"), (badge, "badge-")] {
            entity.name = Self.namePrefix + name + agentID
            entity.isEnabled = false
            entity.components.set(InputTargetComponent(allowedInputTypes: .all))
            entity.components.set(SpatialDragTargetComponent(role: .chatWindow(agentID: agentID)))
            container.addChild(entity)
        }
    }

    static func isSurface(_ entity: Entity) -> Bool { entity.name.hasPrefix(namePrefix) }

    /// Covers a window of `size` meters, its `title`, which floats `titleFront` in front of it, what
    /// stands beside it as far in front, up to `leadingReach` off its leading edge, and,
    /// when it is shown, its name badge during a gather, and uncovers them after it. While the
    /// window `isDragged`, nothing changes.
    func update(
        isGathering: Bool,
        isDragged: Bool,
        size: SIMD2<Float>,
        title: (lower: SIMD2<Float>, upper: SIMD2<Float>),
        leadingReach: Float,
        titleFront: Float,
        badge shownBadge: (entity: Entity, size: SIMD2<Float>)?
    ) {
        guard !isDragged else { return }
        window.isEnabled = isGathering
        badge.isEnabled = isGathering && shownBadge != nil
        guard isGathering else { return }

        if coveredWindow.map({ $0.size != size || $0.title != title || $0.leadingReach != leadingReach }) ?? true {
            var shapes = [
                Self.box(-size / 2, size / 2, front: Self.front),
                Self.box(title.lower, title.upper, front: titleFront + Self.front),
            ]
            if leadingReach > 0 {
                shapes.append(Self.box(
                    SIMD2(-size.x / 2 - leadingReach, -size.y / 2), SIMD2(-size.x / 2, size.y / 2), front: titleFront + Self.front
                ))
            }
            window.components.set(CollisionComponent(shapes: shapes))
            coveredWindow = (size, title, leadingReach)
        }
        if let shownBadge {
            if coveredBadge != shownBadge.size {
                badge.components.set(CollisionComponent(shapes: [
                    Self.box(-shownBadge.size / 2, shownBadge.size / 2, front: Self.front)
                ]))
                coveredBadge = shownBadge.size
            }
            badge.setTransformMatrix(shownBadge.entity.transformMatrix(relativeTo: nil), relativeTo: nil)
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
