import AVFoundation
import RealityKit
import XCTest
@testable import TightbeamTunerVision

/// The sound engine: every play is a new take of its sound, a little different from the last, and
/// plays as a spatial source from its entity.
@MainActor
final class SoundEngineTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    /// The volumes as a new install has them, whatever this simulator's Settings were left at.
    override func setUp() async throws {
        suite = "SoundEngineTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() async throws {
        defaults?.removePersistentDomain(forName: suite)
    }

    private func render(_ sound: TunerSound, seed: UInt64) -> [Float] {
        SoundSynth.render(sound.patch, seed: seed)
    }

    private func samples(_ buffer: AVAudioPCMBuffer) throws -> [Float] {
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    /// Successive takes of a sound are never the same samples, but are the same sound: as long,
    /// as loud and as high, within the patch's variation, and loud and soft in the same places.
    func testSuccessiveTakesDifferALittleAndAreTheSameSound() {
        for sound in TunerSound.allCases {
            let patch = sound.patch
            let variation = patch.variation
            var exact = patch
            exact.variation = .none
            let asWritten = SoundSynth.render(exact, seed: 0)
            let writtenCentroid = SoundMeasure.centroid(asWritten[...])

            var previous = render(sound, seed: 1)
            // The same seed renders the same take again, to the sample.
            XCTAssertEqual(render(sound, seed: 1), previous, "\(sound)")
            var lengths: Set<Int> = [previous.count]
            for seed in UInt64(2)...12 {
                let take = render(sound, seed: seed)
                XCTAssertNotEqual(take, previous, "\(sound) take \(seed) repeats the take before it")

                let seconds = Double(take.count) / SoundSynth.sampleRate
                XCTAssertEqual(seconds, patch.duration, accuracy: patch.duration * variation.time + 0.001, "\(sound)")
                let peakChange = 20 * log10(SoundMeasure.peak(take) / patch.peak)
                XCTAssertLessThanOrEqual(abs(peakChange), variation.level + 0.01, "\(sound)")
                // A flurry's grains fall a little differently each time, so its shape moves more.
                XCTAssertGreaterThan(
                    SoundMeasure.likeness(SoundMeasure.loudness(take), SoundMeasure.loudness(previous)), 0.7,
                    "\(sound) take \(seed) is shaped unlike the take before it"
                )
                let centroid = SoundMeasure.centroid(take[...])
                // Within an octave of where the patch sits as written.
                XCTAssertGreaterThan(centroid, writtenCentroid / 2, "\(sound)")
                XCTAssertLessThan(centroid, writtenCentroid * 2, "\(sound)")

                lengths.insert(take.count)
                previous = take
            }
            // The takes are not one length with different noise: timing varies too.
            XCTAssertGreaterThan(lengths.count, 6, "\(sound)")
        }
    }

    /// What a seed draws stays inside the patch's variation, and uses it: pitch, timing, filter,
    /// level, the balance of the layers and, in a sound of grains, when each grain falls all move
    /// from take to take.
    func testATakeVariesPitchTimingFilterLevelBalanceAndScatterWithinThePatch() {
        for sound in TunerSound.allCases {
            let patch = sound.patch
            let variation = patch.variation
            let takes = (UInt64(1)...200).map { SoundSynth.take(of: patch, seed: $0) }
            for take in takes {
                XCTAssertLessThanOrEqual(abs(12 * log2(take.pitch)), variation.pitch + 1e-9)
                XCTAssertLessThanOrEqual(abs(take.time - 1), variation.time + 1e-9)
                XCTAssertLessThanOrEqual(abs(12 * log2(take.filter)), variation.filter + 1e-9)
                XCTAssertLessThanOrEqual(abs(20 * log10(take.level)), variation.level + 1e-9)
                XCTAssertEqual(take.balance.count, patch.layers.count)
                XCTAssertEqual(Set(take.noiseSeeds).count, patch.layers.count)
                XCTAssertEqual(take.phases.count, patch.layers.count)
                for balance in take.balance {
                    XCTAssertLessThanOrEqual(abs(20 * log10(balance)), variation.balance + 1e-9)
                }
                XCTAssertEqual(take.shifts.count, patch.layers.count)
                for shift in take.shifts {
                    XCTAssertLessThanOrEqual(abs(shift), variation.scatter + 1e-9)
                }
            }
            func spread(_ value: (SoundSynth.Take) -> Double) -> Double {
                let values = takes.map(value)
                return (values.max() ?? 0) - (values.min() ?? 0)
            }
            XCTAssertGreaterThan(spread { 12 * log2($0.pitch) }, variation.pitch, "\(sound)")
            XCTAssertGreaterThan(spread { $0.time }, variation.time, "\(sound)")
            XCTAssertGreaterThan(spread { 12 * log2($0.filter) }, variation.filter, "\(sound)")
            XCTAssertGreaterThan(spread { 20 * log10($0.level) }, variation.level, "\(sound)")
            XCTAssertGreaterThan(spread { 20 * log10($0.balance[0]) }, variation.balance, "\(sound)")
            if variation.scatter > 0 {
                XCTAssertGreaterThan(spread { $0.shifts[0] }, variation.scatter, "\(sound)")
            }
            XCTAssertEqual(Set(takes.map(\.noiseSeeds)).count, takes.count, "\(sound)")
        }
    }

    /// With no variation the patch is played as written, over different noise.
    func testAPatchWithoutVariationKeepsItsLengthAndPeak() {
        for sound in TunerSound.allCases {
            var patch = sound.patch
            patch.variation = .none
            for seed in UInt64(1)...3 {
                let take = SoundSynth.render(patch, seed: seed)
                XCTAssertEqual(take.count, Int((patch.duration * SoundSynth.sampleRate).rounded()))
                XCTAssertEqual(SoundMeasure.peak(take), patch.peak, accuracy: 1e-6)
            }
        }
    }

    /// Every sound is low and quiet, starts from silence and ends in it.
    func testEverySoundIsLowAndQuietAndStartsAndEndsSilent() {
        for sound in TunerSound.allCases {
            // The list swooshes sound several at a time, so each is far quieter. They are small
            // things, so they sit higher.
            let subtle = sound == .listIn || sound == .listOut
            let grains = sound == .flameWhump || subtle
            XCTAssertLessThanOrEqual(sound.patch.peak, subtle ? 0.07 : 0.2, "\(sound)")
            XCTAssertEqual(sound.patch.variation, grains ? TunerSound.grainVariation : TunerSound.variation, "\(sound)")
            for seed in UInt64(1)...6 {
                let take = render(sound, seed: seed)
                // -14 dBFS at most, or -23 for the swooshes, give or take the level variation.
                XCTAssertLessThan(SoundMeasure.peak(take), sound.patch.peak * 1.13, "\(sound)")
                let power = SoundMeasure.spectrum(take[...], at: SoundMeasure.bins)
                let total = power.reduce(0, +)
                let centroid = zip(SoundMeasure.bins, power).reduce(0) { $0 + $1.0 * $1.1 } / total
                let above1k = zip(SoundMeasure.bins, power).reduce(0) { $0 + ($1.0 > 1000 ? $1.1 : 0) } / total
                XCTAssertLessThan(centroid, subtle ? 1000 : 500, "\(sound) sits too high")
                XCTAssertLessThan(above1k, subtle ? 0.3 : 0.05, "\(sound) hisses")
                XCTAssertLessThan(abs(take[0]), 0.002, "\(sound) starts with a click")
                XCTAssertLessThan(abs(take[take.count - 1]), 0.0005, "\(sound) ends with a click")
            }
        }
    }

    /// Every sound is tuned to the one scale: notes a fourth apart, upward from the root.
    func testEverySoundIsTunedToTheOneScale() {
        XCTAssertEqual(TunerSound.note(0), TunerSound.root)
        XCTAssertEqual(TunerSound.note(1) / TunerSound.note(0), pow(2, 5.0 / 12), accuracy: 1e-9)
        let scale = (0...5).map(TunerSound.note)
        for sound in TunerSound.allCases {
            for layer in sound.patch.layers {
                switch layer.source {
                case .tone(let pitch, _):
                    // A grain sounds a note of the scale; a crackle the fourth under one.
                    XCTAssertEqual(pitch, .steady(pitch.start), "\(sound) \(layer.name) slides")
                    XCTAssertTrue(
                        scale.contains { abs(pitch.start / $0 - 1) < 1e-9 || abs(pitch.start / $0 - 0.75) < 1e-9 },
                        "\(sound) \(layer.name) is off the scale"
                    )
                case .noise(.bandPass(let resonance, _), let frequency, _) where resonance > 4:
                    // Air through a band this narrow sounds a note: it holds one of the scale's.
                    XCTAssertEqual(frequency, .steady(frequency.start), "\(sound) \(layer.name) slides")
                    XCTAssertTrue(scale.contains { abs(frequency.start / $0 - 1) < 1e-9 }, "\(sound) \(layer.name) is off the scale")
                case .noise:
                    break
                }
            }
        }
    }

    /// Only the tap has a crisp front: it is at its loudest as it starts. Every other sound
    /// swells in, so none of them thumps.
    func testOnlyTheTapHasACrispFront() {
        func loudestStretch(_ take: [Float]) -> Int {
            let loudness = SoundMeasure.loudness(take)
            return loudness.indices.max { loudness[$0] < loudness[$1] } ?? 0
        }
        for seed in UInt64(1)...8 {
            let tap = render(.indicatorBonk, seed: seed)
            XCTAssertEqual(loudestStretch(tap), 0, "tap take \(seed)")
            XCTAssertLessThan(SoundMeasure.rise(tap), 0.02, "tap take \(seed)")
            for sound in TunerSound.allCases where sound != .indicatorBonk {
                XCTAssertGreaterThanOrEqual(loudestStretch(render(sound, seed: seed)), 2, "\(sound) take \(seed) starts at its loudest")
            }
            XCTAssertGreaterThan(SoundMeasure.rise(render(.flameWhump, seed: seed)), 0.04, "flame take \(seed)")
            XCTAssertGreaterThan(SoundMeasure.rise(render(.gather, seed: seed)), 0.1, "gather take \(seed)")
            XCTAssertGreaterThan(SoundMeasure.rise(render(.release, seed: seed)), 0.1, "release take \(seed)")
        }
    }

    /// The gather is wind drawn in: its notes enter from the bottom up, so it climbs. The release
    /// is the same wind let go: the same notes from the top down, so it falls, and it lasts
    /// longer. The list swooshes are the same two gestures made small.
    func testGatherClimbsAndReleaseFallsAndTheListSwooshesDoTheSameSmaller() {
        func climb(_ take: [Float]) -> Double {
            SoundMeasure.centroid(take[(take.count * 2 / 5)..<(take.count * 4 / 5)]) / SoundMeasure.centroid(take[..<(take.count / 5)])
        }
        func notes(_ sound: TunerSound) -> [Double] {
            sound.patch.layers.compactMap { layer in
                if case .noise(.bandPass(let resonance, _), let frequency, _) = layer.source, resonance > 4 { return frequency.start }
                return nil
            }
        }
        XCTAssertEqual(notes(.gather), (0...3).map(TunerSound.note))
        XCTAssertEqual(notes(.release), notes(.gather).reversed())
        XCTAssertGreaterThan(TunerSound.release.patch.duration, TunerSound.gather.patch.duration)
        for seed in UInt64(1)...8 {
            let gather = render(.gather, seed: seed)
            let release = render(.release, seed: seed)
            let flame = render(.flameWhump, seed: seed)
            XCTAssertGreaterThan(climb(gather), 1.4, "gather take \(seed) does not climb")
            XCTAssertLessThan(climb(release), 0.9, "release take \(seed) does not fall")
            // In climbs, out falls, both shorter, quieter and higher than the wind.
            let listIn = render(.listIn, seed: seed)
            let listOut = render(.listOut, seed: seed)
            XCTAssertGreaterThan(climb(listIn), 1.15, "list in take \(seed) does not climb")
            XCTAssertLessThan(climb(listOut), 0.9, "list out take \(seed) does not fall")
            XCTAssertLessThan(listIn.count, gather.count / 2 + gather.count / 4)
            XCTAssertLessThan(listOut.count, release.count / 2)
            XCTAssertLessThan(SoundMeasure.peak(listIn), SoundMeasure.peak(gather) / 2)
            XCTAssertLessThan(SoundMeasure.peak(listOut), SoundMeasure.peak(release) / 2)
            XCTAssertGreaterThan(SoundMeasure.centroid(listIn[...]), SoundMeasure.centroid(gather[...]))
            XCTAssertGreaterThan(SoundMeasure.centroid(listOut[...]), SoundMeasure.centroid(release[...]))
            // The wind sits above the flame, whose weight is its low whump.
            XCTAssertGreaterThan(SoundMeasure.centroid(gather[...]), SoundMeasure.centroid(flame[...]), "take \(seed)")
        }
    }

    /// A layer that starts late is moved by the take's scatter, and an overtone fades from when
    /// its layer starts, so a late grain rings as an early one does.
    func testALateGrainIsScatteredAndRingsLikeAnEarlyOne() {
        func grain(at delay: Double) -> SoundPatch {
            SoundPatch(
                name: "grain", duration: 0.3, peak: 0.2, contour: nil, fade: 0.02,
                layers: [SoundLayer(
                    name: "grain",
                    source: .tone(pitch: .steady(400), harmonics: [.init(multiple: 2.32, level: 1, decay: 0.01)]),
                    level: 1,
                    envelope: SoundEnvelope(delay: delay, attack: 0.005, decay: 0.03)
                )],
                variation: .none
            )
        }
        func overtoneShare(_ take: [Float]) -> Double {
            let power = SoundMeasure.spectrum(take[...], at: [400, 928])
            return power[1] / power[0]
        }
        func start(_ take: [Float]) -> Double {
            Double(take.firstIndex { abs($0) > 0.002 } ?? 0) / SoundSynth.sampleRate
        }
        // Late or early, the overtone is as strong against the note.
        let early = SoundSynth.render(grain(at: 0), seed: 1)
        let late = SoundSynth.render(grain(at: 0.15), seed: 1)
        XCTAssertEqual(overtoneShare(late) / overtoneShare(early), 1, accuracy: 0.25)

        // With scatter, the late grain starts at a different moment on each take, within the
        // scatter; the grain that starts with the sound stays where it is.
        var scattered = grain(at: 0.15)
        scattered.variation.scatter = 0.02
        let starts = (UInt64(1)...12).map { start(SoundSynth.render(scattered, seed: $0)) }
        XCTAssertGreaterThan((starts.max() ?? 0) - (starts.min() ?? 0), 0.01)
        for moment in starts { XCTAssertEqual(moment, 0.15, accuracy: 0.022) }
        var unmoved = grain(at: 0)
        unmoved.variation.scatter = 0.02
        for seed in UInt64(1)...6 {
            XCTAssertLessThan(start(SoundSynth.render(unmoved, seed: seed)), 0.004)
        }
    }

    /// A take's pitch moves the notes of air with the notes of tone: a sound stays in tune with
    /// itself.
    func testATakesPitchMovesAirAndToneTogether() {
        var wind = TunerSound.gather.patch
        wind.layers = [wind.layers[0]]
        wind.variation = SoundVariation(pitch: 12, time: 0, filter: 0, level: 0, balance: 0)
        for seed in UInt64(1)...6 {
            let pitch = SoundSynth.take(of: wind, seed: seed).pitch
            let centroid = SoundMeasure.centroid(SoundSynth.render(wind, seed: seed)[...])
            XCTAssertEqual(centroid / (TunerSound.root * pitch), 1, accuracy: 0.12, "take \(seed)")
        }
    }

    /// Each play synthesizes its own mono buffer: two plays of one sound are two takes. Until a
    /// volume is set, the flame plays as its patch is written and every other sound half as
    /// loud, ten decibels down. Each sound then plays as loud as it is set, under the master.
    func testEachPlaySynthesizesItsOwnMonoBufferAtTheSoundsVolume() throws {
        let engine = SoundEngine(volumes: SoundVolumes(defaults: defaults))
        func level(_ sound: TunerSound) throws -> Double {
            20 * log10(SoundMeasure.peak(try samples(try XCTUnwrap(engine.take(of: sound)))) / sound.patch.peak)
        }
        for sound in TunerSound.allCases {
            let first = try XCTUnwrap(engine.take(of: sound))
            let second = try XCTUnwrap(engine.take(of: sound))
            XCTAssertEqual(first.format.channelCount, 1)
            XCTAssertEqual(first.format.sampleRate, SoundSynth.sampleRate)
            XCTAssertNotEqual(try samples(first), try samples(second), "\(sound)")
            let patch = sound.patch
            let seconds = Double(first.frameLength) / first.format.sampleRate
            XCTAssertEqual(seconds, patch.duration, accuracy: patch.duration * patch.variation.time + 0.001)
            XCTAssertEqual(sound.defaultVolume, sound == .flameWhump ? 1 : 0.5, "\(sound)")
            for _ in 0..<2 {
                XCTAssertEqual(try level(sound), sound == .flameWhump ? 0 : -10, accuracy: patch.variation.level + 0.01, "\(sound)")
            }
        }
        // A source that is one of several is quieter by its gain.
        let quiet = try samples(try XCTUnwrap(engine.take(of: .gather, gain: 0.5)))
        XCTAssertLessThan(SoundMeasure.peak(quiet), 0.23 * 0.5 * SoundVolume.gain(for: TunerSound.effectVolume))

        // Set in Settings: a sound turned up to twice as loud as written is ten decibels up, one
        // turned down to a quarter is twenty down, and one turned off is silent.
        let variation = TunerSound.variation.level + 0.01
        defaults.set(2.0, forKey: SoundVolumes.key(for: .indicatorBonk))
        defaults.set(0.25, forKey: SoundVolumes.key(for: .flameWhump))
        defaults.set(0.0, forKey: SoundVolumes.key(for: .gather))
        XCTAssertEqual(try level(.indicatorBonk), 10, accuracy: variation)
        XCTAssertEqual(try level(.flameWhump), -20, accuracy: variation)
        XCTAssertEqual(SoundMeasure.peak(try samples(try XCTUnwrap(engine.take(of: .gather)))), 0)
        XCTAssertEqual(try level(.release), -10, accuracy: variation)
        // The master at half turns every sound down ten decibels more.
        defaults.set(0.5, forKey: SoundVolumes.masterKey)
        XCTAssertEqual(try level(.indicatorBonk), 0, accuracy: variation)
        XCTAssertEqual(try level(.flameWhump), -30, accuracy: variation)
        XCTAssertEqual(try level(.release), -20, accuracy: variation)
        // No sound can be set loud enough to clip.
        defaults.set(SoundVolume.masterRange.upperBound, forKey: SoundVolumes.masterKey)
        for sound in TunerSound.allCases {
            defaults.set(SoundVolume.range.upperBound, forKey: SoundVolumes.key(for: sound))
            XCTAssertLessThan(SoundMeasure.peak(try samples(try XCTUnwrap(engine.take(of: sound)))), 1, "\(sound)")
        }
    }

    /// A sound playing as its volume is turned down goes down with it at once. Turned up past
    /// the level its take was made at, it stays, and the next play is louder.
    func testAVolumeTurnedDownReachesASoundAlreadyPlaying() async throws {
        let engine = SoundEngine(volumes: SoundVolumes(defaults: defaults))
        let source = Entity()
        let flamePlaying = await engine.play(.flameWhump, on: source).value
        let flame = try XCTUnwrap(flamePlaying)
        let tapPlaying = await engine.play(.indicatorBonk, on: source).value
        let tap = try XCTUnwrap(tapPlaying)
        XCTAssertEqual(flame.gain, 0)

        defaults.set(0.5, forKey: SoundVolumes.key(for: .flameWhump))
        engine.volumesChanged()
        try await Task.sleep(for: .seconds(SoundEngine.volumeFade * 4))
        XCTAssertEqual(flame.gain, -10, accuracy: 0.1)
        XCTAssertEqual(tap.gain, 0)

        defaults.set(0.25, forKey: SoundVolumes.masterKey)
        engine.volumesChanged()
        try await Task.sleep(for: .seconds(SoundEngine.volumeFade * 4))
        XCTAssertEqual(flame.gain, -30, accuracy: 0.1)

        defaults.set(2.0, forKey: SoundVolumes.key(for: .flameWhump))
        defaults.set(1.0, forKey: SoundVolumes.masterKey)
        engine.volumesChanged()
        try await Task.sleep(for: .seconds(SoundEngine.volumeFade * 4))
        XCTAssertEqual(flame.gain, 0, accuracy: 0.1)
        flame.stop()
        tap.stop()
    }

    /// A slider dragged fast plays its sound one take at a time: each take has its stretch
    /// before the next starts, and the take after the slider stops is of the sound last moved.
    func testADraggedSliderPlaysOneTakeAtATime() async throws {
        var played: [(sound: TunerSound, at: ContinuousClock.Instant)] = []
        let engine = SoundEngine(output: { sound, _, _ in played.append((sound, .now)) })
        let preview = SoundPreview(engine: engine)
        let source = Entity()
        let began = ContinuousClock.now
        for step in 0..<60 {
            preview.play(step < 30 ? .gather : .indicatorBonk, from: source)
            try await Task.sleep(for: .milliseconds(16))
        }
        let dragged = ContinuousClock.now - began
        try await Task.sleep(for: .seconds(SoundPreview.stretch * 2))

        XCTAssertEqual(played.first?.sound, .gather)
        XCTAssertEqual(played.last?.sound, .indicatorBonk)
        XCTAssertGreaterThanOrEqual(played.count, 3)
        XCTAssertLessThanOrEqual(Double(played.count), dragged / .seconds(SoundPreview.stretch) + 2)
        for (take, following) in zip(played, played.dropFirst()) {
            XCTAssertGreaterThanOrEqual(following.at - take.at, .seconds(SoundPreview.stretch))
        }
        // Nothing more plays once the slider is still.
        let count = played.count
        try await Task.sleep(for: .seconds(SoundPreview.stretch * 2))
        XCTAssertEqual(played.count, count)
    }

    /// A play is a spatial point source on its entity: a take just synthesized, heard from where
    /// the entity is, and still the entity's when the entity moves.
    func testAPlayIsASpatialSourceOnItsEntityAndStaysOnItAsItMoves() async throws {
        let engine = SoundEngine()
        for sound in TunerSound.allCases {
            let source = Entity()
            source.name = "indicator-agent:left"
            source.position = [-0.6, 1.5, -1]

            let played = await engine.play(sound, on: source).value
            let playback = try XCTUnwrap(played, "\(sound)")
            XCTAssertTrue(playback.entity === source)
            XCTAssertTrue(source.components.has(SpatialAudioComponent.self))
            let resource = try XCTUnwrap(playback.resource as? AudioBufferResource, "\(sound)")
            let patch = sound.patch
            let seconds = Double(resource.duration.components.seconds)
                + Double(resource.duration.components.attoseconds) / 1e18
            XCTAssertEqual(seconds, patch.duration, accuracy: patch.duration * patch.variation.time + 0.001)

            // The indicator travels to the fist: the sound is still playing from it.
            source.position = [0.15, 1.1, -0.4]
            XCTAssertTrue(playback.entity === source)
            playback.stop()
        }
    }

    /// Each tap sounds once, from the indicator it was played on.
    func testEachPlayGoesToTheEntityItWasPlayedOn() {
        var played: [(sound: TunerSound, entity: Entity?)] = []
        let engine = SoundEngine(output: { sound, entity, _ in played.append((sound, entity)) })
        let left = Entity()
        let right = Entity()
        engine.play(.indicatorBonk, on: left)
        engine.play(.indicatorBonk, on: right)
        engine.play(.indicatorBonk, on: left)
        XCTAssertEqual(played.map(\.sound), [.indicatorBonk, .indicatorBonk, .indicatorBonk])
        XCTAssertTrue(played[0].entity === left && played[1].entity === right && played[2].entity === left)
    }

    /// The baked sound files are gone: nothing plays from a file any more.
    func testNoSoundFilesShipInTheApp() {
        XCTAssertNil(Bundle.main.url(forResource: "FlameWhoosh", withExtension: "wav"))
        XCTAssertNil(Bundle.main.url(forResource: "IndicatorBonk", withExtension: "wav"))
    }
}

