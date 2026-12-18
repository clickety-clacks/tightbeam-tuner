import Foundation

/// Every sound the Vision Pro app makes, each a patch of the sound engine.
///
/// They are one family, low, quiet and pitched:
/// - All sit in the same low register, on one root note. Every tone glides between simple
///   multiples of it, and so does every ringing band of breath.
/// - All are made of the same two things in different amounts: a soft tone that glides and wavers
///   as it sounds, and breath, which is noise through a band so narrow that it rings at a note of
///   its own. The pitch carries each sound. Nothing in the family hisses or thumps.
/// - All swell in softly, except the bonk: a tap may have a crisp front.
/// - All are about as loud as each other, start without a click and die away to silence. The
///   list swooshes, which sound many at a time, are quieter still.
/// - Each play varies by the same small amounts.
enum TunerSound: String, CaseIterable, Sendable {
    /// A chat window catching fire, or its flame turning green as its agent answers: a gas grill
    /// lighting, a low bloom and then the burner's hum.
    case flameWhump
    /// An off-screen indicator being tapped: a flat, low holographic button.
    case indicatorBonk
    /// The off-screen indicators being pulled into a ring around a fist: low wind drawn in, the
    /// note of wind across an opening.
    case gather
    /// The indicators let go as the fist opens: the same wind breathed back out.
    case release
    /// A list item flying in to its place, out of the search field or the arm: a small, soft
    /// swoosh up.
    case listIn
    /// A list item flying back out: the same small swoosh, down.
    case listOut

    /// The family's root note, in hertz.
    static let root: Double = 50
    /// How much each play of a sound differs from the last: enough to hear it is alive, too
    /// little to hear it as a different sound.
    static let variation = SoundVariation(pitch: 0.6, time: 0.07, filter: 0.5, level: 1, balance: 1.5)

    /// The sound's loudest sample as its patch is written, `1` being full scale. The bonk's is
    /// -14 dBFS, quiet under the system's spatial mix. The others hold their notes for longer, so
    /// they peak lower to sound as loud as it does. The list swooshes sit about 12 dB under the rest: a
    /// list's items fly one after another, several swooshes sound at once, and together they
    /// should stay under the other sounds.
    var peak: Double {
        switch self {
        case .flameWhump: 0.15
        case .indicatorBonk: 0.2
        case .gather: 0.16
        case .release: 0.13
        case .listIn: 0.04
        case .listOut: 0.036
        }
    }

