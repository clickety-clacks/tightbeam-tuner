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
            engine.playFromWindow(sound)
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
        let playing = engine.play(sound, on: source)
        // The source is only there to carry the sound: it goes when the sound has finished.
        Task {
            guard let playback = await playing.value else {
                source.removeFromParent()
                return
            }
            // RealityKit does not say which thread it calls this on.
            playback.completionHandler = { @Sendable in
                Task { @MainActor in source.removeFromParent() }
            }
        }
    }
}
