import Foundation
import SwiftUI

/// How the flames look, each set on its own slider in Settings. All but the distance start as the
/// flames were designed. The colors say what the agent is doing, so they are not among them.
enum FlameSetting: String, CaseIterable, Identifiable {
    /// How far a window's flame reaches from its edge, in points. Only the picture: nothing is
    /// placed, covered or pinched by it. An indicator's flame keeps its own small band.
    case distance
    /// How fast the flames rise and drift.
    case speed
    /// How big each tongue is.
    case size
    /// How much the flames waver, and how quickly.
    case flicker
    case brightness

    var id: Self { self }
    var key: String { "flame.\(rawValue)" }

    /// The band, in points, that the flames around windows were designed in.
    private static let designedReach: Double = 76

    /// The distance is in points; the others multiply the flames as designed.
    var defaultValue: Double {
        self == .distance ? 1.5 * Self.designedReach : 1
    }

    var range: ClosedRange<Double> {
        switch self {
        case .distance: 0.5 * Self.designedReach...3 * Self.designedReach
        case .speed: 1.0 / 3...3
        case .size: 0.5...2
        case .flicker: 0...3
        case .brightness: 0.25...2
        }
    }

    var title: String { rawValue.capitalized }

    /// What the ends of the slider are called.
    var ends: (low: String, high: String) {
        switch self {
        case .distance: ("Near", "Far")
        case .speed: ("Slow", "Fast")
        case .size: ("Small", "Big")
        case .flicker: ("Steady", "Lively")
        case .brightness: ("Dim", "Bright")
        }
    }
}

extension AppStorage where Value == Double {
    /// What a flame setting is set to, changing as its slider moves.
    init(_ setting: FlameSetting) {
        self.init(wrappedValue: setting.defaultValue, setting.key)
    }
}

/// A clock that can be sped up and slowed down. It goes on from where it is at the new rate, so
/// flames that move by it never jump.
struct FlameClock {
    private var start = Date(timeIntervalSinceReferenceDate: 0)
    private var atStart: TimeInterval = 0
    private var rate: Double = 1

    /// The time on the clock at `date`, with the clock going at `rate` from then on.
    mutating func time(at date: Date, rate: Double) -> TimeInterval {
        let time = atStart + date.timeIntervalSince(start) * self.rate
        if rate != self.rate { (start, atStart, self.rate) = (date, time, rate) }
        return time
    }
}
