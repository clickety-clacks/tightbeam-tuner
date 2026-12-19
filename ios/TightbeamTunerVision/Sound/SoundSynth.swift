import Foundation

// The Vision Pro app's sound engine: every sound is a `SoundPatch`, a set of parameters, and is
// synthesized afresh each time it plays. A play draws a seed, and the seed draws a take: the patch
// nudged a little in pitch, timing, filter, level and balance, over new noise. So a sound is always
// itself and never the same samples twice.
//
// This file and `TunerSounds.swift` use Foundation alone, so `scripts/render_tuner_sounds.sh` can
// compile them on a Mac and write takes to WAV files to listen to.

/// A value that moves over a sound's length: from `start` it rises smoothly to `peak` in `rise`
/// seconds, then settles toward `end` with the time constant `fall`.
struct SoundSweep: Sendable, Equatable {
    var start: Double
    var peak: Double
    var rise: Double
    var end: Double
    var fall: Double

    static func steady(_ value: Double) -> SoundSweep {
        SoundSweep(start: value, peak: value, rise: 0, end: value, fall: 1)
    }

    /// Starts at `from` and settles toward `to` with the time constant `over`.
    static func settling(from: Double, to: Double, over: Double) -> SoundSweep {
        SoundSweep(start: from, peak: from, rise: 0, end: to, fall: over)
    }

    /// Rises smoothly from `from` to `to` in `over` seconds and stays there.
    static func rising(from: Double, to: Double, over: Double) -> SoundSweep {
        SoundSweep(start: from, peak: to, rise: over, end: to, fall: 1)
    }

    func value(at time: Double) -> Double {
        if time < rise { return start + (peak - start) * SoundSynth.smoothstep(time / rise) }
        return end + (peak - end) * exp(-(time - rise) / fall)
    }

    func scaled(value: Double, time: Double) -> SoundSweep {
        SoundSweep(start: start * value, peak: peak * value, rise: rise * time, end: end * value, fall: fall * time)
    }
}

/// How loud a layer is over the sound's length: silent for `delay`, a smooth rise over `attack`,
/// then a fall with the time constant `decay`, or held when `decay` is nil. `swell` above 1 keeps
/// the rise low for longer, so it surges at its end.
struct SoundEnvelope: Sendable, Equatable {
    var delay: Double = 0
    var attack: Double
    var swell: Double = 1
    var decay: Double?

    func value(at time: Double) -> Double {
        let time = time - delay
        guard time > 0 else { return 0 }
        if time < attack { return pow(SoundSynth.smoothstep(time / attack), swell) }
        guard let decay else { return 1 }
        return exp(-(time - attack) / decay)
    }

    func scaled(time: Double) -> SoundEnvelope {
        SoundEnvelope(delay: delay * time, attack: attack * time, swell: swell, decay: decay.map { $0 * time })
    }
}

/// One voice of a sound: a tone or filtered noise, at its own level, on its own envelope.
struct SoundLayer: Sendable, Equatable {
    /// An overtone of a tone, at `multiple` times its pitch. From the moment its layer starts it
    /// fades with the time constant `decay`, or lasts as long as the tone when `decay` is nil.
    /// Multiples that are not whole numbers are the overtones of a struck object, such as glass.
    struct Harmonic: Sendable, Equatable {
        var multiple: Double
        var level: Double
        var decay: Double?
    }

    enum Filter: Sendable, Equatable {
        /// Everything under the frequency, rolling off gently above it: a soft rumble.
        case lowPass
        /// A band around the frequency. Higher `resonance` narrows it toward a hollow, pitched
        /// whistle; near 1 it is broad and breathy. `steep` filters twice, leaving almost nothing
        /// far above or below the band: no hiss over a low wind.
        case bandPass(resonance: Double, steep: Bool = false)
    }

    /// A slow random wobble: a new aim `rate` times a second, approached with the time constant
    /// `smoothing`. It moves the layer's loudness by up to `depth` and its filter by up to
    /// `filterDepth`, both as fractions.
    struct Flutter: Sendable, Equatable {
        var rate: Double
        var smoothing: Double
        var depth: Double
        var filterDepth: Double = 0
    }

    enum Source: Sendable, Equatable {
        /// A sine at `pitch` hertz with overtones.
        case tone(pitch: SoundSweep, harmonics: [Harmonic] = [])
        /// White noise through `filter` at `frequency` hertz.
        case noise(filter: Filter, frequency: SoundSweep, flutter: Flutter? = nil)
    }

    var name: String
    var source: Source
    /// The layer's peak in the finished sound, before the sound as a whole is brought to its
    /// own peak: only the layers' levels relative to each other matter.
    var level: Double
    var envelope: SoundEnvelope
}

