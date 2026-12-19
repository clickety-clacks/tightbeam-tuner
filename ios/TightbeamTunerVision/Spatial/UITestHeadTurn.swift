#if DEBUG
import Foundation
import RealityKit
import SwiftUI
import simd

/// Stands in for the user turning their head in a UI test, since the simulator's head keeps still.
/// Launched with `TUNER_UITEST_HEAD_TURN` set to a speed in degrees a second, to the left, the head
/// the app follows turns all the way round once, level with the floor, from `start` seconds after the
/// windows are arranged. The simulator goes on showing what is straight ahead of the real head, so
/// everything in the space turns the other way round the eye: the view is what the turned head sees,
/// but for the simulator's own room.
struct UITestHeadTurn {
    static let start: Float = 8
    private static let speed = ProcessInfo.processInfo.environment["TUNER_UITEST_HEAD_TURN"].flatMap(Float.init) ?? 0
    @MainActor private static let room = Entity()

    private var time: Float = 0

    mutating func step(deltaTime: Float) { time += deltaTime }

    @MainActor
    func turned(_ head: simd_float4x4) -> simd_float4x4 {
        guard Self.speed != 0 else { return head }
        let degrees = min(max(time - Self.start, 0) * Self.speed, 360)
        var eye = matrix_identity_float4x4
        eye.columns.3 = head.columns.3
        let turn = eye * simd_float4x4(simd_quatf(angle: degrees * .pi / 180, axis: SIMD3(0, 1, 0))) * eye.inverse
        Self.room.transform = Transform(matrix: turn.inverse)
        return turn * head
    }

    /// What the space's entities are added to: the space itself, or a room in it that turns.
    @MainActor
    struct Room {
        let content: RealityViewContent

        init(content: RealityViewContent) {
            self.content = content
            if speed != 0 { content.add(room) }
        }

        func add(_ entity: Entity) {
            if speed != 0 { room.addChild(entity) } else { content.add(entity) }
        }

        func subscribe<E: RealityKit.Event>(to event: E.Type, _ handler: @escaping (E) -> Void) -> EventSubscription {
            content.subscribe(to: event, handler)
        }
    }
}
#endif
