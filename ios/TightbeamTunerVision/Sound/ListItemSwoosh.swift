import Foundation
import RealityKit

/// The subtle swoosh a list item makes as it flies in to its place or back out: the search
/// matches out of the search field, the arm list's rows out of the arm.
///
/// In the Immersive Space each item's swoosh plays from a source that travels the item's own
/// path on the list's entity, so it is heard moving with the item. The Shared Space has no entity
/// to carry it, so there the swoosh plays from the agent list window.
@MainActor
enum ListItemSwoosh {
    static func play(_ event: ListItemMotionEvent, engine: SoundEngine = .shared) {
        let sound: TunerSound = event.direction == .appear ? .listIn : .listOut
        guard let list = event.entity else {
            engine.playFromWindow(sound, gain: event.gain)
            return
        }
        let source = Entity()
        source.name = "list-item-swoosh"
        source.position = event.from
        list.addChild(source)
        source.move(
            to: Transform(translation: event.to),
            relativeTo: list,
            duration: event.duration,
            timingFunction: .easeOut
        )
        let playing = engine.play(sound, on: source, gain: event.gain)
        // The source is only there to carry the sound. RealityKit may never report the end of a
        // sound whose list has left the scene, so the source goes once the sound must be over:
        // twice its length leaves room for a longer take and a late start.
        Task {
            _ = await playing.value
            try? await Task.sleep(for: .seconds(sound.patch.duration * 2))
            source.removeFromParent()
        }
    }
}