/// How far one play of a sound may stray from its patch. Each play draws its own amounts within
/// these, and its own noise.
struct SoundVariation: Sendable, Equatable {
    /// The whole sound's pitch, every tone and every noise filter together, up or down by as
    /// much as this many semitones.
    var pitch: Double
    /// Every length and time in the sound, longer or shorter by as much as this fraction.
    var time: Double
    /// Every noise filter's frequency against the tones, up or down by as much as this many
    /// semitones.
    var filter: Double
    /// The whole sound, louder or quieter by as much as this many decibels.
    var level: Double
    /// Each layer against the others, by as much as this many decibels.
    var balance: Double
    /// Each layer that starts after the sound does, sooner or later by as much as this many
    /// seconds: a flurry of grains never falls in quite the same rhythm twice.
    var scatter: Double = 0

    /// The patch exactly as written. The noise still differs from seed to seed.
    static let none = SoundVariation(pitch: 0, time: 0, filter: 0, level: 0, balance: 0)
}

/// The parameters of one sound.
struct SoundPatch: Sendable, Equatable {
    var name: String
    /// Length in seconds.
    var duration: Double
    /// The loudest sample of the finished sound, `1` being full scale.
    var peak: Double
    /// A shape over the whole sound, on top of each layer's own envelope.
    var contour: SoundEnvelope?
    /// The sound fades to exact silence over this many seconds at its end.
    var fade: Double
    var layers: [SoundLayer]
    var variation: SoundVariation
}

/// How loud a sound is to a listener, as a share of the level its patch is written at: 1 plays
/// the patch as written, and 0.5 is heard as half as loud.
enum SoundVolume {
    /// A sound heard as half as loud is this many decibels lower. Ten is the usual figure, and
    /// what a loudness model (ISO 532-1) gives for these sounds at ordinary listening levels.
    static let decibelsPerHalving: Double = 10

    /// How far a sound's volume can be set: from silence to twice as loud as its patch is written.
    static let range: ClosedRange<Double> = 0...2
    /// How far the master volume can be set: from silence to every sound at its own volume.
    static let masterRange: ClosedRange<Double> = 0...1
    /// The master volume until it is set otherwise.
    static let defaultMaster: Double = 1

    /// What to multiply a sound's samples by to play it at `volume`. No volume is silence.
    static func gain(for volume: Double) -> Double {
        pow(10, decibelsPerHalving * log2(volume) / 20)
    }
}

/// The random numbers behind a take. The same seed always gives the same numbers, so a take can
/// be rendered again exactly.
struct SoundRandom: Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }

    /// Evenly between -1 and 1.
    mutating func bipolar() -> Double {
        Double(next() >> 11) * (2.0 / 9_007_199_254_740_992.0) - 1
    }
}

enum SoundSynth {
    static let sampleRate: Double = 48_000

