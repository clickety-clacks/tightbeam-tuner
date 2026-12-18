import Foundation
import RealityKit
import os

/// The low, flat holographic bonk an off-screen indicator makes when it is tapped, played from the
/// indicator's own entity so it is heard from where the indicator is.
///
/// The sound is `Sounds/IndicatorBonk.wav`, synthesized by `scripts/make_indicator_bonk.py`.
@MainActor
final class IndicatorBonk {
    static let shared = IndicatorBonk()

    private static let log = Logger(subsystem: "co.clicketyclacks.tightbeam-tuner", category: "IndicatorBonk")

    /// Stands in for playing the sound, in tests.
    private let player: ((Entity) -> Void)?
    private var loading: Task<AudioFileResource?, Never>?
    /// The sound once loaded, so a tap sounds without waiting a turn.
    private var loaded: AudioFileResource?

    init(player: ((Entity) -> Void)? = nil) {
        self.player = player
    }

    /// Plays the bonk once from `entity`, as a point source where the entity is.
    func play(on entity: Entity) {
        if let player {
            player(entity)
        } else if let loaded {
            start(loaded, on: entity)
        } else {
            Task { await playFromEntity(entity) }
        }
    }

    /// Loads the sound ahead of the first tap, so that one is not late.
    func prepare() async {
        _ = await sound()
    }

    /// Starts the bonk on `entity` and returns its playback, or nil if the sound cannot load.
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
        return entity.playAudio(resource)
    }

    private func sound() async -> AudioFileResource? {
        if let loading { return await loading.value }
        let task = Task { @MainActor () -> AudioFileResource? in
            guard let url = Bundle.main.url(forResource: "IndicatorBonk", withExtension: "wav") else {
                Self.log.error("IndicatorBonk.wav is missing from the app")
                return nil
            }
            do {
                return try await AudioFileResource(contentsOf: url, configuration: .init(loadingStrategy: .preload))
            } catch {
                Self.log.error("IndicatorBonk.wav did not load: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        loading = task
        loaded = await task.value
        return loaded
    }
}
