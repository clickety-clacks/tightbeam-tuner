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
    /// Whether a fist is held that forms a ring once `holdDuration` has passed.
    var isForming: Bool { candidate != nil }
    private var armListLastShown: [HandSide: TimeInterval] = [:]
    /// Closed hands that may not form a ring until they open.
    private var ignoredUntilOpen: Set<HandSide> = []
    private var wasClosed: Set<HandSide> = []
    /// The ring needs a tracked palm to draw, but losing that palm is not an observed opening.
    private var lastObservedFists: Set<HandSide> = []

    init(detector: FistDetector = FistDetector()) {
        self.detector = detector
    }

    private func isClosedFist(_ sample: HandJointSample, on side: HandSide) -> Bool {
        detector.isClosedFist(sample, wasClosed: wasClosed.contains(side))
    }

    func ownsIndicatorInput(on side: HandSide, sample: HandJointSample?) -> Bool {
        // Claim immediately on a closed sample. Let the frame observe an opening before
        // relinquishing ownership, so a terminal input arriving during reopening cannot win.
        if lastObservedFists.contains(side) { return true }
        return sample.map { detector.isClosedFist($0) } ?? false
    }

    mutating func reset() {
        engagedHand = nil
        candidate = nil
        armListLastShown = [:]
        ignoredUntilOpen = []
        wasClosed = []
        lastObservedFists = []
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
            if let hand {
                if detector.isClosedFist(hand, wasClosed: lastObservedFists.contains(side)) {
                    lastObservedFists.insert(side)
                } else {
                    lastObservedFists.remove(side)
                }
            }
            guard let hand, isClosedFist(hand, on: side) else {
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
/// left-side ones the left, in the vertical order of their usual places. They go evenly round the
/// side; indicators that would collide are spread apart by the least total movement.
enum PeripheralIndicatorRing {
    /// Roughly half the width of a closed fist, in meters.
    static let fistRadius: Float = 0.05
    /// Space between the fist and each indicator beside it, in radians.
    static let gap: Float = 1 * .pi / 180

    /// Room left round a flag for its flame, lit or not.
    static let flameAngle = atan(Float(PeripheralIndicatorBubble.haloWidth) / ImmersiveSpotlightHUD.pointsPerMeter / PeripheralIndicatorLayout.distance)

    /// Radius of the ball round the fist's palm center, which takes in the curled fingers and
    /// the thumb across them.
    static let fistBallRadius: Float = 0.06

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
