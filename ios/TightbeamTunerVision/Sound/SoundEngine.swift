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
/// listening file. The sounds are a second or less and take a few milliseconds to render, so a
/// buffer costs nothing a listener can notice, and the same seed always renders the same take.
@MainActor
final class SoundEngine {
    static let shared = SoundEngine()

    private static let log = Logger(subsystem: "co.clicketyclacks.tightbeam-tuner", category: "SoundEngine")

    /// Stands in for playing a sound, in tests.
    private let output: ((TunerSound, Entity, Double) -> Void)?
    private var seeds = SystemRandomNumberGenerator()

    init(output: ((TunerSound, Entity, Double) -> Void)? = nil) {
        self.output = output
    }

    /// Plays a new take of `sound` once from `entity`, as a point source that stays on the entity,
    /// at the sound's volume. `gain` scales it, for a source that is one of several sounding
    /// together. The task gives the playback once the take has been rendered and has started.
    @discardableResult
    func play(_ sound: TunerSound, on entity: Entity, gain: Double = 1) -> Task<AudioPlaybackController?, Never> {
        if let output {
            output(sound, entity, gain)
            return Task { nil }
        }
        let seed = seeds.next()
        return Task {
            let samples = await Task.detached(priority: .userInitiated) {
                Self.samples(of: sound, seed: seed, gain: gain)
            }.value
            return start(samples, of: sound, on: entity)
        }
    }

    /// A new take of `sound`, as the buffer a play of it would play.
    func take(of sound: TunerSound, gain: Double = 1) -> AVAudioPCMBuffer? {
        Self.buffer(Self.samples(of: sound, seed: seeds.next(), gain: gain))
    }

    /// One take of `sound` at its volume, scaled by `gain`.
    nonisolated static func samples(of sound: TunerSound, seed: UInt64, gain: Double) -> [Float] {
        SoundSynth.render(sound.patch, seed: seed, gain: gain * SoundVolume.gain(for: sound.defaultVolume))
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
            let peak = 20 * log10(Double(samples.reduce(0) { max($0, abs($1)) }))
            Self.log.notice("\(sound.rawValue, privacy: .public) from \(entity.name, privacy: .public), peak \(peak, format: .fixed(precision: 1), privacy: .public) dBFS, playing: \(playback.isPlaying, privacy: .public)")
            return playback
        } catch {
            Self.log.error("\(sound.rawValue, privacy: .public) did not play: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