/// What a listener would compare between two takes of a sound, measured from its samples.
enum SoundMeasure {
    static let bins = Array(stride(from: 20.0, through: 4000.0, by: 20.0))

    /// The power at each of `hertz`, over the whole of `samples`.
    static func spectrum(_ samples: ArraySlice<Float>, at hertz: [Double]) -> [Double] {
        hertz.map { frequency in
            // Goertzel: the power at one frequency without a full transform.
            let coefficient = 2 * cos(2 * .pi * frequency / SoundSynth.sampleRate)
            var previous = 0.0
            var beforeThat = 0.0
            for sample in samples {
                let next = Double(sample) + coefficient * previous - beforeThat
                beforeThat = previous
                previous = next
            }
            return previous * previous + beforeThat * beforeThat - coefficient * previous * beforeThat
        }
    }

    /// The center of the sound's energy, in hertz: how high it sounds.
    static func centroid(_ samples: ArraySlice<Float>) -> Double {
        let power = spectrum(samples, at: bins)
        return zip(bins, power).reduce(0) { $0 + $1.0 * $1.1 } / power.reduce(0, +)
    }

    /// How loud the sound is in each of `count` equal stretches of its length.
    static func loudness(_ samples: [Float], stretches count: Int = 20) -> [Double] {
        (0..<count).map { index in
            let slice = samples[(samples.count * index / count)..<(samples.count * (index + 1) / count)]
            return (slice.reduce(0) { $0 + Double($1) * Double($1) } / Double(slice.count)).squareRoot()
        }
    }

