import simd

enum HandSide: String, Equatable, Sendable {
    case left
    case right
}

/// Decides when the arm list shows and where it goes: beside a hand that is open, its index finger
/// free to pinch, with its palm turned toward the user's face, on the little-finger side, turning with the hand.
struct PalmPanelDetector: Sendable {
    /// Fingertips farther from the palm than this, in hand lengths (wrist to middle knuckle), count
    /// as extended. A closed fist's are about half a hand length away; an open hand's well over one.
    static let openTipRatio: Float = 1.0
    /// Once open, a hand stays open until its fingertips come this close, so it does not flicker.
    static let stayOpenTipRatio: Float = 0.85
    /// The palm faces the user when it points within this angle of their head.
    static let facingAngle: Float = 45 * .pi / 180
    /// Once shown, the list stays until the palm turns this far away.
    static let stayFacingAngle: Float = 60 * .pi / 180
    /// The list is seen at arm's length, about 0.4 m away, where the search field is about 1.1 m
    /// away. Drawn at this scale, its text looks the same size as the field's.
    static let panelScale: Float = 0.4
    /// Distance from the palm's center to the list's center, sideways toward the little finger:
    /// half a hand's width, half the list's width and a small gap.
    static let sideOffset: Float = 0.05
        + Float(ImmersivePalmPanel.size.width / 2) / ImmersiveSpotlightHUD.pointsPerMeter * panelScale + 0.02
    /// Distance from the palm's center to the list's center, along the hand toward the fingertips.
    /// A full list then ends about level with the wrist, and starts above the fingertips.
    static let fingerOffset: Float = 0.06

    private(set) var shownHand: HandSide?

    /// The hand the list is beside this frame, or nil when neither hand is open toward the face.
    @discardableResult
    mutating func update(
        left: HandJointSample?,
        right: HandJointSample?,
        headPosition: SIMD3<Float>
    ) -> (side: HandSide, hand: HandJointSample)? {
        func qualifies(_ side: HandSide, _ hand: HandJointSample?) -> Float? {
            guard let hand else { return nil }
            let shown = shownHand == side
            guard Self.isOpen(hand, wasOpen: shown),
                  let facing = Self.facingAngle(of: hand, side: side, headPosition: headPosition),
                  facing <= (shown ? Self.stayFacingAngle : Self.facingAngle) else { return nil }
            return facing
        }
        let leftFacing = qualifies(.left, left)
        let rightFacing = qualifies(.right, right)

        let side: HandSide?
        if let shownHand, (shownHand == .left ? leftFacing : rightFacing) != nil {
            side = shownHand
        } else if let leftFacing, let rightFacing {
            side = leftFacing <= rightFacing ? .left : .right
        } else {
            side = leftFacing != nil ? .left : (rightFacing != nil ? .right : nil)
        }
        shownHand = side
        guard let side, let hand = side == .left ? left : right else { return nil }
        return (side, hand)
    }

    mutating func reset() {
        shownHand = nil
    }

    /// The middle, ring and little fingers extended. The index finger is left out on purpose: it
    /// and the thumb pinch to tap a row, so the hand holding the list may tap it without the list
    /// vanishing mid-pinch. A fist still curls all three, so it never counts as open.
    static func isOpen(_ hand: HandJointSample, wasOpen: Bool) -> Bool {
        let handLength = simd_distance(hand.wrist, hand.middleKnuckle)
        guard handLength > 0.03 else { return false }
        let limit = wasOpen ? stayOpenTipRatio : openTipRatio
        return [hand.middleTip, hand.ringTip, hand.littleTip].allSatisfy {
            simd_distance($0, hand.palmCenter) / handLength > limit
        }
    }

    /// The way the palm faces, out of the palm's side of the hand.
    static func palmNormal(of hand: HandJointSample, side: HandSide) -> SIMD3<Float>? {
        let toIndex = hand.indexKnuckle - hand.wrist
        let toLittle = hand.littleKnuckle - hand.wrist
        let normal = side == .right ? simd_cross(toIndex, toLittle) : simd_cross(toLittle, toIndex)
        let length = simd_length(normal)
        return length > 1e-6 ? normal / length : nil
    }

    /// Angle between where the palm faces and the user's head.
    static func facingAngle(of hand: HandJointSample, side: HandSide, headPosition: SIMD3<Float>) -> Float? {
        guard let normal = palmNormal(of: hand, side: side) else { return nil }
        let toHead = headPosition - hand.palmCenter
        let distance = simd_length(toHead)
        guard distance > 1e-4 else { return nil }
        return acos(min(max(simd_dot(normal, toHead / distance), -1), 1))
    }

    /// Where the list goes, held in the hand's own frame so that turning or tilting the hand turns
    /// the list with it, as if it were fixed to the hand:
    /// - its face (+Z) points where the palm faces, so it faces the user whenever the palm does;
    /// - its up (+Y) runs from the wrist toward the middle knuckle, so tilting the hand sideways
    ///   rolls the text with it;
    /// - its center sits beside the palm on the little-finger side, up toward the fingertips, in
    ///   the palm's plane.
    /// The list only shows while the palm faces the user (`facingAngle`, `stayFacingAngle`), so its
    /// text always faces them. Without a palm direction (a degenerate sample) it stands upright and
    /// faces the head.
    static func panelTransform(beside hand: HandJointSample, side: HandSide, headPosition: SIMD3<Float>) -> simd_float4x4 {
        trackedPanelTransform(beside: hand, side: side) ?? facingTransform(at: hand.palmCenter, toward: headPosition)
    }

    /// The panel's pose when the joints define a usable hand frame.
    static func trackedPanelTransform(beside hand: HandJointSample, side: HandSide) -> simd_float4x4? {
        let fingers = hand.middleKnuckle - hand.wrist
        guard let forward = palmNormal(of: hand, side: side),
              simd_length(fingers - simd_dot(fingers, forward) * forward) > 1e-6 else {
            return nil
        }
        let up = simd_normalize(fingers - simd_dot(fingers, forward) * forward)
        let right = simd_cross(up, forward)
        // Index and little knuckles both span the palm's plane, so this already lies in it.
        let toLittle = simd_normalize(hand.littleKnuckle - hand.indexKnuckle)
        return simd_float4x4(
            SIMD4(right, 0),
            SIMD4(up, 0),
            SIMD4(forward, 0),
            SIMD4(hand.palmCenter + toLittle * sideOffset + up * fingerOffset, 1)
        )
    }

    /// An upright transform at `position` whose +Z faces `target`.
    static func facingTransform(at position: SIMD3<Float>, toward target: SIMD3<Float>) -> simd_float4x4 {
        var forward = target - position
        if simd_length(forward) < 1e-4 { forward = SIMD3(0, 0, 1) }
        forward = simd_normalize(forward)
        var right = simd_cross(SIMD3<Float>(0, 1, 0), forward)
        right = simd_length(right) > 1e-4 ? simd_normalize(right) : SIMD3(1, 0, 0)
        let up = simd_cross(forward, right)
        return simd_float4x4(
            SIMD4(right, 0),
            SIMD4(up, 0),
            SIMD4(forward, 0),
            SIMD4(position, 1)
        )
    }
}
