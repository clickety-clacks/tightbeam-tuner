import RealityKit
import SwiftUI

/// The sound volumes in Settings: a master over every sound, then each sound on its own slider.
/// Moving a slider plays its sound at the volume being set, and the master plays the flame.
struct SoundVolumeSection: View {
    @Environment(\.soundPreviewSource) private var source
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
            Text("Sound")
        } footer: {
            Text("How loud each sound in Immersive is. Moving a slider plays its sound. Master turns all of them down together.")
        }
    }

    private func play(_ sound: TunerSound) {
        SoundEngine.shared.volumesChanged()
        guard let source else { return }
        preview.play(sound, from: source)
    }
}

extension EnvironmentValues {
    /// The entity the sounds played while setting a volume come from. The Immersive Space sets
    /// it to Settings' window there; outside it Settings makes its own (`playsSoundPreviews`).
    @Entry var soundPreviewSource: Entity? = nil
}

extension View {
    /// Has the sounds played while setting a volume come from behind this view, unless something
    /// around it says where they come from. For what stays put: a list drops what it scrolls away,
    /// and the sounds with it.
    func playsSoundPreviews() -> some View { modifier(SoundPreviewPlace()) }
}

private struct SoundPreviewPlace: ViewModifier {
    @Environment(\.soundPreviewSource) private var around
    @State private var here = Entity()

    func body(content: Content) -> some View {
        content
            .environment(\.soundPreviewSource, around ?? here)
            .background {
                if around == nil {
                    RealityView { $0.add(here) }
                        .frame(width: 1, height: 1)
                        .allowsHitTesting(false)
                }
            }
    }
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
    let range: ClosedRange<Double>
    let moved: () -> Void
    @AppStorage private var volume: Double

    init(title: String, key: String, volume: Double, range: ClosedRange<Double>, moved: @escaping () -> Void) {
        self.title = title
        self.range = range
        self.moved = moved
        _volume = AppStorage(wrappedValue: volume, key)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            // The speakers stand beside the slider: as its ends they are read out in its name.
            HStack(spacing: 8) {
                Image(systemName: "speaker.fill").font(.caption).accessibilityHidden(true)
                Slider(value: $volume, in: range) { Text(title) }
                    .accessibilityValue(Text(String(format: "%.0f%%", volume * 100)))
                Image(systemName: "speaker.wave.3.fill").font(.caption).accessibilityHidden(true)
            }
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
