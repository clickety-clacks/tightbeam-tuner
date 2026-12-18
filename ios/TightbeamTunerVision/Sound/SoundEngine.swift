import AVFoundation
import RealityKit
import os

/// Plays the app's sounds. Each play synthesizes a new take of the sound and plays it from an
/// entity, so it is heard from where the entity is and travels with the entity as it moves.
///
/// A take is rendered whole into a buffer just before it plays, and RealityKit plays the buffer as
/// spatial audio (`AudioBufferResource`). RealityKit can also stream from a render callback
/// (`AudioGeneratorController`), but that callback runs on the real-time audio thread, where Swift
/// may not allocate or lock, and what it produced could not be rendered again for a test or a
/// listening file. The sounds are a second or less and take about a millisecond to render, so a
/// buffer costs nothing a listener can notice, and the same seed always renders the same take.
@MainActor
final class SoundEngine {
    static let shared = SoundEngine()

    private static let log = Logger(subsystem: "co.clicketyclacks.tightbeam-tuner", category: "SoundEngine")

    /// Stands in for playing a sound, in tests. The entity is nil for a sound played from the
    /// app's window.
    private let output: ((TunerSound, Entity?, Double) -> Void)?
    private var seeds = SystemRandomNumberGenerator()
    /// Sounds playing from the app's window, kept until they finish.
    private var windowPlayers: [AVAudioPlayer] = []
    /// Window sounds play over the user's music. The system's default category would stop it.
    private lazy var mixesWithOtherAudio: Void = {
        do {
            try AVAudioSession.sharedInstance().setCategory(.ambient)
        } catch {
            Self.log.error("Could not mix with other audio: \(error.localizedDescription, privacy: .public)")
        }
    }()

    init(output: ((TunerSound, Entity?, Double) -> Void)? = nil) {
        self.output = output
    }

    /// Plays a new take of `sound` once from `entity`, as a point source that stays on the entity.
    /// `gain` scales it, for a source that is one of several sounding together. The task gives
    /// the playback once the take has been rendered and has started.
    @discardableResult
    func play(_ sound: TunerSound, on entity: Entity, gain: Double = 1) -> Task<AudioPlaybackController?, Never> {
        if let output {
            output(sound, entity, gain)
            return Task { nil }
        }
        let seed = seeds.next()
        return Task {
            let samples = await Task.detached(priority: .userInitiated) {
                SoundSynth.render(sound.patch, seed: seed, gain: gain)
            }.value
            return start(samples, of: sound, on: entity)
        }
    }

    /// Plays a new take of `sound` once with no entity to play it from, as in the Shared Space:
    /// the system places it at the app's window.
    @discardableResult
    func playFromWindow(_ sound: TunerSound, gain: Double = 1) -> Task<AVAudioPlayer?, Never> {
        if let output {
            output(sound, nil, gain)
            return Task { nil }
        }
        let seed = seeds.next()
        return Task {
            let file = await Task.detached(priority: .userInitiated) {
                SoundSynth.wav(SoundSynth.render(sound.patch, seed: seed, gain: gain))
            }.value
            _ = mixesWithOtherAudio
            do {
                let player = try AVAudioPlayer(data: file, fileTypeHint: AVFileType.wav.rawValue)
                windowPlayers.removeAll { !$0.isPlaying }
                windowPlayers.append(player)
                player.play()
                return player
            } catch {
                Self.log.error("\(sound.rawValue, privacy: .public) did not play: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
    }

    /// A new take of `sound`, as the buffer a play of it would play.
    func take(of sound: TunerSound, gain: Double = 1) -> AVAudioPCMBuffer? {
        Self.buffer(SoundSynth.render(sound.patch, seed: seeds.next(), gain: gain))
    }

    /// Mono, as spatial audio plays a source from a point.
    static func buffer(_ samples: [Float]) -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: SoundSynth.sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        samples.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            channel.update(from: base, count: samples.count)
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        return buffer
    }

    private func start(_ samples: [Float], of sound: TunerSound, on entity: Entity) -> AudioPlaybackController? {
        guard let buffer = Self.buffer(samples) else {
            Self.log.error("No buffer for \(sound.rawValue, privacy: .public)")
            return nil
        }
        do {
            let resource = try AudioBufferResource(buffer: buffer)
            if !entity.components.has(SpatialAudioComponent.self) {
                entity.components.set(SpatialAudioComponent())
            }
            let playback = entity.playAudio(resource)
            Self.log.notice("\(sound.rawValue, privacy: .public) from \(entity.name, privacy: .public), playing: \(playback.isPlaying, privacy: .public)")
            return playback
        } catch {
            Self.log.error("\(sound.rawValue, privacy: .public) did not play: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