    static func smoothstep(_ value: Double) -> Double {
        let t = min(max(value, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// What one play does to a patch: the amounts drawn for it within the patch's variation.
    struct Take: Sendable, Equatable {
        /// Multiplies every tone's pitch and every noise filter's frequency.
        var pitch: Double
        /// Multiplies every length and time.
        var time: Double
        /// Multiplies every noise filter's frequency again.
        var filter: Double
        /// Multiplies the finished sound's peak.
        var level: Double
        /// Multiplies each layer's level, in the patch's layer order.
        var balance: [Double]
        /// Seconds added to each layer's delay, in the patch's layer order. A layer with no
        /// delay starts with the sound and is not moved.
        var shifts: [Double]
        /// Starts each layer's noise, in the patch's layer order.
        var noiseSeeds: [UInt64]
        /// Where in its cycle each layer's tone starts, in radians. Takes sounding together from
        /// several sources then add like separate voices, not like one voice made louder.
        var phases: [Double]
    }

    /// The take `seed` draws for `patch`.
    static func take(of patch: SoundPatch, seed: UInt64) -> Take {
        var random = SoundRandom(seed: seed)
        let variation = patch.variation
        let pitch = pow(2, random.bipolar() * variation.pitch / 12)
        let time = 1 + random.bipolar() * variation.time
        let filter = pow(2, random.bipolar() * variation.filter / 12)
        let level = pow(10, random.bipolar() * variation.level / 20)
        var balance: [Double] = []
        var shifts: [Double] = []
        var noiseSeeds: [UInt64] = []
        var phases: [Double] = []
        for _ in patch.layers {
            balance.append(pow(10, random.bipolar() * variation.balance / 20))
            shifts.append(random.bipolar() * variation.scatter)
            noiseSeeds.append(random.next())
            phases.append((random.bipolar() + 1) * .pi)
        }
        return Take(
            pitch: pitch, time: time, filter: filter, level: level,
            balance: balance, shifts: shifts, noiseSeeds: noiseSeeds, phases: phases
        )
    }

    /// Synthesizes one take of `patch`: mono samples at `sampleRate`. `gain` scales the whole
    /// sound, for a source that is one of several sounding together.
    static func render(_ patch: SoundPatch, seed: UInt64, gain: Double = 1) -> [Float] {
        let take = take(of: patch, seed: seed)
        let count = max(1, Int((patch.duration * take.time * sampleRate).rounded()))
        let contour = patch.contour?.scaled(time: take.time)
        let fade = patch.fade * take.time
        let length = Double(count) / sampleRate

        // The shape every layer shares: the contour, and the fade to silence at the end.
        var shape = [Double](repeating: 1, count: count)
        for index in 0..<count {
            let time = Double(index) / sampleRate
            var value = contour?.value(at: time) ?? 1
            if fade > 0, time > length - fade { value *= 1 - smoothstep((time - (length - fade)) / fade) }
            shape[index] = value
        }

        var mix = [Double](repeating: 0, count: count)
        var voice = [Double](repeating: 0, count: count)
        for (index, layer) in patch.layers.enumerated() {
            render(
                layer, take: take, shift: take.shifts[index], noiseSeed: take.noiseSeeds[index],
                phase: take.phases[index], shape: shape, into: &voice
            )
            let peak = voice.reduce(0) { max($0, abs($1)) }
            guard peak > 0 else { continue }
            let scale = layer.level * take.balance[index] / peak
            for sample in 0..<count { mix[sample] += voice[sample] * scale }
        }

        let peak = mix.reduce(0) { max($0, abs($1)) }
        guard peak > 0 else { return [Float](repeating: 0, count: count) }
        let scale = patch.peak * take.level * gain / peak
        return mix.map { Float($0 * scale) }
    }

    /// `samples` as a 16-bit mono WAV file.
    static func wav(_ samples: [Float]) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let rate = UInt32(sampleRate)
        let bytes = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        append(36 + bytes)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(rate)
        append(rate * 2)
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        append(bytes)
        for sample in samples {
            append(Int16((max(-1, min(1, sample)) * 32767).rounded()))
        }
        return data
    }

    private static func render(
        _ layer: SoundLayer,
        take: Take,
        shift: Double,
        noiseSeed: UInt64,
        phase startPhase: Double,
        shape: [Double],
        into voice: inout [Double]
    ) {
        var envelope = layer.envelope.scaled(time: take.time)
        if envelope.delay > 0 { envelope.delay = max(0, envelope.delay + shift) }
        switch layer.source {
        case .tone(let pitch, let harmonics):
            let pitch = pitch.scaled(value: take.pitch, time: take.time)
            var phase = startPhase
            for index in voice.indices {
                let time = Double(index) / sampleRate
                phase += 2 * .pi * pitch.value(at: time) / sampleRate
                var sample = sin(phase)
                let sinceStart = max(0, time - envelope.delay)
                for harmonic in harmonics {
                    let fading = harmonic.decay.map { exp(-sinceStart / ($0 * take.time)) } ?? 1
                    sample += harmonic.level * fading * sin(harmonic.multiple * phase)
                }
                voice[index] = sample * envelope.value(at: time) * shape[index]
            }

        case .noise(let filter, let frequency, let flutter):
            let frequency = frequency.scaled(value: take.pitch * take.filter, time: take.time)
            var noise = SoundRandom(seed: noiseSeed)
            var wobbleRandom = SoundRandom(seed: noiseSeed ^ 0x5DEE_CE66_D1CE_4E5B)
            var wobble = 0.0
            var wobbleAim = 0.0
            let wobbleStep = flutter.map { max(1, Int(sampleRate / $0.rate)) } ?? 1
            let wobbleBlend = flutter.map { 1 - exp(-1 / ($0.smoothing * sampleRate)) } ?? 0
            // Low-pass: two one-pole stages. Band-pass: a state-variable filter, twice when steep.
            var first = 0.0
            var second = 0.0
            var third = 0.0
            var fourth = 0.0
            for index in voice.indices {
                let time = Double(index) / sampleRate
                if flutter != nil {
                    if index % wobbleStep == 0 { wobbleAim = wobbleRandom.bipolar() }
                    wobble += (wobbleAim - wobble) * wobbleBlend
                }
                let hertz = frequency.value(at: time) * (1 + (flutter?.filterDepth ?? 0) * wobble)
                let input = noise.bipolar()
                let output: Double
                switch filter {
                case .lowPass:
                    let blend = 1 - exp(-2 * .pi * hertz / sampleRate)
                    first += blend * (input - first)
                    second += blend * (first - second)
                    output = second
                case .bandPass(let resonance, let steep):
                    let tuning = 2 * sin(.pi * hertz / sampleRate)
                    first += tuning * second
                    second += tuning * (input - first - second / resonance)
                    if steep {
                        third += tuning * fourth
                        fourth += tuning * (second / resonance - third - fourth / resonance)
                        output = fourth
                    } else {
                        output = second
                    }
                }
                let loudness = 1 + (flutter?.depth ?? 0) * wobble
                voice[index] = output * loudness * envelope.value(at: time) * shape[index]
            }
        }
    }
}
