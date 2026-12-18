import AVFoundation
import RealityKit
import XCTest
@testable import TightbeamTunerVision

/// The sound engine: every play is a new take of its sound, a little different from the last, and
/// plays as a spatial source from its entity.
@MainActor
final class SoundEngineTests: XCTestCase {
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
                XCTAssertGreaterThan(
                    SoundMeasure.likeness(SoundMeasure.loudness(take), SoundMeasure.loudness(previous)), 0.85,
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
    /// level and the balance of the layers all move from take to take.
    func testATakeVariesPitchTimingFilterLevelAndBalanceWithinThePatch() {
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
            // The list swooshes sound several at a time, so each is quieter and a little higher.
            let subtle = sound == .listIn || sound == .listOut
            XCTAssertEqual(sound.patch.peak, subtle ? TunerSound.subtlePeak : TunerSound.peak)
            XCTAssertEqual(sound.patch.variation, TunerSound.variation)
            for seed in UInt64(1)...6 {
                let take = render(sound, seed: seed)
                // -14 dBFS, or -24 for the swooshes, give or take the level variation.
                XCTAssertLessThan(SoundMeasure.peak(take), sound.patch.peak * 1.13, "\(sound)")
                let power = SoundMeasure.spectrum(take[...], at: SoundMeasure.bins)
                let total = power.reduce(0, +)
                let centroid = zip(SoundMeasure.bins, power).reduce(0) { $0 + $1.0 * $1.1 } / total
                let above1k = zip(SoundMeasure.bins, power).reduce(0) { $0 + ($1.0 > 1000 ? $1.1 : 0) } / total
                XCTAssertLessThan(centroid, subtle ? 600 : 400, "\(sound) sits too high")
                XCTAssertLessThan(above1k, 0.05, "\(sound) hisses")
                XCTAssertLessThan(abs(take[0]), 0.002, "\(sound) starts with a click")
                XCTAssertLessThan(abs(take[take.count - 1]), 0.0005, "\(sound) ends with a click")
            }
        }
    }

    /// The gather is wind drawn in: it swells and climbs. The release is the same wind let go: it
    /// starts at once and falls, and lasts longer. Neither has the whump's thud at its start.
    func testGatherSwellsAndClimbsAndReleaseStartsAtOnceAndFalls() {
        func climb(_ take: [Float]) -> Double {
            SoundMeasure.centroid(take[(take.count * 2 / 5)..<(take.count * 4 / 5)]) / SoundMeasure.centroid(take[..<(take.count / 5)])
        }
        func loudestStretch(_ take: [Float]) -> Int {
            let loudness = SoundMeasure.loudness(take)
            return loudness.indices.max { loudness[$0] < loudness[$1] } ?? 0
        }
        XCTAssertGreaterThan(TunerSound.release.patch.duration, TunerSound.gather.patch.duration)
        for seed in UInt64(1)...8 {
            let gather = render(.gather, seed: seed)
            let release = render(.release, seed: seed)
            let whump = render(.flameWhump, seed: seed)
            XCTAssertGreaterThan(climb(gather), 1.4, "gather take \(seed) does not climb")
            XCTAssertLessThan(climb(release), 0.9, "release take \(seed) does not fall")
            XCTAssertGreaterThan(loudestStretch(gather), loudestStretch(release), "take \(seed)")
            // The list swooshes are the same two gestures made small: in climbs, out falls, both
            // shorter, quieter and higher than the wind they come from.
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
            XCTAssertLessThanOrEqual(loudestStretch(whump), 1, "take \(seed)")
            // The wind is air from end to end: higher than the whump, whose weight is its thud.
            XCTAssertGreaterThan(SoundMeasure.centroid(gather[...]), SoundMeasure.centroid(whump[...]), "take \(seed)")
        }
    }

    /// Each play synthesizes its own mono buffer: two plays of one sound are two takes.
    func testEachPlaySynthesizesItsOwnMonoBuffer() throws {
        let engine = SoundEngine()
        for sound in TunerSound.allCases {
            let first = try XCTUnwrap(engine.take(of: sound))
            let second = try XCTUnwrap(engine.take(of: sound))
            XCTAssertEqual(first.format.channelCount, 1)
            XCTAssertEqual(first.format.sampleRate, SoundSynth.sampleRate)
            XCTAssertNotEqual(try samples(first), try samples(second), "\(sound)")
            let patch = sound.patch
            let seconds = Double(first.frameLength) / first.format.sampleRate
            XCTAssertEqual(seconds, patch.duration, accuracy: patch.duration * patch.variation.time + 0.001)
        }
        // A source that is one of several is quieter by its gain.
        let quiet = try samples(try XCTUnwrap(engine.take(of: .gather, gain: 0.5)))
        XCTAssertLessThan(SoundMeasure.peak(quiet), 0.23 * 0.5)
    }

    /// With no entity to play from, as in the Shared Space, a take plays from the app's window: a
    /// new mono take each time.
    func testAPlayWithNoEntityPlaysANewTakeFromTheWindow() async throws {
        let engine = SoundEngine()
        var lengths: Set<TimeInterval> = []
        for sound in [TunerSound.listIn, .listOut, .listIn, .listOut] {
            let played = await engine.playFromWindow(sound).value
            let player = try XCTUnwrap(played, "\(sound)")
            XCTAssertEqual(player.numberOfChannels, 1)
            XCTAssertEqual(player.format.sampleRate, SoundSynth.sampleRate)
            let patch = sound.patch
            XCTAssertEqual(player.duration, patch.duration, accuracy: patch.duration * patch.variation.time + 0.001)
            lengths.insert(player.duration)
            player.stop()
        }
        XCTAssertGreaterThan(lengths.count, 2)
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
}
