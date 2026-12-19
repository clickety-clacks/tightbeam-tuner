import Foundation

/// Every sound the Vision Pro app makes, each a patch of the sound engine.
///
/// They are one family, low and quiet:
/// - All are tuned to one scale: notes a fourth apart, upward from one low root. Notes a fourth
///   apart share no fundamental, so sounding together they stay a chord of separate things and
///   never fuse into one voice.
/// - All are made of the same two things in different amounts. A grain is a tiny note of struck
///   glass that rings for a few hundredths of a second. Air is noise through a filter. The tap is
///   grains alone, the wind air alone, the flame and the list swooshes both.
/// - No tone slides in pitch or wavers slowly: a held tone that does either is heard as a voice.
///   Notes are steady. Motion comes from loudness and from notes entering in order, upward for
///   what arrives and downward for what leaves.
/// - Only the tap starts sharply. Every other sound swells in, so nothing thumps.
/// - Each play varies by the same small amounts.
///
/// To change a sound, change the numbers in its patch below; to change how loud it plays, change
/// its volume. `scripts/render_tuner_sounds.sh` writes takes of every sound to listen to.
enum TunerSound: String, CaseIterable, Sendable {
    /// A chat window catching fire, or its flame turning green as its agent answers: a gas grill
    /// lighting. A soft whump of gas, a fluttering burn, and a crackle of grains.
    case flameWhump
    /// An off-screen indicator being tapped: one firm grain. The one sound with a crisp front.
    case indicatorBonk
    /// The off-screen indicators being pulled into a ring around a fist: low wind drawn in, four
    /// notes of air entering from the bottom up.
    case gather
    /// The indicators let go as the fist opens: the same four notes from the top down.
    case release
    /// A list item flying in to its place, out of the search field or the arm: a small swish of
    /// air rising, with three grains riding up it.
    case listIn
    /// A list item flying back out: the same swish falling, the grains riding down it.
    case listOut

    /// The flame plays at the level its patch is written at.
    static let flameVolume: Double = 1
    /// Every other sound plays half as loud as its patch is written.
    static let effectVolume: Double = 0.5

    /// How loud the sound plays until it is set otherwise in Settings, as a `SoundVolume`.
    var defaultVolume: Double {
        switch self {
        case .flameWhump: Self.flameVolume
        case .indicatorBonk, .gather, .release, .listIn, .listOut: Self.effectVolume
        }
    }

    /// The family's root note, in hertz: the lowest note of the wind.
    static let root: Double = 196

    /// A note of the family's scale, in hertz: `step` fourths above the root.
    static func note(_ step: Int) -> Double {
        root * pow(2, 5 * Double(step) / 12)
    }

    /// How much each play of a sound differs from the last: enough to hear it is alive, too
    /// little to hear it as a different sound.
    static let variation = SoundVariation(pitch: 0.6, time: 0.07, filter: 1, level: 1, balance: 1.5)
    /// The same for a sound of several grains: the grains also stray from each other, more in
    /// level and a little in time, so no two flurries are alike.
    static let grainVariation = SoundVariation(pitch: 0.6, time: 0.07, filter: 1, level: 1, balance: 2.5, scatter: 0.012)

