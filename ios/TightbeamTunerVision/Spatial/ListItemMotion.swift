import RealityKit
import SwiftUI

/// How list items fly in and out: the search matches rise out of the search field to their rows
/// and sink back into it, and the arm list's rows fly outward from the arm to their places and
/// back. Each item fades as it travels, a little after the one before it.
enum ListItemMotion {
    /// Damped like the follow springs (`SpringPoseFollower.dampingRatio`, 0.7), so items settle
    /// with the same slight overshoot as everything else that springs in the Immersive Space.
    static let duration: TimeInterval = 0.38
    static let animation = Animation.spring(duration: duration, bounce: 0.3)
    /// Between one item starting and the next, in a list of up to five.
    static let stagger: TimeInterval = 0.035

    /// Between one item starting and the next in a list of `count`. A list longer than five starts
    /// its items closer together, so all of them are on their way in the time five take.
    static func stagger(of count: Int) -> TimeInterval {
        count > 5 ? stagger * 4 / TimeInterval(count - 1) : stagger
    }

    /// How long item `index` of a list of `count` waits before it starts.
    static func delay(forItemAt index: Int, of count: Int) -> TimeInterval {
        stagger(of: count) * TimeInterval(index)
    }

    /// How loud each of `count` items' swooshes is. Separate takes of noise add in power, so past
    /// five items each is quieter by the square root of their number: together they stay as loud
    /// as five at full level.
    static func swooshGain(of count: Int) -> Double {
        count > 5 ? (5 / Double(count)).squareRoot() : 1
    }
}

/// One list item starting to fly in or out. The sound engine turns it into a swoosh that comes
/// from the moving item.
struct ListItemMotionEvent {
    enum List: Equatable, Sendable {
        case immersiveSearch
        case armRecents
    }

    enum Direction: Equatable, Sendable {
        case appear
        case disappear
    }

    let list: List
    let direction: Direction
    /// The list's own entity: the search field or the arm list, which moves with the head or hand.
    let entity: Entity
    /// Where the item starts and ends, in meters in `entity`'s space (x right, y up).
    let from: SIMD3<Float>
    let to: SIMD3<Float>
    let duration: TimeInterval
    /// Scales the swoosh, for an item that is one of many sounding together.
    var gain: Double = 1
}

/// The call point for the swooshes: called once for each item at the moment its motion starts.
@MainActor
enum ListItemMotionSound {
    static func itemMotionStarted(_ event: ListItemMotionEvent) {
        ListItemSwoosh.play(event)
    }
}

/// An item's motion as the list's view sees it, in view points from the list's center, y up.
/// The Immersive Space turns it into an event on the list's entity.
struct ListItemMotionPoints {
    let direction: ListItemMotionEvent.Direction
    let from: CGPoint
    let to: CGPoint
    var gain: Double = 1

    func event(
        list: ListItemMotionEvent.List,
        entity: Entity,
        pointsPerMeter: Float = ImmersiveSpotlightHUD.pointsPerMeter
    ) -> ListItemMotionEvent {
        func meters(_ point: CGPoint) -> SIMD3<Float> {
            SIMD3(Float(point.x), Float(point.y), 0) / pointsPerMeter
        }
        return ListItemMotionEvent(
            list: list,
            direction: direction,
            entity: entity,
            from: meters(from),
            to: meters(to),
            duration: ListItemMotion.duration,
            gain: gain
        )
    }
}

/// Fades an item in while it travels from `offset` to its place, and back out the same way.
struct ListItemFlyTransition: Transition {
    /// From the item's place to where it comes from and goes back to, in view points.
    let offset: CGSize
    let delay: TimeInterval

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .offset(phase.isIdentity ? .zero : offset)
            .animation(ListItemMotion.animation.delay(delay), value: phase)
    }
}

extension View {
    /// Shows or hides an item that is always in the list, flying it from `offset` to its place
    /// and back, fading as it goes.
    func listItemFlight(shown: Bool, offset: CGSize, delay: TimeInterval) -> some View {
        self
            .opacity(shown ? 1 : 0)
            .offset(shown ? .zero : offset)
            .animation(ListItemMotion.animation.delay(delay), value: shown)
    }
}
