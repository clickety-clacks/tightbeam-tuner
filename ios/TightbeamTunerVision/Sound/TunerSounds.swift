import Foundation

/// Every sound the Vision Pro app makes, each a patch of the sound engine.
///
/// They are one family, low and quiet:
/// - All sit in the same low register, on one root note. Tones come to rest on the root or a
///   simple multiple of it, and the wind's bands are centered on multiples of it.
/// - All are made of the same two things in different amounts: a soft tone that slides in pitch
///   as it sounds, and air, which is noise filtered low. The bonk is nearly all tone, the wind
///   nearly all air, the whump both.
/// - All reach the same quiet peak, start without a click and die away to silence. The list
///   swooshes, which sound many at a time, are quieter still.
/// - Each play varies by the same small amounts.
enum TunerSound: String, CaseIterable, Sendable {
    /// A chat window catching fire, or its flame turning green as its agent answers: a gas grill
    /// lighting.
    case flameWhump
    /// An off-screen indicator being tapped: a flat, low holographic button.
    case indicatorBonk
    /// The off-screen indicators being pulled into a ring around a fist: low wind drawn in.
    case gather
    /// The indicators let go as the fist opens: the same wind breathed back out.
    case release
    /// A list item flying in to its place, out of the search field or the arm: a small swoosh up.
    case listIn
    /// A list item flying back out: the same small swoosh, down.
    case listOut

    /// The family's root note, in hertz.
    static let root: Double = 50
    /// Every sound's loudest sample: -14 dBFS, quiet under the system's spatial mix.
    static let peak: Double = 0.2
    /// The list swooshes' loudest sample: -24 dBFS. A list's items fly one after another, so
    /// several swooshes sound at once, and together they should stay under the other sounds.
    static let subtlePeak: Double = 0.06
    /// How much each play of a sound differs from the last: enough to hear it is alive, too
    /// little to hear it as a different sound.
    static let variation = SoundVariation(pitch: 0.6, time: 0.07, filter: 1.5, level: 1, balance: 1.5)