    var patch: SoundPatch {
        let root = Self.root
        switch self {
        case .flameWhump:
            // The gas catches with a soft bloom: a low note that swells in, rising, and sinks
            // back. Under it the burner's hum comes up, flickering, with a breath of gas ringing
            // above, and both die away. Nothing strikes: the bloom takes an eighth of a second
            // to arrive.
            return SoundPatch(
                name: rawValue,
                duration: 1.0,
                peak: peak,
                contour: nil,
                fade: 0.2,
                layers: [
                    SoundLayer(
                        name: "bloom",
                        source: .tone(
                            pitch: SoundSweep(start: 1.5 * root, peak: 2.5 * root, rise: 0.13, end: 2 * root, fall: 0.25),
                            harmonics: [
                                .init(multiple: 2, level: 0.4),
                                .init(multiple: 3, level: 0.12, decay: 0.2),
                            ]
                        ),
                        level: 1,
                        envelope: SoundEnvelope(attack: 0.12, decay: 0.2)
                    ),
                    SoundLayer(
                        name: "burn",
                        source: .tone(
                            pitch: .steady(3 * root),
                            harmonics: [.init(multiple: 2, level: 0.25)],
                            flutter: .init(rate: 10, smoothing: 0.012, depth: 0.45, drift: 0.01)
                        ),
                        level: 0.55,
                        envelope: SoundEnvelope(delay: 0.05, attack: 0.18, decay: 0.32)
                    ),
                    SoundLayer(
                        name: "gas",
                        source: .noise(
                            filter: .bandPass(resonance: 9, steep: true),
                            frequency: SoundSweep(start: 4 * root, peak: 6 * root, rise: 0.14, end: 4.5 * root, fall: 0.25),
                            flutter: .init(rate: 9, smoothing: 0.02, depth: 0.3)
                        ),
                        level: 0.3,
                        envelope: SoundEnvelope(attack: 0.13, decay: 0.22)
                    ),
                ],
                variation: Self.variation
            )

        case .indicatorBonk:
            // A low tone that drops a little as it fades, hollow from soft odd overtones, with a
            // quick flat decay. The one sound with a crisp front: it answers a tap.
            return SoundPatch(
                name: rawValue,
                duration: 0.25,
                peak: peak,
                contour: nil,
                fade: 0.04,
                layers: [
                    SoundLayer(
                        name: "bonk",
                        source: .tone(
                            pitch: .settling(from: 3.8 * root, to: 3 * root, over: 0.03),
                            harmonics: [
                                .init(multiple: 3, level: 0.22),
                                .init(multiple: 5, level: 0.08, decay: 0.02),
                            ]
                        ),
                        level: 1,
                        envelope: SoundEnvelope(attack: 0.004, decay: 0.055)
                    ),
                ],
                variation: Self.variation
            )

        case .gather:
            // Wind drawn in, as a note: the hollow tone of wind across an opening swells and
            // climbs a fifth as the indicators are pulled toward the fist, then stops short as
            // they arrive. The tone wavers as wind does, and breath rings at the same note and
            // the octave above it.
            return SoundPatch(
                name: rawValue,
                duration: 0.65,
                peak: peak,
                contour: nil,
                fade: 0.12,
                layers: [
                    SoundLayer(
                        name: "wind",
                        source: .tone(
                            pitch: .rising(from: 3 * root, to: 4.5 * root, over: 0.4),
                            harmonics: [
                                .init(multiple: 2, level: 0.2),
                                .init(multiple: 3, level: 0.06),
                            ],
                            flutter: .init(rate: 6, smoothing: 0.05, depth: 0.25, drift: 0.015)
                        ),
                        level: 0.8,
                        envelope: SoundEnvelope(attack: 0.24, swell: 1.4, decay: 0.12)
                    ),
                    SoundLayer(
                        name: "howl",
                        source: .noise(
                            filter: .bandPass(resonance: 14, steep: true),
                            frequency: .rising(from: 3 * root, to: 4.5 * root, over: 0.4)
                        ),
                        level: 1,
                        envelope: SoundEnvelope(attack: 0.24, swell: 1.4, decay: 0.12)
                    ),
                    SoundLayer(
                        name: "air",
                        source: .noise(
                            filter: .bandPass(resonance: 9, steep: true),
                            frequency: .rising(from: 6 * root, to: 9 * root, over: 0.4)
                        ),
                        level: 0.22,
                        envelope: SoundEnvelope(attack: 0.26, swell: 1.4, decay: 0.1)
                    ),
                    SoundLayer(
                        name: "undertone",
                        source: .tone(pitch: .rising(from: root, to: 1.5 * root, over: 0.35)),
                        level: 0.2,
                        envelope: SoundEnvelope(attack: 0.2, decay: 0.13)
                    ),
                ],
                variation: Self.variation
            )

        case .release:
            // The same wind breathed out: it swells in where the gather ended and sinks back
            // down, past where the gather began, trailing off as the indicators drift home. Its
            // undertone comes to rest on the root.
            return SoundPatch(
                name: rawValue,
                duration: 0.85,
                peak: peak,
                contour: nil,
                fade: 0.2,
                layers: [
                    SoundLayer(
                        name: "wind",
                        source: .tone(
                            pitch: .settling(from: 4.5 * root, to: 2.5 * root, over: 0.25),
                            harmonics: [
                                .init(multiple: 2, level: 0.2),
                                .init(multiple: 3, level: 0.06),
                            ],
                            flutter: .init(rate: 5, smoothing: 0.06, depth: 0.3, drift: 0.015)
                        ),
                        level: 0.8,
                        envelope: SoundEnvelope(attack: 0.12, decay: 0.24)
                    ),
                    SoundLayer(
                        name: "howl",
                        source: .noise(
                            filter: .bandPass(resonance: 11, steep: true),
                            frequency: .settling(from: 4.5 * root, to: 2.5 * root, over: 0.25)
                        ),
                        level: 1,
                        envelope: SoundEnvelope(attack: 0.12, decay: 0.24)
                    ),
                    SoundLayer(
                        name: "air",
                        source: .noise(
                            filter: .bandPass(resonance: 8, steep: true),
                            frequency: .settling(from: 9 * root, to: 5 * root, over: 0.25)
                        ),
                        level: 0.22,
                        envelope: SoundEnvelope(attack: 0.13, decay: 0.17)
                    ),
                    SoundLayer(
                        name: "undertone",
                        source: .tone(pitch: .settling(from: 1.5 * root, to: root, over: 0.22)),
                        level: 0.2,
                        envelope: SoundEnvelope(attack: 0.1, decay: 0.24)
                    ),
                ],
                variation: Self.variation
            )

        case .listIn:
            // The gather made small for a small thing: a short, soft note a little above the
            // wind's that swells and climbs a fifth as the item flies to its place, with a ring
            // of breath an octave over it.
            return SoundPatch(
                name: rawValue,
                duration: 0.36,
                peak: peak,
                contour: nil,
                fade: 0.1,
                layers: [
                    SoundLayer(
                        name: "glide",
                        source: .tone(
                            pitch: .rising(from: 4 * root, to: 6 * root, over: 0.2),
                            harmonics: [.init(multiple: 2, level: 0.15)]
                        ),
                        level: 1,
                        envelope: SoundEnvelope(attack: 0.1, swell: 1.2, decay: 0.07)
                    ),
                    SoundLayer(
                        name: "breath",
                        source: .noise(
                            filter: .bandPass(resonance: 11, steep: true),
                            frequency: .rising(from: 8 * root, to: 12 * root, over: 0.2)
                        ),
                        level: 0.35,
                        envelope: SoundEnvelope(attack: 0.11, swell: 1.2, decay: 0.06)
                    ),
                ],
                variation: Self.variation
            )

        case .listOut:
            // The release made small: the same note swells in at the top and sinks back the fifth
            // as the item flies away.
            return SoundPatch(
                name: rawValue,
                duration: 0.32,
                peak: peak,
                contour: nil,
                fade: 0.1,
                layers: [
                    SoundLayer(
                        name: "glide",
                        source: .tone(
                            pitch: .settling(from: 6 * root, to: 4 * root, over: 0.1),
                            harmonics: [.init(multiple: 2, level: 0.15)]
                        ),
                        level: 1,
                        envelope: SoundEnvelope(attack: 0.08, decay: 0.08)
                    ),
                    SoundLayer(
                        name: "breath",
                        source: .noise(
                            filter: .bandPass(resonance: 10, steep: true),
                            frequency: .settling(from: 12 * root, to: 8 * root, over: 0.1)
                        ),
                        level: 0.35,
                        envelope: SoundEnvelope(attack: 0.08, decay: 0.065)
                    ),
                ],
                variation: Self.variation
            )
        }
    }
}
