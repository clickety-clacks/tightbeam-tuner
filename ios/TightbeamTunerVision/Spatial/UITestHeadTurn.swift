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
/// but for the simulator's own room. With the speed in `TUNER_UITEST_HEAD_LOOK` instead, the head turns
/// when the test asks, to each of the ways it names in turn (`UITestControls`).
struct UITestHeadTurn {
    static let start: Float = 8
    private static let speed = ["TUNER_UITEST_HEAD_TURN", "TUNER_UITEST_HEAD_LOOK"].lazy
        .compactMap { ProcessInfo.processInfo.environment[$0].flatMap(Float.init) }.first ?? 0
    private static let turnsWhenAsked = ProcessInfo.processInfo.environment["TUNER_UITEST_HEAD_LOOK"] != nil
    /// The ways still to look, in degrees to the left of where the real head faces.
    @MainActor static var looks: [Float] = []
    /// An explicitly requested test pitch, in degrees.
    @MainActor static var lookPitch: Float = 0
    @MainActor static var lookOffset: SIMD3<Float> = .zero
    @MainActor private static let room = Entity()

    private var time: Float = 0
    /// How far to the left the head is turned.
    private var degrees: Float = 0

    @MainActor
    mutating func step(deltaTime: Float) {
        time += deltaTime
        guard Self.turnsWhenAsked else {
            degrees = min(max(time - Self.start, 0) * Self.speed, 360)
            return
        }
        guard let way = Self.looks.first else { return }
        let most = Self.speed * deltaTime
        degrees += min(max(way - degrees, -most), most)
        if degrees == way { Self.looks.removeFirst() }
    }

    @MainActor
    func turned(_ head: simd_float4x4) -> simd_float4x4 {
        guard Self.speed != 0 else { return head }
        var eye = matrix_identity_float4x4
        eye.columns.3 = head.columns.3
        let yaw = simd_quatf(angle: degrees * .pi / 180, axis: SIMD3(0, 1, 0))
        let pitch = simd_quatf(angle: Self.lookPitch * .pi / 180, axis: SIMD3(1, 0, 0))
        var turn = eye * simd_float4x4(yaw * pitch) * eye.inverse
        turn.columns.3 += SIMD4(Self.lookOffset, 0)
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