    var patch: SoundPatch {
        let root = Self.root
        switch self {
        case .flameWhump:
            // A soft thud as the gas catches, a short rush of low air as the flame spreads, and a
            // quiet burning roar that flickers and dies away.
            return SoundPatch(
                name: rawValue,
                duration: 1.0,
                peak: Self.peak,
                contour: SoundEnvelope(attack: 0.04, decay: 0.22),
                fade: 0.15,
                layers: [
                    SoundLayer(
                        name: "thud",
                        source: .tone(pitch: .settling(from: 1.7 * root, to: root, over: 0.06)),
                        level: 0.44,
                        envelope: SoundEnvelope(attack: 0.018, decay: 0.09)
                    ),
                    SoundLayer(
                        name: "pressure",
                        source: .noise(filter: .lowPass, frequency: .steady(2.4 * root)),
                        level: 0.6,
                        envelope: SoundEnvelope(attack: 0.018, decay: 0.09)
                    ),
                    SoundLayer(
                        name: "rush",
                        source: .noise(
                            filter: .bandPass(resonance: 1.1),
                            frequency: SoundSweep(start: 2.2 * root, peak: 7.6 * root, rise: 0.08, end: 4 * root, fall: 0.2)
                        ),
                        level: 0.2,
                        envelope: SoundEnvelope(attack: 0.03)
                    ),
                    SoundLayer(
                        name: "roar",
                        source: .noise(
                            filter: .lowPass,
                            frequency: .steady(6.4 * root),
                            flutter: .init(rate: 9, smoothing: 0.0104, depth: 0.4)
                        ),
                        level: 0.38,
                        envelope: SoundEnvelope(delay: 0.05, attack: 0.1)
                    ),
                ],
                variation: Self.variation
            )

        case .indicatorBonk:
            // A low tone that drops a little as it fades, hollow from soft odd overtones, with a
            // quick flat decay and a breath of the family's air on its start.
            return SoundPatch(
                name: rawValue,
                duration: 0.25,
                peak: Self.peak,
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
                    SoundLayer(
                        name: "breath",
                        source: .noise(
                            filter: .bandPass(resonance: 1.2),
                            frequency: .settling(from: 9 * root, to: 6 * root, over: 0.03)
                        ),
                        level: 0.1,
                        envelope: SoundEnvelope(attack: 0.004, decay: 0.03)
                    ),
                ],
                variation: Self.variation
            )

        case .gather:
            // Wind drawn in: a hollow band of air that swells and climbs an octave as the
            // indicators are pulled toward the fist, then stops short as they arrive. No thud and
            // no flicker, so it is air moving, not a flame.
            return SoundPatch(
                name: rawValue,
                duration: 0.65,
                peak: Self.peak,
                contour: nil,
                fade: 0.12,
                layers: [
                    SoundLayer(
                        name: "wind",
                        source: .noise(
                            filter: .bandPass(resonance: 2.2, steep: true),
                            frequency: .rising(from: 3 * root, to: 6 * root, over: 0.35),
                            flutter: .init(rate: 6, smoothing: 0.05, depth: 0.2, filterDepth: 0.05)
                        ),
                        level: 1,
                        envelope: SoundEnvelope(attack: 0.16, swell: 1.4, decay: 0.14)
                    ),
                    SoundLayer(
                        name: "air",
                        source: .noise(
                            filter: .bandPass(resonance: 1.4, steep: true),
                            frequency: .rising(from: 6 * root, to: 12 * root, over: 0.35)
                        ),
                        level: 0.3,
                        envelope: SoundEnvelope(attack: 0.18, swell: 1.4, decay: 0.11)
                    ),
                    SoundLayer(
                        name: "undertone",
                        source: .tone(
                            pitch: .rising(from: root, to: 1.5 * root, over: 0.3),
                            harmonics: [.init(multiple: 3, level: 0.2)]
                        ),
                        level: 0.2,
                        envelope: SoundEnvelope(attack: 0.12, decay: 0.14)
                    ),
                ],
                variation: Self.variation
            )

        case .release:
            // The same wind breathed out: it starts at once, where the gather ended, and falls
            // back down the octave, broader and breathier, trailing off as the indicators drift
            // home. Its undertone comes to rest on the root.
            return SoundPatch(
                name: rawValue,
                duration: 0.85,
                peak: Self.peak,
                contour: nil,
                fade: 0.2,
                layers: [
                    SoundLayer(
                        name: "wind",
                        source: .noise(
                            filter: .bandPass(resonance: 1.6, steep: true),
                            frequency: .settling(from: 6 * root, to: 2.5 * root, over: 0.22),
                            flutter: .init(rate: 5, smoothing: 0.06, depth: 0.25, filterDepth: 0.05)
                        ),
                        level: 1,
                        envelope: SoundEnvelope(attack: 0.05, decay: 0.22)
                    ),
                    SoundLayer(
                        name: "air",
                        source: .noise(
                            filter: .bandPass(resonance: 1.2, steep: true),
                            frequency: .settling(from: 12 * root, to: 5 * root, over: 0.22)
                        ),
                        level: 0.3,
                        envelope: SoundEnvelope(attack: 0.05, decay: 0.16)
                    ),
                    SoundLayer(
                        name: "undertone",
                        source: .tone(
                            pitch: .settling(from: 1.5 * root, to: root, over: 0.2),
                            harmonics: [.init(multiple: 3, level: 0.2)]
                        ),
                        level: 0.2,
                        envelope: SoundEnvelope(attack: 0.04, decay: 0.22)
                    ),
                ],
                variation: Self.variation
            )

        case .listIn:
            // The gather's wind made small for a small thing: a short band of air an octave or so
            // above it that swells and climbs as the item flies to its place, over a faint tone
            // climbing between the bonk's two pitches.
            return SoundPatch(
                name: rawValue,
                duration: 0.36,
                peak: Self.subtlePeak,
                contour: nil,
                fade: 0.1,
                layers: [
                    SoundLayer(
                        name: "air",
                        source: .noise(
                            filter: .bandPass(resonance: 1.8, steep: true),
                            frequency: .rising(from: 5 * root, to: 9 * root, over: 0.18)
                        ),
                        level: 1,
                        envelope: SoundEnvelope(attack: 0.07, swell: 1.2, decay: 0.07)
                    ),
                    SoundLayer(
                        name: "breath",
                        source: .noise(
                            filter: .bandPass(resonance: 1.2, steep: true),
                            frequency: .rising(from: 10 * root, to: 16 * root, over: 0.18)
                        ),
                        level: 0.25,
                        envelope: SoundEnvelope(attack: 0.08, swell: 1.2, decay: 0.05)
                    ),
                    SoundLayer(
                        name: "undertone",
                        source: .tone(
                            pitch: .rising(from: 3 * root, to: 3.8 * root, over: 0.15),
                            harmonics: [.init(multiple: 3, level: 0.2)]
                        ),
                        level: 0.12,
                        envelope: SoundEnvelope(attack: 0.05, decay: 0.07)
                    ),
                ],
                variation: Self.variation
            )

        case .listOut:
            // The release made small: the same band starts at once and falls as the item flies
            // back, its faint tone dropping as the bonk's does.
            return SoundPatch(
                name: rawValue,
                duration: 0.32,
                peak: Self.subtlePeak,
                contour: nil,
                fade: 0.1,
                layers: [
                    SoundLayer(
                        name: "air",
                        source: .noise(
                            filter: .bandPass(resonance: 1.5, steep: true),
                            frequency: .settling(from: 9 * root, to: 4.5 * root, over: 0.09)
                        ),
                        level: 1,
                        envelope: SoundEnvelope(attack: 0.025, decay: 0.08)
                    ),
                    SoundLayer(
                        name: "breath",
                        source: .noise(
                            filter: .bandPass(resonance: 1.1, steep: true),
                            frequency: .settling(from: 16 * root, to: 8 * root, over: 0.09)
                        ),
                        level: 0.25,
                        envelope: SoundEnvelope(attack: 0.025, decay: 0.06)
                    ),
                    SoundLayer(
                        name: "undertone",
                        source: .tone(
                            pitch: .settling(from: 3.8 * root, to: 3 * root, over: 0.06),
                            harmonics: [.init(multiple: 3, level: 0.2)]
                        ),
                        level: 0.12,
                        envelope: SoundEnvelope(attack: 0.02, decay: 0.08)
                    ),
                ],
                variation: Self.variation
            )
        }
    }
}
