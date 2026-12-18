import Foundation
import RealityKit

/// When a chat window whumps: as it catches fire, and as its flame turns green. The whump plays
/// from the window's own entity, so it is heard from where the window is, behind the user included.
@MainActor
enum FlameWhoosh {
    /// Whether a window going from `old` to `new` sounds: its flame turns on from nothing, as its
    /// halo does, or its working flame turns green as the agent answers.
    static func ignites(from old: ChatFlameState, to new: ChatFlameState) -> Bool {
        (old == .none && new != .none) || (old == .working && new == .answered)
    }

    /// The windows that caught fire between two readings of the open windows' flames. A window
    /// that was not open before appears already burning, as its halo does, so it is not one.
    static func ignitedWindows(
        from old: [String: ChatFlameState],
        to new: [String: ChatFlameState]
    ) -> [String] {
        new.compactMap { agentID, state in
            guard let previous = old[agentID], ignites(from: previous, to: state) else { return nil }
            return agentID
        }
        .sorted()
    }

    /// Sounds the whump once from the entity of each window that caught fire between `old` and
    /// `new`. Returns the windows it sounded from.
    @discardableResult
    static func soundIgnitions(
        from old: [String: ChatFlameState],
        to new: [String: ChatFlameState],
        windows: [String: Entity],
        engine: SoundEngine = .shared
    ) -> [String] {
        ignitedWindows(from: old, to: new).filter { agentID in
            guard let entity = windows[agentID] else { return false }
            engine.play(.flameWhump, on: entity)
            return true
        }
    }
}