    var patch: SoundPatch {
        switch self {
        case .flameWhump:
            // The gas catches with a soft whump that swells in over an eighth of a second, a
            // fluttering band of air burns after it, and a dozen crackles scatter as it dies.
            let crackles: [(at: Double, step: Int, level: Double)] = [
                (0.05, 2, 0.5), (0.09, 1, 0.7), (0.12, 3, 0.9), (0.15, 2, 1.0), (0.17, 1, 0.9), (0.20, 4, 0.8),
                (0.24, 2, 0.7), (0.29, 1, 0.6), (0.35, 3, 0.5), (0.43, 1, 0.4), (0.52, 2, 0.3), (0.63, 1, 0.25),
            ]
            return SoundPatch(
                name: rawValue,
                duration: 1.0,
                peak: 0.19,
                contour: nil,
                fade: 0.2,
                layers: [
                    SoundLayer(
                        name: "whump",
                        source: .noise(
                            filter: .lowPass,
                            frequency: SoundSweep(start: 70, peak: 160, rise: 0.13, end: 110, fall: 0.3)
                        ),
                        level: 1,
                        envelope: SoundEnvelope(attack: 0.13, swell: 1.2, decay: 0.26)
                    ),
                    SoundLayer(
                        name: "burn",
                        source: .noise(
                            filter: .bandPass(resonance: 1.3, steep: true),
                            frequency: .steady(380),
                            flutter: .init(rate: 18, smoothing: 0.012, depth: 0.5)
                        ),
                        level: 0.5,
                        envelope: SoundEnvelope(delay: 0.03, attack: 0.18, decay: 0.3)
                    ),
                ] + crackles.enumerated().map { index, crackle in
                    // A crackle is a duller, shorter grain, a fourth under its note.
                    SoundLayer(
                        name: "crackle\(index)",
                        source: .tone(
                            pitch: .steady(0.75 * Self.note(crackle.step)),
                            harmonics: [
                                .init(multiple: 2.76, level: 0.4, decay: 0.008),
                                .init(multiple: 5.4, level: 0.15, decay: 0.004),
                            ]
                        ),
                        level: 0.5 * crackle.level,
                        envelope: SoundEnvelope(delay: crackle.at, attack: 0.003, decay: 0.012)
                    )
                },
                variation: Self.grainVariation
            )

        case .indicatorBonk:
            // One firm grain, with a quieter, shorter one two notes above it.
            return SoundPatch(
                name: rawValue,
                duration: 0.2,
                peak: 0.2,
                contour: nil,
                fade: 0.04,
                layers: [
                    Self.grain("grain0", step: 1, level: 1, at: 0, attack: 0.002, decay: 0.04),
                    Self.grain("grain1", step: 3, level: 0.3, at: 0, attack: 0.002, decay: 0.02),
                ],
                variation: Self.variation
            )

        case .gather:
            // Wind drawn in: the scale's four lowest notes, each a narrow band of air, come in
            // one after another from the bottom up and swell, over a broad breath of air, then
            // stop short as the indicators arrive.
            return SoundPatch(
                name: rawValue,
                duration: 0.7,
                peak: 0.2,
                contour: nil,
                fade: 0.12,
                layers: [
                    Self.windNote(step: 0, level: 0.8, at: 0, attack: 0.22, decay: 0.10),
                    Self.windNote(step: 1, level: 0.9, at: 0.09, attack: 0.24, decay: 0.09),
                    Self.windNote(step: 2, level: 1.0, at: 0.18, attack: 0.22, decay: 0.08),
                    Self.windNote(step: 3, level: 0.8, at: 0.27, attack: 0.20, decay: 0.07),
                    Self.breath(level: 0.3, attack: 0.42, decay: 0.08),
                ],
                variation: Self.variation
            )

        case .release:
            // The same wind let out: the same four notes from the top down, each lasting longer
            // than the one before, trailing off as the indicators drift home.
            return SoundPatch(
                name: rawValue,
                duration: 0.9,
                peak: 0.19,
                contour: nil,
                fade: 0.2,
                layers: [
                    Self.windNote(step: 3, level: 0.8, at: 0, attack: 0.14, decay: 0.10),
                    Self.windNote(step: 2, level: 1.0, at: 0.05, attack: 0.15, decay: 0.16),
                    Self.windNote(step: 1, level: 0.9, at: 0.12, attack: 0.16, decay: 0.22),
                    Self.windNote(step: 0, level: 0.8, at: 0.20, attack: 0.18, decay: 0.28),
                    Self.breath(level: 0.3, attack: 0.16, decay: 0.25),
                ],
                variation: Self.variation
            )

        case .listIn:
            // A swish of air that rises as the item flies to its place, loudest as it gets there,
            // with three grains riding up it. Far quieter than the rest: a list's items fly one
            // after another, so several swooshes sound at once.
            return SoundPatch(
                name: rawValue,
                duration: 0.58,
                peak: 0.064,
                contour: nil,
                fade: 0.1,
                layers: [
                    Self.grain("grain0", step: 3, level: 0.6, at: 0.12, decay: 0.018),
                    Self.grain("grain1", step: 4, level: 0.8, at: 0.20, decay: 0.018),
                    Self.grain("grain2", step: 5, level: 1.0, at: 0.28, decay: 0.018),
                    SoundLayer(
                        name: "swish",
                        source: .noise(
                            filter: .bandPass(resonance: 1.2, steep: true),
                            frequency: .rising(from: 450, to: 800, over: 0.4)
                        ),
                        level: 0.9,
                        envelope: SoundEnvelope(attack: 0.34, swell: 1.5, decay: 0.08)
                    ),
                ],
                variation: Self.grainVariation
            )

        case .listOut:
            // The same swish falling as the item flies back, the grains riding down it.
            return SoundPatch(
                name: rawValue,
                duration: 0.56,
                peak: 0.059,
                contour: nil,
                fade: 0.1,
                layers: [
                    Self.grain("grain0", step: 5, level: 0.7, at: 0.10, decay: 0.018),
                    Self.grain("grain1", step: 4, level: 0.8, at: 0.18, decay: 0.018),
                    Self.grain("grain2", step: 3, level: 0.5, at: 0.28, decay: 0.018),
                    SoundLayer(
                        name: "swish",
                        source: .noise(
                            filter: .bandPass(resonance: 1.2, steep: true),
                            frequency: .settling(from: 800, to: 420, over: 0.2)
                        ),
                        level: 0.9,
                        envelope: SoundEnvelope(attack: 0.24, swell: 1.3, decay: 0.14)
                    ),
                ],
                variation: Self.grainVariation
            )
        }
    }

