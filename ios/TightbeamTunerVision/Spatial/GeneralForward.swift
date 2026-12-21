import Foundation

/// The heading the user has spent most of their recent tracked time facing.
struct GeneralForward {
    private struct Sample {
        let yaw: Float?
        var seconds: Float
    }

    private static let historyLength: Float = 5
    private static let neighborhood: Float = 20 * .pi / 180
    private static let hysteresis: Float = 16 * .pi / 180
    private static let requiredDwell = historyLength * 0.7
    private static let easingTime: Float = 1.2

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
        history = [Sample(yaw: yaw, seconds: Self.historyLength)]
    }

    mutating func step(rawYaw: Float?, seconds: Float) {
        guard let yaw else {
            if let rawYaw { reset(to: rawYaw) }
            return
        }
        guard seconds > 0, seconds.isFinite else { return }
        // The prior observation represents the interval that just elapsed.
        let duration = min(seconds, Self.historyLength)
        trim(by: duration)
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
                if dwell >= Self.requiredDwell {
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
