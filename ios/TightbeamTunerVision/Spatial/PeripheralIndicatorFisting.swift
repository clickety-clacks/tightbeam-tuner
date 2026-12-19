import Foundation
import simd

/// Fisting: one closed fist, either hand, pulls the off-screen indicators into a ring around it,
/// a pie menu to look at and pinch, until the fist opens.
///
/// It must not be mistaken for the start of the two-fist turntable grab, or for a hand closing
/// after showing the arm list:
/// - The fist must be held for `holdDuration` with the other hand open before the ring forms, so
///   two fists closed together go straight to the turntable.
/// - A second fist at any time hands over to the turntable: the ring lets go. A fist left closed
///   after the turntable lets go does not form a ring until it opens and closes again.
/// - A hand that showed the arm list within `armListGrace` before closing does not form a ring
///   until it opens and closes again.
/// - Dragging a window, or carrying one out of one of the ring's own indicators by a long pinch,
///   keeps the ring, round the fist until the fist opens. Resizing a window lets it go, and no new
///   ring forms while a window is being moved or resized.
struct FistingGesture: Sendable {
    /// How long one fist must be held, with the other hand open, before the ring forms.
    static let holdDuration: TimeInterval = 0.25
    /// A fist closed this soon after its hand showed the arm list is that hand putting the list
    /// away, not fisting.
    static let armListGrace: TimeInterval = 0.5

    let detector: FistDetector

    /// The hand holding the ring, while it lasts.
    private(set) var engagedHand: HandSide?
    private var candidate: (side: HandSide, since: TimeInterval)?
    private var armListLastShown: [HandSide: TimeInterval] = [:]
    /// Closed hands that may not form a ring until they open.
    private var ignoredUntilOpen: Set<HandSide> = []
    private var wasClosed: Set<HandSide> = []

    init(detector: FistDetector = FistDetector()) {
        self.detector = detector
    }

    mutating func reset() {
        engagedHand = nil
        candidate = nil
        armListLastShown = [:]
        ignoredUntilOpen = []
        wasClosed = []
    }

    /// Evaluates one frame and returns the fist holding the ring, or nil when there is none.
    /// `isDraggingWindow` is whether a hand has a window in any way, and `keepsRing` whether a ring
    /// already formed stays while it does: when it is dragging or carrying the window.
    mutating func update(
        left: HandJointSample?,
        right: HandJointSample?,
        armListHand: HandSide?,
        isTurntableGrabbed: Bool,
        isDraggingWindow: Bool,
        keepsRing: Bool = false,
        timestamp: TimeInterval
    ) -> (side: HandSide, hand: HandJointSample)? {
        if let armListHand { armListLastShown[armListHand] = timestamp }
        var closed: [HandSide: HandJointSample] = [:]
        for (side, hand) in [(HandSide.left, left), (.right, right)] {
            guard let hand, detector.isClosedFist(hand, wasClosed: wasClosed.contains(side)) else {
                ignoredUntilOpen.remove(side)
                continue
            }
            closed[side] = hand
        }
        wasClosed = Set(closed.keys)

        // Two fists are the turntable's. A window dragged or carried during a gather keeps the ring.
        let ringStays = keepsRing && engagedHand != nil
        if isTurntableGrabbed || closed.count == 2 || (isDraggingWindow && !ringStays) {
            engagedHand = nil
            candidate = nil
            ignoredUntilOpen.formUnion(closed.keys)
            return nil
        }

        if let engagedHand {
            if let hand = closed[engagedHand] { return (engagedHand, hand) }
            self.engagedHand = nil
        }
        // No new ring while a window is being moved.
        if isDraggingWindow {
            candidate = nil
            ignoredUntilOpen.formUnion(closed.keys)
            return nil
        }

        guard let entry = closed.first, !ignoredUntilOpen.contains(entry.key) else {
            candidate = nil
            return nil
        }
        let side = entry.key
        let hand = entry.value
        if let shown = armListLastShown[side], timestamp - shown <= Self.armListGrace {
            ignoredUntilOpen.insert(side)
            candidate = nil
            return nil
        }
        guard let since = candidate.flatMap({ $0.side == side ? $0.since : nil }) else {
            candidate = (side, timestamp)
            return nil
        }
        guard timestamp - since >= Self.holdDuration else { return nil }
        engagedHand = side
        self.candidate = nil
        return (side, hand)
    }
}

