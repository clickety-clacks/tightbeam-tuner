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
/// - Dragging a window lets the ring go, except a window carried out of one of the ring's own
///   indicators by a long pinch: the ring stays round the fist until the fist opens.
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
    mutating func update(
        left: HandJointSample?,
        right: HandJointSample?,
        armListHand: HandSide?,
        isTurntableGrabbed: Bool,
        isDraggingWindow: Bool,
        isCarryingFromIndicator: Bool = false,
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

        // Two fists are the turntable's. A window carried out of the ring keeps the ring.
        let carryKeepsRing = isCarryingFromIndicator && engagedHand != nil
        if isTurntableGrabbed || closed.count == 2 || (isDraggingWindow && !carryKeepsRing) {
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

/// Where each indicator goes in the ring around a fist.
///
/// The ring is centered on the fist, at the fist's distance, and the indicators keep their
/// apparent size there. Each keeps its side: right-side indicators go round the right half of the
/// ring and left-side ones the left half. Within its half, an indicator aims for the direction of
/// its usual place as seen from the fist, so the vertical order on each side is kept; indicators
/// that would collide are spread apart by the least total movement. The ring is just big enough
/// to clear the fist and keep every label clear of the others.
enum PeripheralIndicatorRing {
    /// Roughly half the width of a closed fist, in meters.
    static let fistRadius: Float = 0.05
    /// Space between the fist and the nearest edge of each indicator, in radians.
    static let gap: Float = 1 * .pi / 180
    /// However close to level with the fist an indicator's usual place is, it aims at least this
    /// far toward its own side, so it stays on that side of the fist.
    static let minimumSideward: Float = 10 * .pi / 180

    /// `fist` is the fist's position in the head space the indicators ride in.
    static func layout(natural: [PeripheralIndicatorTarget], fist: SIMD3<Float>) -> [PeripheralIndicatorTarget] {
        arrange(natural: natural, fist: fist).targets
    }

    /// The ring's indicators, and the angular radius of the circle round the fist that each
    /// one's nearest edge sits on.
    static func arrange(
        natural: [PeripheralIndicatorTarget],
        fist: SIMD3<Float>
    ) -> (targets: [PeripheralIndicatorTarget], radius: Float) {
        let distance = max(simd_length(fist), 0.1)
        guard !natural.isEmpty else { return ([], atan(fistRadius / distance) + gap) }
        let center = HeadSpace.angles(of: fist)
        let half = PeripheralIndicatorLayout.indicatorHalfAngles

        let left = natural.filter { $0.side == .left }
        let right = natural.filter { $0.side == .right }
        // Spacing that lets the fuller side fit in its half of the ring.
        let spacing = Float.pi / Float(max(left.count, right.count, 3))
        var angleByID: [String: Float] = [:]
        for (items, mirrored) in [(right, false), (left, true)] where !items.isEmpty {
            // Angles measured on the right half, from straight down (-pi/2) to straight up.
            let wanted = items.map { item -> (id: String, angle: Float) in
                let offset = item.angles - center
                return (item.agentID, atan2(offset.y, max(abs(offset.x), minimumSideward)))
            }.sorted { ($0.angle, $0.id) < ($1.angle, $1.id) }
            let placed = spread(
                wanted.map(\.angle),
                spacing: spacing,
                within: (-Float.pi / 2 + spacing / 2)...(Float.pi / 2 - spacing / 2)
            )
            for (item, angle) in zip(wanted, placed) {
                angleByID[item.id] = mirrored ? .pi - angle : angle
            }
        }

        let angles = natural.map { angleByID[$0.agentID] ?? 0 }
        // Each indicator's nearest edge sits on a circle around the fist. The circle starts just
        // clear of the fist and widens until no two indicators overlap. Neighbours are at least
        // `spacing` apart round the ring, so widening always parts them.
        var radius = atan(fistRadius / distance) + gap
        var offsets: [SIMD2<Float>] = []
        while true {
            offsets = angles.map { offset(along: $0, clearing: radius, half: half) }
            let crowded = offsets.indices.contains { i in
                offsets.indices.contains { j in
                    j > i && abs(offsets[i].x - offsets[j].x) < 2 * half.x && abs(offsets[i].y - offsets[j].y) < 2 * half.y
                }
            }
            guard crowded else { break }
            radius += 0.25 * .pi / 180
        }
        let targets = zip(natural, offsets).map { item, offset in
            PeripheralIndicatorTarget(
                agentID: item.agentID,
                side: item.side,
                angles: center + offset,
                opacity: item.opacity,
                distance: distance
            )
        }
        return (targets, radius)
    }

    /// How far out along `angle` an indicator's center must be for its nearest edge to be
    /// `radius` from the fist.
    static func offset(along angle: Float, clearing radius: Float, half: SIMD2<Float>) -> SIMD2<Float> {
        let direction = SIMD2(cos(angle), sin(angle))
        func clearance(_ t: Float) -> Float {
            simd_length(simd_max(simd_abs(t * direction) - half, .zero))
        }
        // Along any direction one component is at least 1/sqrt(2) of the length, so this is far enough.
        var near: Float = 0
        var far = 2 * (radius + max(half.x, half.y))
        for _ in 0..<32 {
            let middle = (near + far) / 2
            if clearance(middle) >= radius { far = middle } else { near = middle }
        }
        return direction * far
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
