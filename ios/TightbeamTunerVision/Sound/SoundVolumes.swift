import Foundation

/// The volumes set in Settings, kept across launches: one for each sound, and a master over all
/// of them. A sound that has not been set plays at its default.
@MainActor
struct SoundVolumes {
    static let masterKey = "soundVolume.master"

    static func key(for sound: TunerSound) -> String {
        "soundVolume.\(sound.rawValue)"
    }

    var defaults: UserDefaults = .standard

    func volume(of sound: TunerSound) -> Double {
        defaults.object(forKey: Self.key(for: sound)) as? Double ?? sound.defaultVolume
    }

    var master: Double {
        defaults.object(forKey: Self.masterKey) as? Double ?? SoundVolume.defaultMaster
    }

    /// What to multiply a take of `sound` by to play it as loud as it is set, under the master.
    func gain(of sound: TunerSound) -> Double {
        SoundVolume.gain(for: volume(of: sound)) * SoundVolume.gain(for: master)
    }
}
