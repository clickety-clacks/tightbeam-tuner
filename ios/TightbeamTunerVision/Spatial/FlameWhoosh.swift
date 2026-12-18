import Foundation
import RealityKit
import os

/// The whump a chat window makes as it catches fire or its flame turns green, played from the window's own entity so it
/// is heard from where the window is, behind the user included.
///
/// The sound is `Sounds/FlameWhoosh.wav`, synthesized by `scripts/make_flame_whoosh.py`.
@MainActor
final class FlameWhoosh {
    static let shared = FlameWhoosh()

    private static let log = Logger(subsystem: "co.clicketyclacks.tightbeam-tuner", category: "FlameWhoosh")

    /// Stands in for playing the sound, in tests.
    private let player: ((Entity) -> Void)?
    private var loading: Task<AudioFileResource?, Never>?
    /// The sound once loaded, so a fire whooshes without waiting a turn.
    private var loaded: AudioFileResource?

    init(player: ((Entity) -> Void)? = nil) {
        self.player = player
    }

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

    /// Sounds the whoosh once from the entity of each window that caught fire between `old` and
    /// `new`. Returns the windows it sounded from.
    @discardableResult
    func soundIgnitions(
        from old: [String: ChatFlameState],
        to new: [String: ChatFlameState],
        windows: [String: Entity]
    ) -> [String] {
        Self.ignitedWindows(from: old, to: new).filter { agentID in
            guard let entity = windows[agentID] else { return false }
            play(on: entity)
            return true
        }
    }

    /// Plays the whoosh once from `entity`, as a point source where the entity is.
    func play(on entity: Entity) {
        if let player {
            player(entity)
        } else if let loaded {
            start(loaded, on: entity)
        } else {
            Task { await playFromEntity(entity) }
        }
    }

    /// Loads the sound ahead of the first fire, so that one is not late.
    func prepare() async {
        _ = await sound()
    }

    /// Starts the whoosh on `entity` and returns its playback, or nil if the sound cannot load.
    @discardableResult
    func playFromEntity(_ entity: Entity) async -> AudioPlaybackController? {
        guard let resource = await sound() else { return nil }
        return start(resource, on: entity)
    }

    @discardableResult
    private func start(_ resource: AudioFileResource, on entity: Entity) -> AudioPlaybackController {
        if !entity.components.has(SpatialAudioComponent.self) {
            entity.components.set(SpatialAudioComponent())
        }
        let playback = entity.playAudio(resource)
        let name = entity.name
        Self.log.notice("Flame whoosh from \(name, privacy: .public), playing: \(playback.isPlaying, privacy: .public)")
        playback.completionHandler = {
            Self.log.notice("Flame whoosh from \(name, privacy: .public) finished")
        }
        return playback
    }

    private func sound() async -> AudioFileResource? {
        if let loading { return await loading.value }
        let task = Task { @MainActor () -> AudioFileResource? in
            guard let url = Bundle.main.url(forResource: "FlameWhoosh", withExtension: "wav") else {
                Self.log.error("FlameWhoosh.wav is missing from the app")
                return nil
            }
            do {
                return try await AudioFileResource(contentsOf: url, configuration: .init(loadingStrategy: .preload))
            } catch {
                Self.log.error("FlameWhoosh.wav did not load: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        loading = task
        loaded = await task.value
        return loaded
    }
}
