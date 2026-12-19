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

    /// How long a playing sound takes to reach a volume changed under it: short enough to be at
    /// once, long enough not to click.
    static let volumeFade: TimeInterval = 0.05
    /// A sound faded this far down, in decibels, is silent.
    static let silence: Double = -60

    /// Stands in for playing a sound, in tests.
    private let output: ((TunerSound, Entity, Double) -> Void)?
    private let volumes: SoundVolumes
    private var seeds = SystemRandomNumberGenerator()

    /// A sound that is playing: what it is, and the volume gain its take was rendered at.
    private struct Playing {
        let sound: TunerSound
        let playback: AudioPlaybackController
        let level: Double
        let ends: ContinuousClock.Instant
    }

    private var playing: [Playing] = []

    init(output: ((TunerSound, Entity, Double) -> Void)? = nil, volumes: SoundVolumes = SoundVolumes()) {
        self.output = output
        self.volumes = volumes
    }

    /// Plays a new take of `sound` once from `entity`, as a point source that stays on the entity,
    /// at the volume the sound is set to. `gain` scales it, for a source that is one of several
    /// sounding together. The task gives the playback once the take has been rendered and has
    /// started.
    @discardableResult
    func play(_ sound: TunerSound, on entity: Entity, gain: Double = 1) -> Task<AudioPlaybackController?, Never> {
        if let output {
            output(sound, entity, gain)
            return Task { nil }
        }
        let seed = seeds.next()
        let level = volumes.gain(of: sound)
        return Task {
            let samples = await Task.detached(priority: .userInitiated) {
                SoundSynth.render(sound.patch, seed: seed, gain: gain * level)
            }.value
            guard let playback = start(samples, of: sound, on: entity) else { return nil }
            let length = Duration.seconds(Double(samples.count) / SoundSynth.sampleRate)
            playing.removeAll { $0.ends < .now }
            playing.append(Playing(sound: sound, playback: playback, level: level, ends: .now + length))
            return playback
        }
    }

    /// A new take of `sound`, as the buffer a play of it would play.
    func take(of sound: TunerSound, gain: Double = 1) -> AVAudioPCMBuffer? {
        Self.buffer(SoundSynth.render(sound.patch, seed: seeds.next(), gain: gain * volumes.gain(of: sound)))
    }

    /// Call when a volume has been set. Each sound still playing goes to its new volume at once.
    /// A playing sound can be turned down but not up past the level its take was made at, so
    /// one turned up stays as it is, and the next play of it is louder.
    func volumesChanged() {
        playing.removeAll { $0.ends < .now }
        for play in playing where play.level > 0 {
            let change = 20 * log10(volumes.gain(of: play.sound) / play.level)
            play.playback.fade(to: min(0, change), duration: Self.volumeFade)
        }
    }

    /// Fades a play of a sound out over `seconds` and stops it.
    func fadeOut(_ play: Task<AudioPlaybackController?, Never>, over seconds: TimeInterval) {
        Task {
            guard let playback = await play.value else { return }
            playing.removeAll { $0.playback === playback }
            playback.fade(to: Self.silence, duration: seconds)
            try? await Task.sleep(for: .seconds(seconds))
            playback.stop()
        }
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
            Self.log.notice("\(sound.rawValue, privacy: .public) from \(entity.name, privacy: .public), peak \(peak, format: .fixed(precision: 1), privacy: .public) dBFS, in a scene: \(entity.scene != nil, privacy: .public)")
            return playback
        } catch {
            Self.log.error("\(sound.rawValue, privacy: .public) did not play: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