    /// A grain: a tiny note of struck glass on the scale's `step`, starting `delay` seconds into
    /// the sound. Its overtones are glass's, not whole multiples, and die sooner than the note.
    private static func grain(
        _ name: String, step: Int, level: Double, at delay: Double, attack: Double = 0.005, decay: Double = 0.022
    ) -> SoundLayer {
        SoundLayer(
            name: name,
            source: .tone(
                pitch: .steady(note(step)),
                harmonics: [
                    .init(multiple: 2.32, level: 0.3, decay: 0.015),
                    .init(multiple: 4.25, level: 0.08, decay: 0.008),
                ]
            ),
            level: level,
            envelope: SoundEnvelope(delay: delay, attack: attack, decay: decay)
        )
    }

    /// A note of wind: air through a band so narrow that it sounds the scale's `step`, the way
    /// wind sings across an opening. It flutters too fast to be heard as a wavering voice.
    private static func windNote(step: Int, level: Double, at delay: Double, attack: Double, decay: Double) -> SoundLayer {
        SoundLayer(
            name: "wind\(step)",
            source: .noise(
                filter: .bandPass(resonance: 9, steep: true),
                frequency: .steady(note(step)),
                flutter: .init(rate: 24 + 3 * Double(step), smoothing: 0.012, depth: 0.25)
            ),
            level: level,
            envelope: SoundEnvelope(delay: delay, attack: attack, swell: 1.3, decay: decay)
        )
    }

    /// The broad, unpitched breath of air under the wind's notes.
    private static func breath(level: Double, attack: Double, decay: Double) -> SoundLayer {
        SoundLayer(
            name: "breath",
            source: .noise(filter: .bandPass(resonance: 0.9), frequency: .steady(450)),
            level: level,
            envelope: SoundEnvelope(attack: attack, swell: 1.4, decay: decay)
        )
    }
}
