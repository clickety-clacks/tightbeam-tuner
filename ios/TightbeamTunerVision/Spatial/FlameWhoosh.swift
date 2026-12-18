import Foundation
import RealityKit
import SwiftUI
import os

/// The whoosh a chat window makes as it catches fire, played from the window's own entity so it
/// is heard from where the window is, behind the user included.
///
/// The sound is `Sounds/FlameWhoosh.wav`, synthesized by `scripts/make_flame_whoosh.py`.
@MainActor
final class FlameWhoosh {
    static let shared = FlameWhoosh()

    private static let log = Logger(subsystem: "co.clicketyclacks.tightbeam-tuner", category: "FlameWhoosh")

    /// Stands in for playing the sound, in tests.
    private let player: ((Entity) -> Void)?
    private var resource: AudioFileResource?

    init(player: ((Entity) -> Void)? = nil) {
        self.player = player
    }

    /// Whether a window going from `old` to `new` catches fire: its flame turns on from nothing,
    /// as its halo does. A burning flame changing color is not a new fire.
    static func ignites(from old: ChatFlameState, to new: ChatFlameState) -> Bool {
        old == .none && new != .none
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
        } else {
            playFromEntity(entity)
        }
    }

    /// Starts the whoosh on `entity` and returns its playback, or nil if the sound cannot load.
    @discardableResult
    func playFromEntity(_ entity: Entity) -> AudioPlaybackController? {
        guard let resource = loadResource() else { return nil }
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

    private func loadResource() -> AudioFileResource? {
        if let resource { return resource }
        guard let url = Bundle.main.url(forResource: "FlameWhoosh", withExtension: "wav") else {
            Self.log.error("FlameWhoosh.wav is missing from the app")
            return nil
        }
        do {
            let loaded = try AudioFileResource.load(contentsOf: url, inputMode: .spatial, loadingStrategy: .preload)
            resource = loaded
            return loaded
        } catch {
            Self.log.error("FlameWhoosh.wav did not load: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}

/// Sounds the whoosh from a Shared Space chat window as it catches fire, from a point at the
/// window's center, wherever the window has been put.
struct FlameWhooshWindowSource: View {
    let agentID: String
    let state: ChatFlameState

    @State private var source = Entity()

    var body: some View {
        RealityView { content in
            source.name = "chat-window-whoosh-\(agentID)"
            content.add(source)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: state) { old, new in
            guard FlameWhoosh.ignites(from: old, to: new) else { return }
            FlameWhoosh.shared.play(on: source)
        }
    }
}
