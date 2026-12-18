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
            try write(SoundSynth.render(exact, seed: 0), to: output.appendingPathComponent("\(sound.rawValue)-as-written.wav"))
            for take in 1...max(takes, 1) {
                let samples = SoundSynth.render(sound.patch, seed: UInt64.random(in: .min ... .max))
                try write(samples, to: output.appendingPathComponent("\(sound.rawValue)-take\(take).wav"))
            }
        }
        print(output.path)
    }

    /// 16-bit mono WAV at the synthesizer's sample rate.
    static func write(_ samples: [Float], to url: URL) throws {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let rate = UInt32(SoundSynth.sampleRate)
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
        try data.write(to: url)
    }
}
