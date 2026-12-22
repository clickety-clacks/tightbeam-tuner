import Foundation

/// How long the user must keep facing a new heading before Forward follows it, from Settings.
enum ForwardHysteresisSetting {
    static let defaultsKey = "immersiveForwardHysteresis"
    static let title = "Forward hysteresis"
    static let defaultValue: Double = 8
    static let range: ClosedRange<Double> = 2...30

    static func seconds(in defaults: UserDefaults = .standard) -> Double {
        guard defaults.object(forKey: defaultsKey) != nil else { return defaultValue }
        let value = defaults.double(forKey: defaultsKey)
        return value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : defaultValue
    }
}

/// The heading the user has spent most of their recent tracked time facing.
struct GeneralForward {
    private struct Sample {
        let yaw: Float?
        var seconds: Float
    }

    private static let neighborhood: Float = 20 * .pi / 180
    private static let hysteresis: Float = 16 * .pi / 180
    /// The share of the recent history that must be spent near a new heading.
    private static let dwellShare: Float = 0.7
    private static let easingTime: Float = 1.2

    /// The sustained facing, in seconds, a new heading needs before Forward follows it.
    var requiredDwell = Float(ForwardHysteresisSetting.defaultValue)
    private var historyLength: Float { requiredDwell / Self.dwellShare }

    private var history: [Sample] = []
    private var previousYaw: Float?
    private var target: Float = 0
    private(set) var yaw: Float?

    mutating func reset(to yaw: Float) {
        self.yaw = yaw
        target = yaw
        previousYaw = yaw
        // Treat the reset heading as the whole recent history. Looking away briefly
        // immediately after a reset should have the same protection as looking away later.
        history = [Sample(yaw: yaw, seconds: historyLength)]
    }

    mutating func step(rawYaw: Float?, seconds: Float) {
        guard let yaw else {
            if let rawYaw { reset(to: rawYaw) }
            return
        }
        guard seconds > 0, seconds.isFinite else { return }
        // The prior observation represents the interval that just elapsed.
        let duration = min(seconds, historyLength)
        // Only what passes the history's length is dropped: a shorter setting drops the oldest history
        // at once, and a longer one lets the history grow to its new length.
        let kept = history.reduce(0) { $0 + $1.seconds }
        trim(by: max(0, kept + duration - historyLength))
        let previous = previousYaw
        previousYaw = rawYaw
        if let last = history.last, last.yaw == previous {
            history[history.count - 1].seconds += duration
        } else {
            history.append(Sample(yaw: previous, seconds: duration))
        }

        if let rawYaw {
            if abs(Self.angle(rawYaw - target)) >= Self.hysteresis {
                var dwell: Float = 0
                var direction = SIMD2<Float>.zero
                for sample in history {
                    guard let heading = sample.yaw,
                          abs(Self.angle(heading - rawYaw)) <= Self.neighborhood else { continue }
                    dwell += sample.seconds
                    direction += SIMD2(cos(heading), sin(heading)) * sample.seconds
                }
                if dwell >= requiredDwell {
                    let dominant = atan2(direction.y, direction.x)
                    if abs(Self.angle(dominant - target)) >= Self.hysteresis { target = dominant }
                }
            }
            self.yaw = Self.angle(yaw + Self.angle(target - yaw) * (1 - exp(-seconds / Self.easingTime)))
        }
    }

    private mutating func trim(by seconds: Float) {
        var remaining = seconds
        var expired = 0
        for index in history.indices {
            let duration = history[index].seconds
            if duration > remaining {
                history[index].seconds -= remaining
                break
            }
            remaining -= duration
            expired += 1
        }
        history.removeFirst(expired)
    }

    private static func angle(_ radians: Float) -> Float {
        let turn = 2 * Float.pi
        let reduced = radians.truncatingRemainder(dividingBy: turn)
        if reduced > .pi { return reduced - turn }
        if reduced < -.pi { return reduced + turn }
        return reduced
    }
}
