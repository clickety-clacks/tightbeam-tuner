import Foundation

// Writes takes of the Vision Pro app's sounds to WAV files, to listen to. Run it through
// `render_tuner_sounds.sh`, which compiles it with the app's own synthesizer.

@main
enum RenderTunerSounds {
    static func main() throws {
        let arguments = CommandLine.arguments
        let output = URL(fileURLWithPath: arguments.count > 1 ? arguments[1] : "tuner-sounds")
        let takes = arguments.count > 2 ? Int(arguments[2]) ?? 4 : 4
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        for sound in TunerSound.allCases {
            var exact = sound.patch
            exact.variation = .none
            let gain = SoundVolume.gain(for: sound.defaultVolume)
            try SoundSynth.wav(SoundSynth.render(exact, seed: 0, gain: gain)).write(to: output.appendingPathComponent("\(sound.rawValue)-as-written.wav"))
            for take in 1...max(takes, 1) {
                let samples = SoundSynth.render(sound.patch, seed: UInt64.random(in: .min ... .max), gain: gain)
                try SoundSynth.wav(samples).write(to: output.appendingPathComponent("\(sound.rawValue)-take\(take).wav"))
            }
        }
        print(output.path)
    }
}
