import Foundation

/// How rows of windows behave in the Immersive Space. Set in Settings, remembered, and read every
/// frame, so a change applies at once.
enum ImmersiveRowSetting: String, CaseIterable, Identifiable, Sendable {
    /// The level a row rests at, in meters above the eyes.
    case height
    /// How hard a row holds on to the level as two fists pull the next one to it: `RowPaging.pull`.
    case force
    /// How long a window is held still over a row before the row makes room for it, in seconds.
    case hold

    var id: String { rawValue }

    var title: String {
        switch self {
        case .height: "Row height"
        case .force: "Force to switch rows"
        case .hold: "Hold to make room"
        }
    }

    var defaultsKey: String { "immersiveRows.\(rawValue)" }

    var defaultValue: Float {
        switch self {
        case .height: -0.15
        case .force: 1.5
        case .hold: 4
        }
    }

    /// The force runs from half the default to twice it.
    var range: ClosedRange<Float> {
        switch self {
        case .height: -0.5...0.1
        case .force: 0.75...3
        case .hold: 1...8
        }
    }

    func value(in defaults: UserDefaults = .standard) -> Float {
        guard defaults.object(forKey: defaultsKey) != nil else { return defaultValue }
        return Float(defaults.double(forKey: defaultsKey))
    }
}
