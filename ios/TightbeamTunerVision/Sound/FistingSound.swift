import Foundation
import RealityKit

/// The wind the off-screen indicators make as a fist gathers them into its ring, and again as the
/// fist opens and they go back. Every indicator in sight plays its own take from its own entity,
/// so each is heard where it is and its sound travels with it across the room.
@MainActor
struct FistingSound {
    /// An indicator fainter than this is out of sight and makes no sound.
    static let audibleOpacity: Float = 0.05

    private var isGathered = false

    /// Call every frame with whether a fist holds the ring. `indicators` gives the entities of
    /// the indicators in sight; it is read only on the frame the ring forms or lets go.
    mutating func update(
        isGathered: Bool,
        indicators: @autoclosure () -> [Entity],
        engine: SoundEngine = .shared
    ) {
        guard isGathered != self.isGathered else { return }
        self.isGathered = isGathered
        let sources = indicators()
        guard !sources.isEmpty else { return }
        // Separate takes of noise add in power: each is quieter by the square root of their
        // number, so together they are as loud as one sound, however many indicators there are.
        let gain = 1 / Double(sources.count).squareRoot()
        for source in sources {
            engine.play(isGathered ? .gather : .release, on: source, gain: gain)
        }
    }

    mutating func reset() {
        isGathered = false
    }
}
