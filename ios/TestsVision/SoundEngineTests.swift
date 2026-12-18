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
    /// as loud and as high, within the patch's variation, and loud and soft in much the same
    /// places. The wind wavers its own way on each take, so its shape moves the most.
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
            XCTAssertEqual(sound.patch.peak, sound.peak)
            // The tap is the loudest sample of all, at -14 dBFS. The list swooshes sound several
            // at a time, so each is far quieter than the rest.
            XCTAssertLessThanOrEqual(sound.peak, TunerSound.indicatorBonk.peak)
            XCTAssertEqual(TunerSound.indicatorBonk.peak, 0.2)
            if sound == .listIn || sound == .listOut {
                XCTAssertLessThan(sound.peak, TunerSound.release.peak / 3)
            }
            XCTAssertEqual(sound.patch.variation, TunerSound.variation)
            for seed in UInt64(1)...6 {
                let take = render(sound, seed: seed)
                // Give or take the level variation.
                XCTAssertLessThan(SoundMeasure.peak(take), sound.patch.peak * 1.13, "\(sound)")
                let power = SoundMeasure.spectrum(take[...], at: SoundMeasure.bins)
                let total = power.reduce(0, +)
                let centroid = zip(SoundMeasure.bins, power).reduce(0) { $0 + $1.0 * $1.1 } / total
                let above1k = zip(SoundMeasure.bins, power).reduce(0) { $0 + ($1.0 > 1000 ? $1.1 : 0) } / total
                XCTAssertLessThan(centroid, 400, "\(sound) sits too high")
                XCTAssertLessThan(above1k, 0.001, "\(sound) hisses")
                XCTAssertLessThan(abs(take[0]), 0.002, "\(sound) starts with a click")
                XCTAssertLessThan(abs(take[take.count - 1]), 0.0005, "\(sound) ends with a click")
            }
        }
    }

    /// A note carries every sound: most of its energy repeats at a pitch, where noise would not.
    /// And every sound swells in, except the tap, which may have a crisp front. Nothing thumps.
    func testEverySoundIsCarriedByAPitchAndOnlyTheTapHasACrispFront() {
        for sound in TunerSound.allCases {
            for seed in UInt64(1)...8 {
                let take = render(sound, seed: seed)
                if seed <= 3 {
                    XCTAssertGreaterThan(SoundMeasure.pitched(take), 0.65, "\(sound) take \(seed) is noise")
                }
                if sound == .indicatorBonk {
                    XCTAssertLessThan(SoundMeasure.rise(take), 0.025, "the tap's front is soft")
                } else {
                    XCTAssertGreaterThan(SoundMeasure.rise(take), 0.04, "\(sound) take \(seed) starts with a crack")
                }
            }
        }
        // The flame blooms: it is loudest after its first tenth of a second, not at its start.
        for seed in UInt64(1)...8 {
            let loudness = SoundMeasure.loudness(render(.flameWhump, seed: seed))
            XCTAssertGreaterThanOrEqual(loudness.indices.max { loudness[$0] < loudness[$1] } ?? 0, 2, "take \(seed)")
        }
    }

    /// The gather is wind drawn in: its note swells and climbs. The release is the same wind let
    /// go: it comes in sooner and sinks, and lasts longer.
    func testGatherSwellsAndClimbsAndReleaseComesInSoonerAndSinks() {
        /// How far the sound's note has moved from its start to its later part: above 1 is up.
        func climb(_ take: [Float]) -> Double {
            SoundMeasure.note(take[(take.count / 2)..<(take.count * 4 / 5)]) / SoundMeasure.note(take[..<(take.count * 3 / 10)])
        }
        func loudestStretch(_ take: [Float]) -> Int {
            let loudness = SoundMeasure.loudness(take)
            return loudness.indices.max { loudness[$0] < loudness[$1] } ?? 0
        }
        XCTAssertGreaterThan(TunerSound.release.patch.duration, TunerSound.gather.patch.duration)
        var gatherLoudest = 0
        var releaseLoudest = 0
        for seed in UInt64(1)...8 {
            let gather = render(.gather, seed: seed)
            let release = render(.release, seed: seed)
            XCTAssertGreaterThan(climb(gather), 1.15, "gather take \(seed) does not climb")
            XCTAssertLessThan(climb(release), 0.9, "release take \(seed) does not sink")
            gatherLoudest += loudestStretch(gather)
            releaseLoudest += loudestStretch(release)
            // The list swooshes are the same two gestures made small: in climbs, out sinks, both
            // shorter, quieter and higher than the wind they come from.
            let listIn = render(.listIn, seed: seed)
            let listOut = render(.listOut, seed: seed)
            XCTAssertGreaterThan(climb(listIn), 1.15, "list in take \(seed) does not climb")
            XCTAssertLessThan(climb(listOut), 0.9, "list out take \(seed) does not sink")
            XCTAssertLessThan(listIn.count, gather.count / 2 + gather.count / 4)
            XCTAssertLessThan(listOut.count, release.count / 2)
            XCTAssertLessThan(SoundMeasure.peak(listIn), SoundMeasure.peak(gather) / 2)
            XCTAssertLessThan(SoundMeasure.peak(listOut), SoundMeasure.peak(release) / 2)
            XCTAssertGreaterThan(SoundMeasure.centroid(listIn[...]), SoundMeasure.centroid(gather[...]))
            XCTAssertGreaterThan(SoundMeasure.centroid(listOut[...]), SoundMeasure.centroid(release[...]))
        }
        XCTAssertGreaterThan(gatherLoudest, releaseLoudest)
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
        XCTAssertLessThan(SoundMeasure.peak(quiet), TunerSound.gather.peak * 1.13 * 0.5)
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

    /// The share of the sound's energy that repeats at a pitch: `1` for a steady note, near `0`
    /// for hiss. Each 60 ms of the sound is laid over itself moved along by every period from
    /// 700 Hz down to 40 Hz, and scores how well it matches at the best of them.
    static func pitched(_ samples: [Float]) -> Double {
        // Nothing here is above 1 kHz: an eighth of the samples is plenty, and far quicker.
        let step = 8
        let rate = SoundSynth.sampleRate / Double(step)
        let frame = Int(0.06 * rate)
        let shortest = Int(rate / 700)
        let longest = Int(rate / 40)
        var slow = [Double](repeating: 0, count: frame / 2)
        var index = 0
        while index + step <= samples.count {
            var sum = 0.0
            for offset in 0..<step { sum += Double(samples[index + offset]) }
            slow.append(sum / Double(step))
            index += step
        }
        let count = slow.count - frame / 2
        slow += [Double](repeating: 0, count: frame / 2 + longest)

        var matched = 0.0
        var total = 0.0
        var match = [Double](repeating: 0, count: longest + 1)
        for start in stride(from: 0, to: count, by: Int(0.02 * rate)) {
            var own = 0.0
            for offset in 0..<frame { own += slow[start + offset] * slow[start + offset] }
            guard own > 0 else { continue }
            match[0] = 1
            for lag in 1...longest {
                var other = 0.0
                var dot = 0.0
                for offset in 0..<frame {
                    let moved = slow[start + lag + offset]
                    other += moved * moved
                    dot += slow[start + offset] * moved
                }
                match[lag] = other > 0 ? dot / (own * other).squareRoot() : 0
            }
            // Any sound matches itself moved a hair. Look past where that first falls away.
            var lag = 1
            while lag <= longest, match[lag] < match[lag - 1] { lag += 1 }
            let best = match[min(max(lag, shortest), longest)...].max() ?? 0
            matched += max(0, best) * own
            total += own
        }
        return matched / total
    }

    /// How long the sound's front takes, in seconds: from a tenth of its loudest level to nine
    /// tenths, the level taken over 20 ms at a time.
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

    static let notes = Array(stride(from: 100.0, through: 700.0, by: 5.0))

    /// The sound's note, in hertz: where from 100 to 700 Hz it is strongest.
    static func note(_ samples: ArraySlice<Float>) -> Double {
        let power = spectrum(samples, at: notes)
        return notes[power.indices.max { power[$0] < power[$1] } ?? 0]
    }
}
