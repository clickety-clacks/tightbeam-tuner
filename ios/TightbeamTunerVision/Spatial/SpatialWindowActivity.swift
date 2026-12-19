import CoreGraphics
import Foundation
import simd

/// What decides where a window in the Immersive Space is this frame.
///
/// Every open chat and browser window is in `SpatialTurntableController.windows` and its entity is
/// a child of the turntable root, whatever it is doing; this says who moves it. Each window starts
/// `resting`, and every way of moving one by hand goes through the controller's transitions:
///
/// - `resting` → `dragging` (`beginDrag`), `resizing` (`beginResize`), or `carried(.carrying)`
///   (`beginCarry`).
/// - `dragging` or `resizing` → `resting` when the hand lets go of any drag (`endHandMoves`), or
///   when the hand takes another window by its bar or a corner: one window is held by hand at a
///   time, so a drag whose end never arrived is let go by the next drag or the next drag's end.
/// - `carried(.carrying)` → `carried(.placing)` when the pinch opens (`releaseCarry`), when the
///   indicator holding the pinch is taken away (`indicatorsRemoved`), or when both hands close into
///   fists (`beginTwoHandGrab`): a hand in a fist is not pinching.
/// - `carried(.carrying)` → `carried(.returning)` when the system cancels the pinch (`cancelCarry`).
/// - `carried(.placing)` → `resting` where it was let go, and `carried(.returning)` → `resting`
///   back where it was picked up from, as the morph settles (`stepCarries`).
/// - Any state → `dragging` or `resizing`: taking hold of a window by its bar or a corner always
///   takes it over.
/// - Any state → closed: a window that closes, or every window when the space closes, leaves the
///   list with whatever it was doing.
///
/// Turntable motions (turns, coasts, push and pull, swings to the front) move `resting` windows
/// only; a window in the hand follows the hand.
enum SpatialWindowActivity: Equatable, Sendable {
    /// On the turntable, moved only by the turntable's own motions.
    case resting
    /// Following the hand by its window bar, or during a gather from anywhere on it.
    case dragging
    /// Its size following the hand by a bottom corner; it stays where it is.
    case resizing
    /// Coming out of its off-screen indicator on a long pinch.
    case carried(SpatialWindowCarry)

    var carry: SpatialWindowCarry? {
        if case .carried(let carry) = self { return carry }
        return nil
    }

    /// Going where a pinch takes it, by its bar or out of its indicator. During a gather it stays
    /// fully visible, with no name badge.
    var isMovedByPinch: Bool { self == .dragging || carry != nil }

    /// Moved by the user's hand: the two-fist turntable waits until it is let go.
    var isHeldByHand: Bool {
        switch self {
        case .dragging, .resizing: true
        case .resting, .carried: false
        }
    }
}

/// Where a window sits on the turntable and which way it faces.
struct SpatialWindowPose: Equatable, Sendable {
    var localPosition: SIMD3<Float>
    var localYaw: Float
    var localPitch: Float
    var hasCustomPlacement: Bool
}

/// A window picked up by a long pinch on its off-screen indicator.
struct SpatialWindowCarry: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        /// Held by the pinch, following the hand.
        case carrying
        /// Let go: finishing its growth where it was let go.
        case placing
        /// The pinch was taken away: shrinking back into its indicator.
        case returning
    }

    var phase: Phase = .carrying
    var morph = IndicatorWindowMorph()
    /// The indicator's flag measured in the space, so the window starts exactly as large.
    let flagSize: CGSize
    let pointsLeft: Bool
    /// The window as it was before it was picked up, to put back if the pinch is cancelled.
    let original: SpatialWindowPose
    /// From the window's center to the pinch, in the space, as it was picked up.
    let grabOffset: SIMD3<Float>
    /// Where the pinch is in the space.
    var hand: SIMD3<Float>
}

/// What finished as the carried windows stepped.
enum SpatialCarryOutcome: Equatable, Sendable {
    /// Put down where it was let go.
    case placed(agentID: String)
    /// Back exactly where it was picked up from.
    case returned(agentID: String)
}