/// What the ring of indicators around a fist is laid out with (`arrange` in `GatherRing.swift`).
///
/// Each indicator keeps its side: right-side indicators go round the right of the fist and
/// left-side ones the left. Within its side, an indicator aims for the direction of its usual
/// place as seen from the fist, so the vertical order on each side is kept; indicators that would
/// collide are spread apart by the least total movement.
enum PeripheralIndicatorRing {
    /// Roughly half the width of a closed fist, in meters.
    static let fistRadius: Float = 0.05
    /// Space between the fist and the ring, seen flat, and each indicator, in radians.
    static let gap: Float = 1 * .pi / 180
    /// However close to level with the fist an indicator's usual place is, it aims at least this
    /// far toward its own side, so it stays on that side of the fist.
    static let minimumSideward: Float = 10 * .pi / 180

    /// Room left round a flag for its flame, lit or not.
    static let flameAngle = atan(Float(PeripheralIndicatorBubble.haloWidth) / ImmersiveSpotlightHUD.pointsPerMeter / PeripheralIndicatorLayout.distance)

    /// Part of a hand or arm, as a ball.
    struct ArmBall: Equatable, Sendable {
        var center: SIMD3<Float>
        var radius: Float
    }

    /// Radius of the ball round the fist's palm center, which takes in the curled fingers and
    /// the thumb across them.
    static let fistBallRadius: Float = 0.06
    /// Radius of a ball round each tracked knuckle, fingertip and the wrist.
    static let jointBallRadius: Float = 0.03
    /// The forearm, from the wrist to the elbow, as balls of this radius every `forearmStep`.
    static let forearmLength: Float = 0.3
    static let forearmRadius: Float = 0.05
    static let forearmStep: Float = 0.02
    /// How far in front of the arm the ring and indicators are drawn.
    static let armClearance: Float = 0.01

    /// The hand and forearm as balls, in the hand's own space. The forearm runs from the wrist
    /// toward the tracked forearm point, or away from the knuckles when that is not tracked.
    static func armBalls(_ hand: HandJointSample) -> [ArmBall] {
        var balls = [ArmBall(center: hand.palmCenter, radius: fistBallRadius)]
        for joint in [hand.wrist, hand.indexKnuckle, hand.indexTip, hand.middleKnuckle, hand.middleTip,
                      hand.ringKnuckle, hand.ringTip, hand.littleKnuckle, hand.littleTip] {
            balls.append(ArmBall(center: joint, radius: jointBallRadius))
        }
        let along = hand.forearm.map { $0 - hand.wrist } ?? (hand.wrist - hand.middleKnuckle)
        guard simd_length(along) > 1e-4 else { return balls }
        let direction = simd_normalize(along)
        var reach: Float = 0
        while reach <= forearmLength {
            balls.append(ArmBall(center: hand.wrist + direction * reach, radius: forearmRadius))
            reach += forearmStep
        }
        return balls
    }

    /// How far along `direction` (a unit vector from the head) the first ball in `arm` begins, if
    /// the ray meets one.
    static func nearestHit(along direction: SIMD3<Float>, arm: [ArmBall]) -> Float? {
        var nearest: Float?
        for ball in arm {
            let along = simd_dot(direction, ball.center)
            let off = simd_length_squared(ball.center) - along * along
            let squaredRadius = ball.radius * ball.radius
            guard off < squaredRadius else { continue }
            let entry = along - (squaredRadius - off).squareRoot()
            guard entry > 0 else { continue }
            nearest = min(nearest ?? entry, entry)
        }
        return nearest
    }

    /// Moves sorted `wanted` angles the least (in total squared distance) so neighbours are at
    /// least `spacing` apart and all stay within `range`.
    static func spread(_ wanted: [Float], spacing: Float, within range: ClosedRange<Float>) -> [Float] {
        // With each angle less its place times the spacing, the spacing rule says the values must
        // not decrease: pool adjacent values that do, replacing them with their mean.
        var blocks: [(sum: Float, count: Int)] = []
        for (index, angle) in wanted.enumerated() {
            blocks.append((angle - Float(index) * spacing, 1))
            while blocks.count > 1,
                  blocks[blocks.count - 2].sum / Float(blocks[blocks.count - 2].count)
                    > blocks[blocks.count - 1].sum / Float(blocks[blocks.count - 1].count) {
                let last = blocks.removeLast()
                blocks[blocks.count - 1].sum += last.sum
                blocks[blocks.count - 1].count += last.count
            }
        }
        let lowest = range.lowerBound
        let highest = max(range.upperBound - Float(wanted.count - 1) * spacing, lowest)
        var result: [Float] = []
        for block in blocks {
            let value = min(max(block.sum / Float(block.count), lowest), highest)
            for _ in 0..<block.count { result.append(value + Float(result.count) * spacing) }
        }
        return result
    }
}