    /// How alike two loudness shapes are, `1` being the same shape.
    static func likeness(_ first: [Double], _ second: [Double]) -> Double {
        let dot = zip(first, second).reduce(0) { $0 + $1.0 * $1.1 }
        let lengths = (first.reduce(0) { $0 + $1 * $1 } * second.reduce(0) { $0 + $1 * $1 }).squareRoot()
        return dot / lengths
    }

    static func peak(_ samples: [Float]) -> Double {
        Double(samples.reduce(0) { max($0, abs($1)) })
    }

    /// How long the sound takes to arrive, in seconds: from a tenth of its loudest to nine
    /// tenths, its loudness taken over the 20 ms before each moment. A crack arrives in a few
    /// thousandths of a second, a swell in many.
    static func rise(_ samples: [Float]) -> Double {
        let window = Int(0.02 * SoundSynth.sampleRate)
        let hop = Int(0.001 * SoundSynth.sampleRate)
        var levels: [Double] = []
        var sum = 0.0
        for index in samples.indices {
            sum += Double(samples[index]) * Double(samples[index])
            if index >= window { sum -= Double(samples[index - window]) * Double(samples[index - window]) }
            if index % hop == 0 { levels.append(max(sum, 0).squareRoot()) }
        }
        let loudest = levels.max() ?? 0
        let low = levels.firstIndex { $0 >= 0.1 * loudest } ?? 0
        let high = levels.firstIndex { $0 >= 0.9 * loudest } ?? 0
        return Double(high - low) * 0.001
    }
}
