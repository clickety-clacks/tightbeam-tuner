import RealityKit
import SwiftUI

/// The sound volumes in Settings: a master over every sound, then each sound on its own slider.
/// Moving a slider plays its sound at the volume being set, and the master plays the flame.
struct SoundVolumeSection: View {
    /// Settings' own window in the Immersive Space, where the sounds played here come from.
    @Environment(\.soundPreviewSource) private var window
    /// Where they come from outside it: this section, in the window.
    @State private var here = Entity()
    @State private var preview = SoundPreview()

    var body: some View {
        Section {
            VolumeSlider(
                title: "Master", key: SoundVolumes.masterKey,
                volume: SoundVolume.defaultMaster, range: SoundVolume.masterRange
            ) { play(.flameWhump) }
            ForEach(TunerSound.allCases, id: \.self) { sound in
                VolumeSlider(
                    title: sound.title, key: SoundVolumes.key(for: sound),
                    volume: sound.defaultVolume, range: SoundVolume.range
                ) { play(sound) }
            }
        } header: {
            Text("Sound").background {
                if window == nil {
                    RealityView { $0.add(here) }
                        .frame(width: 1, height: 1)
                        .allowsHitTesting(false)
                }
            }
        } footer: {
            Text("How loud each sound in Immersive is. Moving a slider plays its sound. Master turns all of them down together.")
        }
    }

    private func play(_ sound: TunerSound) {
        SoundEngine.shared.volumesChanged()
        preview.play(sound, from: window ?? here)
    }
}

extension EnvironmentValues {
    /// The entity the sounds played while setting a volume come from. The Immersive Space sets
    /// it to Settings' window there; outside it there is none.
    @Entry var soundPreviewSource: Entity? = nil
}

extension TunerSound {
    /// What Settings calls the sound.
    var title: String {
        switch self {
        case .flameWhump: "Flame"
        case .indicatorBonk: "Tap"
        case .gather: "Gather"
        case .release: "Release"
        case .listIn: "List row in"
        case .listOut: "List row out"
        }
    }
}

private struct VolumeSlider: View {
    let title: String
    let key: String
    let range: ClosedRange<Double>
    let moved: () -> Void
    @AppStorage private var volume: Double

    init(title: String, key: String, volume: Double, range: ClosedRange<Double>, moved: @escaping () -> Void) {
        self.title = title
        self.key = key
        self.range = range
        self.moved = moved
        _volume = AppStorage(wrappedValue: volume, key)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            Slider(value: $volume, in: range) {
                Text(title)
            } minimumValueLabel: {
                Image(systemName: "speaker.fill").font(.caption)
            } maximumValueLabel: {
                Image(systemName: "speaker.wave.3.fill").font(.caption)
            }
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(String(format: "%.0f%%", volume * 100)))
            .accessibilityIdentifier(key)
        }
        .onChange(of: volume) { moved() }
    }
}

/// Plays a sound over and over while its volume is being set, one take at a time. However fast
/// the slider moves, a new take starts only once the last has had its stretch, and the last one
/// fades out under it, so takes never pile up. The take after the slider stops plays to its end.
@MainActor
final class SoundPreview {
    /// How long a take plays before the next may start, in seconds.
    static let stretch: TimeInterval = 0.35
    /// How long the take before fades out under a new one, in seconds.
    static let fadeOut: TimeInterval = 0.08

    private let engine: SoundEngine
    private var last: Task<AudioPlaybackController?, Never>?
    private var started: ContinuousClock.Instant?
    private var next: (sound: TunerSound, source: Entity)?
    private var waiting: Task<Void, Never>?

    init(engine: SoundEngine = .shared) {
        self.engine = engine
    }

    /// Plays `sound` from `source` as soon as the take before it has had its stretch. Of several
    /// asked for meanwhile, the latest plays.
    func play(_ sound: TunerSound, from source: Entity) {
        next = (sound, source)
        guard waiting == nil else { return }
        let due = started.map { $0 + .seconds(Self.stretch) } ?? .now
        waiting = Task {
            try? await Task.sleep(until: due, clock: .continuous)
            waiting = nil
            guard let next else { return }
            self.next = nil
            if let last { engine.fadeOut(last, over: Self.fadeOut) }
            last = engine.play(next.sound, on: next.source)
            started = .now
        }
    }
}
