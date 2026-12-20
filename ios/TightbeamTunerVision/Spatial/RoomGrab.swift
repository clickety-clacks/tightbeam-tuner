import RealityKit
import SwiftUI
import simd

/// Things in the Immersive Space, other than windows, that a hand can pinch and move in 3D. Each
/// has a gesture of its own, so two hands can move two things at once. While one is held
/// (`isHolding`), closed hands neither turn the windows nor gather the indicators.
@MainActor
final class RoomGrab {
    static let shared = RoomGrab()

    enum Phase {
        case began
        /// Where the hand has the entity now, in its parent's space.
        case moved(to: SIMD3<Float>)
        case ended
    }

    /// How far from the middle of a small thing it can be taken, in meters.
    static let smallestReach: Float = 0.02

    private struct Hold {
        let entity: Entity
        /// Where the hand and the entity were when it was taken, in the entity's parent's space.
        let hand: SIMD3<Float>
        let place: SIMD3<Float>
        let onGrab: (Phase) -> Void
    }

    private var holds: [Entity.ID: Hold] = [:]

    var isHolding: Bool { !holds.isEmpty }

    func isHolding(_ entity: Entity) -> Bool { holds[entity.id] != nil }

    /// Lets a hand take `entity` by `shapes`, which are in the entity's own space, and lights it up
    /// while it is looked at.
    func makeGrabbable(_ entity: Entity, shapes: [ShapeResource], onGrab: @escaping (Phase) -> Void) {
        entity.components.set(CollisionComponent(shapes: shapes))
        guard !entity.components.has(GestureComponent.self) else { return }
        entity.components.set(InputTargetComponent(allowedInputTypes: .all))
        entity.components.set(HoverEffectComponent(.highlight(.init(color: .white, strength: 1))))
        entity.components.set(GestureComponent(
            // In the room's space: the entity's own moves with the hand.
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .targetedToAnyEntity()
                .onChanged { [weak self, weak entity] value in
                    guard let entity else { return }
                    self?.move(entity, hand: value.convert(value.location3D, from: .global, to: .scene), onGrab: onGrab)
                }
                .onEnded { [weak self, weak entity] _ in
                    guard let entity else { return }
                    self?.letGo(entity)
                }
        ))
    }

    /// Takes away what `makeGrabbable` gave `entity`.
    func release(_ entity: Entity) {
        letGo(entity)
        entity.components.remove(GestureComponent.self)
        entity.components.remove(HoverEffectComponent.self)
        entity.components.remove(InputTargetComponent.self)
        entity.components.remove(CollisionComponent.self)
    }

    /// Lets go of everything, as the Immersive Space closes.
    func letGoOfAll() {
        for hold in Array(holds.values) { letGo(hold.entity) }
    }

    private func move(_ entity: Entity, hand: SIMD3<Float>, onGrab: @escaping (Phase) -> Void) {
        guard let parent = entity.parent else { return }
        let hand = parent.convert(position: hand, from: nil)
        if holds[entity.id] == nil {
            holds[entity.id] = Hold(entity: entity, hand: hand, place: entity.position, onGrab: onGrab)
            onGrab(.began)
        }
        guard let hold = holds[entity.id] else { return }
        onGrab(.moved(to: hold.place + hand - hold.hand))
    }

    func letGo(_ entity: Entity) {
        guard let hold = holds.removeValue(forKey: entity.id) else { return }
        hold.onGrab(.ended)
    }

    #if DEBUG
    /// Moves `entity` by `distance` over `seconds` as a pinch would, for a UI test: the simulator
    /// has no hands.
    func uiTestDrag(_ entity: Entity, by distance: SIMD3<Float>, seconds: Float, onGrab: @escaping (Phase) -> Void) async {
        guard let parent = entity.parent else { return }
        let start = entity.position
        let steps = max(1, Int(seconds * 90))
        for step in 0...steps {
            let part = Float(step) / Float(steps)
            let eased = part * part * (3 - 2 * part)
            move(entity, hand: parent.convert(position: start + distance * eased, to: nil), onGrab: onGrab)
            try? await Task.sleep(for: .seconds(1.0 / 90))
        }
        letGo(entity)
    }
    #endif
}
