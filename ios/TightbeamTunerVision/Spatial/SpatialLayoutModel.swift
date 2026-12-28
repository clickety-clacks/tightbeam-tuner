import CoreGraphics
import Foundation
import simd

// The layout model's per-frame stages: where every window is drawn, on springs, toward targets
// worked out from its real position (its home), the turntable, the eye and the true 3D occlusion
// between windows. `SpatialTurntableController.step` runs them in order, once a frame; rendering
// only reads `drawnWindow`, `drawnScale` and `drawnOpacity`.

/// One damped spring, the same everywhere in the Immersive Space: damping ratio 0.7, as
/// `SpringPoseFollower`, integrated in steps of at most 1/240 s so it is stable at any frame rate.
enum LayoutSpring {
    static let dampingRatio = SpringPoseFollower.dampingRatio
    private static let maxSubstep: Float = 1.0 / 240.0

    /// Advances `value` and `velocity` toward `target` for `deltaTime` seconds at natural frequency
    /// `omega` (radians per second).
    static func step<Value: SIMD>(
        _ value: inout Value, _ velocity: inout Value, toward target: Value, omega: Float, deltaTime: Float
    ) where Value.Scalar == Float {
        let damping = 2 * dampingRatio * omega
        var remaining = max(deltaTime, 0)
        while remaining > 0 {
            let dt = min(remaining, maxSubstep)
            remaining -= dt
            velocity += (omega * omega * (target - value) - damping * velocity) * dt
            value += velocity * dt
        }
    }

    static func step(_ value: inout Float, _ velocity: inout Float, toward target: Float, omega: Float, deltaTime: Float) {
        var v = SIMD2(value, 0), w = SIMD2(velocity, 0)
        step(&v, &w, toward: SIMD2(target, 0), omega: omega, deltaTime: deltaTime)
        value = v.x
        velocity = w.x
    }
}

/// Where a window is drawn, and how fast that is changing: its spring's state, in turntable space.
struct DrawnWindow: Equatable, Sendable {
    var position: SIMD3<Float>
    var velocity: SIMD3<Float> = .zero
    /// Yaw and pitch, as the window's own `localYaw` and `localPitch`.
    var angles: SIMD2<Float>
    var angularVelocity: SIMD2<Float> = .zero
    var radialVelocity: Float = 0
    /// Scale and opacity: a window popping in starts small and clear and springs to 1 and 1.
    var appearance: SIMD2<Float> = .one
    var appearanceVelocity: SIMD2<Float> = .zero
    /// The drawn scale, and how far along its way to the Depth distance the window is drawn, from
    /// 0 where it stands to 1 at the Depth distance from the head. Nil until the first frame.
    var viewEffects: SIMD2<Float>?
    var viewEffectsVelocity: SIMD2<Float> = .zero
    /// While Depth eases out of a window that a hand, the fists or a coast is moving, the travel it
    /// had then per unit of progress. Its Depth then shrinks only as the progress does, so the window
    /// follows the motion one to one. Nil once that Depth is gone or handed back to the target.
    var depthReach: Float?

    init(_ window: SpatialChatWindow, poppingIn: Bool = false) {
        position = window.localPosition
        angles = SIMD2(window.localYaw, window.localPitch)
        if poppingIn { appearance = SIMD2(SpatialTurntableController.popInStartScale, 0) }
    }

    /// At rest where the window is: as it is held by hand, or once its spring has settled.
    mutating func snapPose(to window: SpatialChatWindow) {
        position = window.localPosition
        angles = SIMD2(window.localYaw, window.localPitch)
        velocity = .zero
        angularVelocity = .zero
        radialVelocity = 0
    }

    var isPoseAtRest: Bool { velocity == .zero && angularVelocity == .zero && radialVelocity == 0 }
}

/// Where a resting window stands for now, beside its own place, which this never changes: worked out
/// from all the windows' own places and sizes every frame (`updateTemporaryPlaces`).
struct TemporaryPlace: Equatable, Sendable {
    /// How far it peeks from there, if it would be out of sight.
    var peek: WindowPeek?
    /// Where that puts it.
    var position: SIMD3<Float>
}

/// Windows at about the same height, all the way round the user.
struct SpatialRow: Equatable, Sendable {
    let agentIDs: Set<String>
    /// The average height of its windows' middles: the height that comes to the level rows rest at, so
    /// that the windows keep their small differences.
    let height: Float

    init(_ windows: [SpatialChatWindow]) {
        agentIDs = Set(windows.map(\.agentID))
        height = windows.reduce(0) { $0 + $1.localPosition.y } / Float(windows.count)
    }
}

/// The rows going by the level they rest at, `SpatialTurntableController.rowLevel`, once two
/// fists let go of them, like the Price Is Right wheel. Each row pulls itself to the level, so
/// it takes speed to push one past: with enough, the rows go by one after another, slowing, and without
/// it the row that was going falls back. The last row either way has none behind it to go on to, and
/// bounces. It always ends with a row at the level.
struct RowPaging: Equatable, Sendable {
    /// How hard a row going by pulls itself to the level: the natural frequency of that spring, in
    /// radians per second. The speed it takes to push any number of rows past is in proportion to this.
    /// At 1.5, with rows 0.7 m apart, it is 0.76 m/s for one, 1.3 for two and 1.9 for three; the rows
    /// go `TwoHandTurntableGesture.liftPerHandMeter` as fast as the fists.
    let pull: Float
    /// How fast the rows slow as they go by, per second.
    private var drag: Float { pull * 5 / 9 }
    /// The natural frequency, in radians per second, of the spring that brings the row it ends on to
    /// the level once it can go no further.
    static let settleStiffness: Float = 5

    /// How far above the level each row is, in meters, lowest first.
    private(set) var rows: [Float]
    /// How fast they all rise, in meters per second.
    private(set) var velocity: Float
    /// The row that comes to the level, once there is no pushing past it.
    private var ending: Int?
    /// Whether this motion finishes a two-hand drag, rather than a change to the row level.
    let followsGrab: Bool

    /// Nil without any rows. `rows` need not be near the level. `ending` is the row that comes to the
    /// level, or nil for the one their speed takes them to.
    init?(rows: [Float], velocity: Float, pull: Float, ending: Int? = nil, followsGrab: Bool = false) {
        guard !rows.isEmpty else { return nil }
        self.rows = rows
        self.velocity = velocity
        self.pull = pull
        self.ending = ending
        self.followsGrab = followsGrab
    }

    /// The row at the level, or nearest to it.
    private var current: Int { rows.indices.min { abs(rows[$0]) < abs(rows[$1]) }! }

    /// The row that ends at the level if the rows cannot pass it as they go now.
    private var stopping: Int? {
        let current = current, above = rows[current]
        // As the rows rise, the next one down comes to the level.
        let next = velocity > 0 ? current - 1 : current + 1
        guard velocity != 0, rows.indices.contains(next) else { return current }
        // On its way away from the level, it goes as far as its speed takes it before it falls back.
        guard above * velocity < 0 else { return nil }
        // On its way there: with the speed it would arrive with, could it get halfway to the next?
        let halfway = (rows[current] - rows[next]) / 2
        return velocity * velocity + pull * pull * (above * above - halfway * halfway) > 0 ? nil : current
    }

    /// The level is now `rise` meters higher: the row on its way to it, or going to be, goes there.
    mutating func raiseLevel(by rise: Float) {
        if ending == nil {
            var ahead = self
            _ = ahead.finish()
            ending = ahead.ending
        }
        rows = rows.map { $0 - rise }
    }

    /// Moves on by `deltaTime` and returns how far everything rose. At rest, and over, once `isAtRest`.
    mutating func step(deltaTime: Float) -> Float {
        let start = rows[0]
        var remaining = deltaTime
        while remaining > 0, !isAtRest {
            let dt = min(remaining, 1.0 / 240)
            remaining -= dt
            if ending == nil { ending = stopping }
            let row = ending ?? current
            var above = rows[row]
            if ending != nil {
                LayoutSpring.step(&above, &velocity, toward: 0, omega: Self.settleStiffness, deltaTime: dt)
                if abs(above) < 0.0005, abs(velocity) < 0.0005 { (above, velocity) = (0, 0) }
            } else {
                let direction = velocity
                velocity -= (pull * pull * above + drag * velocity) * dt
                above += velocity * dt
                // It has gone as far as it could, and falls back.
                if velocity * direction <= 0 { ending = row }
            }
            let rise = above - rows[row]
            for index in rows.indices where index != row { rows[index] += rise }
            rows[row] = above
        }
        return rows[0] - start
    }

    var isAtRest: Bool { ending.map { rows[$0] == 0 && velocity == 0 } ?? false }

    /// Goes straight to where it ends, and returns how far everything rose.
    mutating func finish() -> Float {
        var rise: Float = 0
        while !isAtRest { rise += step(deltaTime: 0.1) }
        return rise
    }
}

extension SpatialTurntableController {
    /// Natural frequency of every window's spring, in radians per second: Scottland's ease of 0.18
    /// of the way per 60 Hz tick, as a rate.
    nonisolated static let windowSpringStiffness: Float = -60 * log(1 - 0.18)
    /// A window opened during a visit starts this big, and springs up to full size.
    nonisolated static let popInStartScale: Float = 0.8

    /// The window as it is drawn this frame, with the same depth used by its layout footprint.
    func drawnWindow(_ window: SpatialChatWindow) -> SpatialChatWindow {
        var shown = window
        if window.activity == .resting, let drawn = drawn[window.agentID] {
            shown.localPosition = drawn.position
            shown.localYaw = drawn.angles.x
            shown.localPitch = drawn.angles.y
        }
        shown = atDrawnDepth(shown)
        if window.activity == .dragging, let held = handHold, held.agentID == window.agentID {
            let eye = localEyePoint(from: latestHeadTransform)
            guard depthTravel(of: window, from: effectEye) != held.depthAtPickup else { return shown }
            let toHand = held.hand - turntableOrigin - eye
            let reach = simd_length(toHand)
            if reach > 0 {
                // Keep the grip on the hand's sight ray while the plane moves in depth.
                let spot = held.spot * drawnScale(window.agentID)
                let radius = simd_distance(shown.localPosition, eye)
                let gripRadius = hypot(hypot(spot.x, spot.y), radius - spot.z)
                shown.localPosition = Self.middle(holding: spot, at: eye + toHand * (gripRadius / reach), facing: eye)
                Self.aim(&shown, at: eye)
            }
        }
        return shown
    }

    private func atDrawnDepth(_ window: SpatialChatWindow) -> SpatialChatWindow {
        let eye = effectEye
        var shown = window
        shown.localPosition = Self.pulling(window.localPosition, by: depthTravel(of: window, from: eye), toward: eye)
        return shown
    }

    /// How far toward `eye` the window is drawn, from where it stands without Depth. `window` must be
    /// at that unpulled place, never where Depth has already drawn it, so each frame starts afresh.
    private func depthTravel(of window: SpatialChatWindow, from eye: SIMD3<Float>) -> Float {
        let offset = window.localPosition - eye, radius = simd_length(offset)
        let progress = viewEffects(window.agentID).y * (window.activity.carry?.morph.progress ?? 1)
        let reach = drawn[window.agentID]?.depthReach ?? max(radius - depthTargetDistance, 0)
        let travel = Self.depthTravel(progress: progress, reach: reach, radius: radius)
        guard travel > 0, stabilizedHeadTransform != nil else { return travel }
        let rawEye = localEyePoint(from: latestHeadTransform)
        guard eye != rawEye else { return travel }

        // A steadier pivot must not let the Depth pull cross the real head's clearance sphere.
        let fromRaw = window.localPosition - rawEye
        let outside = simd_length_squared(fromRaw) - Self.headClearance * Self.headClearance
        guard outside > 0 else { return 0 }
        let towardEye = simd_dot(fromRaw, offset / radius)
        let intersection = towardEye * towardEye - outside
        guard towardEye > 0, intersection >= 0 else { return travel }
        return min(travel, outside / (towardEye + intersection.squareRoot()))
    }

    /// How far toward the eye a window `radius` from it is drawn, `progress` of the way along `reach`.
    /// The reach to the Depth distance is `radius - target`, or none for a window already that near;
    /// none comes nearer than the head clearance.
    nonisolated static func depthTravel(progress: Float, reach: Float, radius: Float) -> Float {
        min(max(progress, 0) * reach, max(radius - headClearance, 0))
    }

    /// How far from the eye the window stands without Depth, where its Depth travel is worked out.
    private func unpulledRadius(of window: SpatialChatWindow) -> Float {
        let place = window.activity == .resting ? drawn[window.agentID]?.position ?? window.localPosition : window.localPosition
        return simd_distance(place, effectEye)
    }

    /// Fixes the Depth a window has now as it starts to ease out under motion: see `depthReach`.
    private func holdDepthReach(of window: SpatialChatWindow) {
        guard var state = drawn[window.agentID], state.depthReach == nil, (state.viewEffects?.y ?? 0) > 0 else { return }
        state.depthReach = max(unpulledRadius(of: window) - depthTargetDistance, 0)
        drawn[window.agentID] = state
    }

    private static func pulling(_ position: SIMD3<Float>, by meters: Float, toward eye: SIMD3<Float>) -> SIMD3<Float> {
        guard meters != 0 else { return position }
        let offset = position - eye, radius = simd_length(offset)
        return radius > 0 ? position - offset * (meters / radius) : position
    }

    /// How big the window is drawn: springing up as it pops in, or growing out of its indicator's
    /// flag as it is carried, and smaller the further it is from the head's direction. One coming out
    /// of its flag is as large as that at first, wherever it is.
    func drawnScale(_ agentID: String) -> Float {
        let edge = viewEffects(agentID).x
        if let window = window(for: agentID), let carry = window.activity.carry {
            return edge * IndicatorWindowMorph.scale(
                carry.morph.progress, flagWidth: Float(carry.flagSize.width), windowWidth: Float(window.size.width) * edge
            )
        }
        return edge * max(drawn[agentID]?.appearance.x ?? 1, 0)
    }

    /// The same size and forward travel are used for layout and rendering.
    private func viewEffects(_ agentID: String) -> SIMD2<Float> {
        if let effects = drawn[agentID]?.viewEffects { return effects }
        return SIMD2(window(for: agentID).map { edgeScale(at: $0.localPosition) } ?? 1, 0)
    }

    /// The saved layout uses drawn sizes. Depth travel belongs to temporary placement.
    private func layoutEffects(_ agentID: String) -> SIMD2<Float> {
        SIMD2(viewEffects(agentID).x, 0)
    }

    /// The size a window is drawn once its scale has settled at its own place. One just put down is
    /// still springing from the size it had where it was before.
    private func settledLayoutEffects(_ agentID: String) -> SIMD2<Float> {
        SIMD2(window(for: agentID).map { edgeScale(at: $0.localPosition) } ?? 1, 0)
    }

    func edgeScale(at position: SIMD3<Float>) -> Float {
        edgeScaling.scale(ofWindowAt: position, from: effectEye,
                          head: stabilizedHeadTransform ?? latestHeadTransform)
    }

    var headRay: (eye: SIMD3<Float>, direction: SIMD3<Float>) {
        let forward = -(stabilizedHeadTransform ?? latestHeadTransform).columns.2
        return (effectEye, SIMD3(forward.x, forward.y, forward.z))
    }

    /// Advance size from the real anchors and Depth from the rendered hit before updating placement.
    @discardableResult
    func stepViewEffects(deltaTime: Float, allowsDepth: Bool = true) -> String? {
        let (eye, direction) = headRay
        let effectHead = stabilizedHeadTransform ?? latestHeadTransform
        let targetID = allowsDepth ? depthTarget(from: eye, along: direction) : nil
        depthTargetID = targetID
        for window in windows {
            if !allowsDepth { holdDepthReach(of: window) }
            var state = drawn[window.agentID] ?? DrawnWindow(window)
            let scale = edgeScaling.scale(ofWindowAt: window.localPosition, from: eye, head: effectHead)
            var target = SIMD2(scale, window.agentID == targetID ? 1 : 0)
            var value = state.viewEffects ?? SIMD2(scale, 0)
            if let reach = state.depthReach, target.y == 1 {
                // Looked at again with Depth from before the motion left: carry on from the same
                // travel toward the Depth distance, or ease it out where the window is now that near.
                let toTarget = max(unpulledRadius(of: window) - depthTargetDistance, 0)
                if toTarget > 0 {
                    value.y *= reach / toTarget
                    state.viewEffectsVelocity.y *= reach / toTarget
                    state.depthReach = nil
                } else {
                    target.y = 0
                }
            }
            // Stop any inward momentum at pickup without changing the displayed position.
            if !allowsDepth { state.viewEffectsVelocity.y = min(state.viewEffectsVelocity.y, 0) }
            LayoutSpring.step(&value, &state.viewEffectsVelocity, toward: target, omega: EdgeScaling.stiffness, deltaTime: deltaTime)
            for axis in 0..<2 where abs(value[axis] - target[axis]) < 1e-5 && abs(state.viewEffectsVelocity[axis]) < 1e-4 {
                value[axis] = target[axis]
                state.viewEffectsVelocity[axis] = 0
            }
            if allowsDepth, value.y <= 0 { state.depthReach = nil }
            state.viewEffects = value
            drawn[window.agentID] = state
        }
        return targetID
    }

    /// A precise visible hit wins. Only the current window gets the larger retention bounds.
    private func depthTarget(from eye: SIMD3<Float>, along ray: SIMD3<Float>) -> String? {
        guard depthEnabled else { return nil }
        let eligible = windows.filter { $0.activity.carry == nil }
        if let precise = firstVisibleWindowHit(from: eye, along: ray, among: eligible, includingTabs: false) {
            return precise.id
        }
        guard let current = eligible.first(where: { $0.agentID == depthTargetID }) else { return nil }
        let retained = depthRetention(of: heldFootprint(current).panel, scale: drawnScale(current.agentID))
        return retained.hitDistance(from: eye, along: ray) == nil ? nil : current.agentID
    }

    /// Pad the visible chrome by one control gap on its plane, scaling with the panel.
    private func depthRetention(of panel: WindowQuad, scale: Float) -> WindowQuad {
        let padding = ChatWindowControlLayout.controlGap
        let corner = (2 * padding + ChatWindowControlLayout.strokeWidth / 2) * scale
        let title = (ChatWindowControlLayout.titleTop + padding) * scale
        return WindowQuad(
            center: panel.center + panel.up * ((title - corner) / 2)
                + panel.normal * (ChatWindowControlLayout.frontOffset * scale),
            right: panel.right, up: panel.up,
            halfWidth: panel.halfWidth + corner, halfHeight: panel.halfHeight + (title + corner) / 2
        )
    }

    func drawnOrientation(_ window: SpatialChatWindow) -> simd_quatf {
        let own = Self.orientation(of: drawnWindow(window))
        guard let carry = window.activity.carry, let indicator = indicators.worldPose(of: window.agentID) else { return own }
        return simd_slerp(indicator.orientation, own, carry.morph.progress)
    }

    func isPoppingIn(_ agentID: String) -> Bool { drawn[agentID].map { $0.appearance != .one } ?? false }
    func drawnOpacity(_ agentID: String) -> Float { min(max(drawn[agentID]?.appearance.y ?? 1, 0), 1) }

    /// The window's panel in turntable space.
    nonisolated static func quad(of window: SpatialChatWindow) -> WindowQuad {
        WindowQuad(
            position: window.localPosition, orientation: orientation(of: window), size: window.size
        )
    }

    /// `window` moved `angle` radians around `eye` one `way`, at the same distance and facing the
    /// eye. The way round is the eye's own, a great circle through the window, so it parts windows
    /// in every direction, straight above and below too.
    nonisolated static func aside(
        _ window: SpatialChatWindow, _ way: AsideWay, by angle: Float, around eye: SIMD3<Float>
    ) -> SpatialChatWindow {
        var moved = window
        aim(&moved, at: eye)
        let offset = window.localPosition - eye
        let toward = simd_length(offset) * direction(way, of: moved)
        moved.localPosition = eye + cos(angle) * offset + sin(angle) * toward
        aim(&moved, at: eye)
        return moved
    }

    /// Which direction `way` is for a window facing the eye.
    nonisolated static func direction(_ way: AsideWay, of facing: SpatialChatWindow) -> SIMD3<Float> {
        let orientation = orientation(of: facing)
        return switch way {
        case .right: orientation.act(SIMD3(1, 0, 0))
        case .left: orientation.act(SIMD3(-1, 0, 0))
        case .up: orientation.act(SIMD3(0, 1, 0))
        case .down: orientation.act(SIMD3(0, -1, 0))
        }
    }

    nonisolated static func overlap(_ a: WindowQuad, _ b: WindowQuad, from eye: SIMD3<Float>) -> Bool {
        WindowOcclusion.covers(a, b, from: eye) || WindowOcclusion.covers(b, a, from: eye)
    }

    nonisolated static func overlap(_ a: WindowFootprint, _ b: WindowFootprint, from eye: SIMD3<Float>) -> Bool {
        a.quads.contains { first in b.quads.contains { overlap(first, $0, from: eye) } }
    }

    nonisolated static func footprint(of window: SpatialChatWindow, scale: Float = 1) -> WindowFootprint {
        WindowFootprint(window: window, orientation: orientation(of: window), scale: scale)
    }

    // MARK: - Rows Round the User

    /// The middle of the level rows rest at, around where the user last arranged the windows from.
    var levelMiddle: SIMD3<Float> { levelPoint(around: layoutEye) }

    /// Coordinates for spreading a row about the opening direction. A newly opened panel can be
    /// straight overhead, where rotating it about the room's vertical axis would not move it.
    struct OpeningPlane {
        let eye: SIMD3<Float>
        let orientation: simd_quatf

        func offset(of position: SIMD3<Float>) -> SIMD3<Float> {
            orientation.inverse.act(position - eye)
        }

        func position(of offset: SIMD3<Float>) -> SIMD3<Float> {
            eye + orientation.act(offset)
        }
    }

    /// One row, as near as it stands now.
    struct StandingRow {
        let circle: RowCircle
        /// How many times as far away as their own places its windows stand: one, or more for a row that
        /// is full and comes no nearer.
        let multiplier: Float
        let nearest: Float
        var openingPlane: OpeningPlane?

        /// Where a window of the row stands, from the middle of the level, before it makes room for others.
        func place(of window: RowCircle.Window) -> SIMD3<Float> {
            circle.place(window.offset, times: multiplier, nearest: nearest)
        }
    }

    private func rowWindow(_ window: SpatialChatWindow, openingPlane: OpeningPlane? = nil) -> RowCircle.Window {
        let leadingWidth = window.hasSettingsTabs
            ? Float(VisionSettingsTabStrip.gap + VisionSettingsTabStrip.width) / WindowOcclusion.pointsPerMeter : 0
        return RowCircle.Window(
            agentID: window.agentID, offset: openingPlane?.offset(of: window.localPosition) ?? window.localPosition - levelMiddle,
            half: SIMD2(Float(window.size.width), Float(window.size.height)) / WindowOcclusion.pointsPerMeter / 2,
            leadingWidth: leadingWidth
        )
    }

    private func circle(_ windows: [SpatialChatWindow]) -> RowCircle {
        RowCircle(windows.map { rowWindow($0) }, eyeHeight: -rowLevel) { overlaps[$0] }
    }

    private func circles(_ windows: [SpatialChatWindow]) -> [RowCircle] {
        rows(of: windows).map { row in circle(windows.filter { row.agentIDs.contains($0.agentID) }) }
    }

    /// The least multiple of its distance, from `least` up, at which all of a row fits round the user, at
    /// the sizes it is drawn wherever they face.
    func leastMultiplier(
        _ circle: RowCircle, from least: Float = 1, nearest: Float = SpatialTurntableController.headClearance,
        openingPlane: OpeningPlane? = nil
    ) -> Float {
        let eye = openingPlane?.eye ?? layoutEye
        let effects = circle.windows.map { layoutEffects($0.agentID) }
        return circle.leastMultiplier(from: least, nearest: nearest, drawnEffects: effects) { direction in
            let facing = openingPlane?.orientation.act(direction) ?? direction
            return circle.windows.map {
                let position = openingPlane?.position(of: $0.offset) ?? levelMiddle + $0.offset
                return SIMD2(edgeScaling.scale(ofWindowAt: position, from: eye, facing: facing), 0)
            }
        }
    }

    /// The radial fit belongs to the real layout. Hold that fit through changes in view effects,
    /// so a row that stopped during a pull keeps its distance when its panels grow or shrink.
    struct RowFit {
        let circle: RowCircle
        let nearest: Float
        let multiplier: Float
    }

    private func standingFit(_ circle: RowCircle, nearest: Float) -> Float? {
        let first = circle.windows.first?.agentID ?? ""
        guard let fit = standingFits[first], fit.circle == circle, fit.nearest == nearest else { return nil }
        return fit.multiplier
    }

    func standingRows(_ windows: [SpatialChatWindow], carrying priorRows: [StandingRow] = []) -> [StandingRow] {
        let nearest = Self.headClearance / exp(pullGive)
        let carried = Dictionary(uniqueKeysWithValues: priorRows.map {
            (Set($0.circle.windows.map(\.agentID)), $0.multiplier)
        })
        return circles(windows).map { circle in
            let multiplier = carried[Set(circle.windows.map(\.agentID))]
                ?? standingFit(circle, nearest: nearest) ?? leastMultiplier(circle, nearest: nearest)
            return StandingRow(circle: circle, multiplier: multiplier, nearest: nearest)
        }
    }

    func rememberStandingFits(_ rows: [StandingRow]) {
        standingFits = Dictionary(uniqueKeysWithValues: rows.compactMap { row in
            row.circle.windows.first.map {
                ($0.agentID, RowFit(circle: row.circle, nearest: row.nearest, multiplier: row.multiplier))
            }
        })
    }

    func standingRows() -> [StandingRow] {
        standingRows(windows.filter { $0.activity == .resting })
    }

    // MARK: - Making Room

    struct DragHold {
        let agentID: String
        var hand: SIMD3<Float>
        var elapsed: Float = 0
        var openedAt: SIMD3<Float>?
    }

    /// How far the hand can stray, in meters, before it begins a new hold.
    nonisolated static let holdStillDistance: Float = 0.1

    private var movingHand: (agentID: String, hand: SIMD3<Float>)? {
        for window in windows {
            if window.activity == .dragging {
                let hand = handHold.flatMap { $0.agentID == window.agentID ? $0.hand : nil }
                return (window.agentID, hand ?? turntableOrigin + window.localPosition)
            }
            if let carry = window.activity.carry, carry.phase == .carrying, carry.morph.isSettled {
                return (window.agentID, carry.hand)
            }
        }
        return nil
    }

    func stepHold(deltaTime: Float) {
        if let hold, hold.openedAt != nil, window(for: hold.agentID)?.activity.carry?.phase == .placing { return }
        guard !isTurntableGrabbed, let (agentID, hand) = movingHand else {
            hold = nil
            return
        }
        guard var still = hold, still.agentID == agentID, simd_distance(still.hand, hand) <= Self.holdStillDistance else {
            hold = DragHold(agentID: agentID, hand: hand)
            return
        }
        guard still.openedAt == nil else { return }
        still.elapsed += deltaTime
        if still.elapsed >= holdTime {
            still.hand = hand
            still.openedAt = window(for: agentID).map { placeInHand($0).localPosition }
        }
        hold = still
    }

    private struct RoomPlacement {
        let positions: [String: SIMD3<Float>]
        let expansion: Float
    }

    /// A held or newly opened window stays pinned while neighbours make room. A new window may
    /// cover more than one row. The tightest row sets any outward push for the whole turntable.
    private func room(
        for pinned: SpatialChatWindow, among resting: [SpatialChatWindow], rows: [StandingRow],
        gap: Float, acrossRows: Bool, fartherAside: Float = 0
    ) -> RoomPlacement? {
        let joined = self.rows(of: resting + [pinned]).first { $0.agentIDs.contains(pinned.agentID) }
        let members = joined?.agentIDs.subtracting([pinned.agentID]) ?? []
        // Grouping the window with the resting positions determines where a drop would join.
        // A preview preserves the existing rows, even if the new member can reach two of them.
        let joinedRow = rows.enumerated().compactMap { index, row -> (Int, Int)? in
            let shared = row.circle.windows.filter { members.contains($0.agentID) }.count
            return shared == 0 ? nil : (index, shared)
        }.max { a, b in a.1 < b.1 }?.0
        if joinedRow == nil, !acrossRows { return nil }
        let shown = spread(rows)
        let eye = localEyePoint(from: latestHeadTransform)
        let pinnedFootprint = layoutFootprint(pinned)
        let openingPlane = acrossRows && abs(pinned.localPitch) > .pi / 4
            ? OpeningPlane(eye: eye, orientation: Self.orientation(of: pinned)) : nil
        var expansion: Float = 1
        var adjusted: [(StandingRow, Float)] = []
        var roomMembers: Set<String> = []
        var pinnedOffset = pinned.localPosition - levelMiddle
        var pinnedMultiplier: Float = 1
        for (index, row) in rows.enumerated() {
            let coversRow = acrossRows && row.circle.windows.contains { member in
                shown[member.agentID].map { Self.overlap(layoutFootprint($0), pinnedFootprint, from: eye) } ?? false
            }
            // When Settings opens, use the body and strip to select the affected rows.
            let joins = index == joinedRow && (!acrossRows || !pinned.hasSettingsTabs)
            guard joins || coversRow else { continue }
            let ids = row.circle.windows.map(\.agentID)
            roomMembers.formUnion(ids)
            let neighboursAtRest = row.circle.windows.compactMap { shown[$0.agentID] }
            let participants = openingPlane == nil
                ? row.circle.windows
                : neighboursAtRest.map { rowWindow($0, openingPlane: openingPlane) }
            let start = openingPlane == nil ? row.multiplier : 1
            var item = rowWindow(pinned, openingPlane: openingPlane)
            item.pinned = Self.horizontalAzimuth(of: item.offset)
            if openingPlane == nil { item.offset = own(item.offset, among: row.circle, shown: shown) }
            if index == joinedRow {
                if openingPlane == nil { pinnedOffset = item.offset }
                pinnedMultiplier = row.multiplier
            }
            item.isFixed = true
            var neighbours = RowCircle(participants + [item], eyeHeight: openingPlane == nil ? -rowLevel : 0) {
                $0.contains(pinned.agentID) ? nil : overlaps[$0]
            }
            neighbours.pinnedGap = min(Double(gap), RowCircle.gap)
            let fits = leastMultiplier(neighbours, from: start, nearest: row.nearest, openingPlane: openingPlane)
            expansion = max(expansion, fits / start)
            let reaches = neighbours.reaches(times: fits, nearest: row.nearest, effects: neighbours.windows.map { layoutEffects($0.agentID) })
            let spare = (2 * .pi - neighbours.needed(reaches)) / 2
            neighbours.pinnedGap = min(Double(gap), neighbours.pinnedGap + max(spare, 0))
            adjusted.append((StandingRow(circle: neighbours, multiplier: fits, nearest: row.nearest, openingPlane: openingPlane), start))
        }
        guard !adjusted.isEmpty else { return nil }
        let arranged = spread(adjusted.map { row, start in
            StandingRow(circle: row.circle, multiplier: start * expansion, nearest: row.nearest, openingPlane: row.openingPlane)
        })
        let pivot = openingPlane?.eye ?? levelMiddle
        let axis = openingPlane?.orientation.act(SIMD3(0, 1, 0)) ?? SIMD3(0, 1, 0)
        func azimuth(_ position: SIMD3<Float>) -> Float {
            Self.horizontalAzimuth(of: openingPlane?.offset(of: position) ?? position - levelMiddle)
        }

        // Only the common outward push and the extra angular shift belong to the real layout.
        var positions: [String: SIMD3<Float>] = [pinned.agentID: Self.pushed(levelMiddle + pinnedOffset, by: 1 / pinnedMultiplier, about: levelMiddle)]
        for window in resting {
            let id = window.agentID
            var position = window.localPosition
            if roomMembers.contains(id), let before = shown[id], let after = arranged[id] {
                let original = azimuth(before.localPosition), destination = azimuth(after.localPosition)
                var shift = Self.shortestAngleDelta(from: original, to: destination)
                if abs(shift) > 1e-4 || Self.overlap(layoutFootprint(after), pinnedFootprint, from: eye) {
                    let side = Self.shortestAngleDelta(from: azimuth(pinned.localPosition), to: destination)
                    shift += side < 0 ? -fartherAside : fartherAside
                }
                if abs(shift) > 1e-4 { position = Self.turned(position, by: -shift, about: pivot, axis: axis) }
            }
            if expansion != 1 { position = Self.pushed(position, by: expansion, about: levelMiddle) }
            if position != window.localPosition { positions[id] = position }
        }
        return RoomPlacement(positions: positions, expansion: expansion)
    }

    private func layoutFootprint(_ window: SpatialChatWindow, scale: Float? = nil) -> WindowFootprint {
        Self.footprint(of: window, scale: scale ?? viewEffects(window.agentID).x)
    }

    /// Keeps the room when the hand lets go inside it. The held window then uses the ordinary drop path.
    func takeOpenSpace(_ agentID: String) {
        guard let hold, hold.agentID == agentID else { return }
        self.hold = nil
        guard let position = hold.openedAt, let index = index(of: agentID) else { return }
        if let hand = windows[index].activity.carry?.hand ?? movingHand?.hand,
           simd_distance(hand, hold.hand) > Self.holdStillDistance { return }
        var pinned = windows[index]
        pinned.localPosition = position
        let resting = windows.filter { $0.activity == .resting && $0.agentID != agentID }
        guard let placement = room(for: pinned, among: resting, rows: standingRows(resting), gap: Self.tileRowGap, acrossRows: false) else { return }
        makePermanent(placement.positions)
        overlaps = overlaps.filter { !$0.key.contains(agentID) }
        putDown[agentID] = .resolved
    }

    private func makePermanent(_ positions: [String: SIMD3<Float>]) {
        guard !positions.isEmpty else { return }
        for (id, position) in positions {
            guard let index = index(of: id) else { continue }
            windows[index].hasCustomPlacement = true
            setPlace(index, to: position)
        }
        rebaseGrab(positions.keys)
        layoutChangedByModel = true
    }

    /// Each new window makes permanent room where it opens, using the same pinned layout as a hold.
    func makeRoomForOpenedWindows() {
        guard !newlyOpenedAgentIDs.isEmpty else { return }
        let opened = newlyOpenedAgentIDs
        newlyOpenedAgentIDs = []
        finishMoves(staying: opened)
        for agentID in windows.map(\.agentID) where opened.contains(agentID) {
            guard let pinned = window(for: agentID), pinned.activity == .resting else { continue }
            let resting = windows.filter { $0.activity == .resting && $0.agentID != agentID }
            makePermanent(openingRoom(for: pinned, among: resting, gap: Self.tileRowGap))
            putDown[agentID] = .resolved
            settlePutDown()
        }
    }

    /// A window can open between levels. In that case the affected rows need enough room
    /// to stay clear after the pin goes away and their ordinary layout takes over.
    private func openingRoom(
        for pinned: SpatialChatWindow, among resting: [SpatialChatWindow], gap: Float
    ) -> [String: SIMD3<Float>] {
        let eye = localEyePoint(from: latestHeadTransform)
        let middle = levelMiddle
        let key = pinned.agentID

        func propose(
            expansion: Float, fartherAside: Float = 0
        ) -> (positions: [String: SIMD3<Float>], cleared: Bool, needsExpansion: Bool) {
            let expanded = resting.map { window in
                var window = window
                window.localPosition = Self.pushed(window.localPosition, by: expansion, about: middle)
                return window
            }
            let placement = room(
                for: pinned, among: expanded, rows: standingRows(expanded), gap: gap, acrossRows: true, fartherAside: fartherAside
            )
            let positions = placement?.positions ?? [:]
            let forecast = (expanded + [pinned]).map { window in
                var window = window
                window.localPosition = positions[window.agentID] ?? window.localPosition
                return window
            }
            let homes = Dictionary(uniqueKeysWithValues: forecast.map { ($0.agentID, $0) })
            let rows = standingRows(forecast)
            let ownRow = rows.first { $0.circle.windows.contains { $0.agentID == key } }
            let rowIDs = Set(ownRow?.circle.windows.map(\.agentID) ?? [])
            let shown = spread(rows, proposed: homes)
            let target = layoutFootprint(shown[key] ?? pinned)
            let cleared = shown.allSatisfy { id, window in
                rowIDs.contains(id) || !Self.overlap(layoutFootprint(window), target, from: eye)
            }
            let real = (expansion == 1) ? positions : homes.mapValues(\.localPosition)
            return (real, cleared, (placement?.expansion ?? 1) > 1)
        }

        let initial = propose(expansion: 1)
        guard !initial.cleared else { return initial.positions }
        var clear = initial.positions
        // Finish the angular move first when the original row has room for one more.
        if !initial.needsExpansion, WindowOcclusion.smallestAngle(upTo: .pi, { angle in
            guard angle > 0 else { return false }
            let candidate = propose(expansion: 1, fartherAside: angle)
            if candidate.cleared { clear = candidate.positions }
            return candidate.cleared
        }) != nil {
            return clear
        }
        let scale = RowCircle.leastFittingMultiplier(from: 1) { scale in
            guard scale > 1 else { return false }
            let candidate = propose(expansion: scale)
            if candidate.cleared { clear = candidate.positions }
            return candidate.cleared
        }
        return scale == nil ? initial.positions : clear
    }

    /// Which way round a window's own place is if it stands at `offset` from the middle among `others`, which
    /// stand as `shown`: where they stand wide of their own places, so does it.
    private func own(_ offset: SIMD3<Float>, among others: RowCircle, shown: [String: SpatialChatWindow]) -> SIMD3<Float> {
        let moved = others.windows.map { window in
            Double(Self.shortestAngleDelta(
                from: Self.horizontalAzimuth(of: window.offset),
                to: Self.horizontalAzimuth(of: shown[window.agentID]!.localPosition - levelMiddle)
            ))
        }
        let azimuth = Self.horizontalAzimuth(of: offset), turn = others.own(azimuth, among: moved) - azimuth
        return turn == 0 ? offset : simd_quatf(angle: -turn, axis: SIMD3(0, 1, 0)).act(offset)
    }

    /// The least multiple of every window's distance round the user at which any row could still come
    /// nearer: at one, the turntable is pulled in as far as it goes. A row comes no nearer once it is full
    /// round the user, or its last window to get there is the head clearance across, whatever its height,
    /// so every pull has an end. Every window keeps its height, so only the distance across counts; where
    /// each is drawn keeps it clear of the eyes (`RowCircle.nearestAcross`).
    func nearestPull() -> Float {
        circles(windows.filter { $0.activity == .resting }).map { circle in
            let stops = circle.windows.map { window -> Float in
                Self.headClearance / max(hypot(window.offset.x, window.offset.z), 1e-3)
            }
            return max(leastMultiplier(circle, from: 0), stops.min() ?? 0)
        }.min() ?? 0
    }

    /// Where each window of `rows` stands, with room for the ones beside it: in its own place, or as far
    /// round as it must go, at the sizes the windows are drawn.
    func spread(
        _ rows: [StandingRow], proposed: [String: SpatialChatWindow] = [:], includeDepth: Bool = false, settled: Bool = false
    ) -> [String: SpatialChatWindow] {
        let eye = effectEye
        var places: [String: SpatialChatWindow] = [:]
        for row in rows {
            let effects = row.circle.windows.map {
                settled ? settledLayoutEffects($0.agentID) : includeDepth ? viewEffects($0.agentID) : layoutEffects($0.agentID)
            }
            let reaches = row.circle.reaches(times: row.multiplier, nearest: row.nearest, effects: effects,
                                             depthTarget: depthTargetDistance)
            for (item, moved) in zip(row.circle.windows, row.circle.spread(reaches)) where item.pinned == nil {
                guard var window = proposed[item.agentID] ?? window(for: item.agentID) else { continue }
                let place = row.place(of: item)
                if row.openingPlane != nil || place != item.offset || abs(moved) > 1e-6 {
                    let offset = simd_quatf(angle: -Float(moved), axis: SIMD3(0, 1, 0)).act(place)
                    window.localPosition = row.openingPlane?.position(of: offset) ?? levelMiddle + offset
                    if row.openingPlane == nil, abs(moved) > 1e-6 {
                        let radius = simd_distance(levelMiddle + place, eye)
                        let fromEye = window.localPosition - eye
                        let distance = simd_length(fromEye)
                        if distance > 0 { window.localPosition = eye + fromEye * (radius / distance) }
                    }
                    Self.aim(&window, at: eye)
                }
                places[item.agentID] = window
            }
        }
        return places
    }

    /// Where a window stands at the drawn spacing, before any occlusion peek, around the swing's center.
    func standingAzimuth(of target: SpatialChatWindow) -> Float {
        let position = spread(standingRows(), includeDepth: true)[target.agentID]?.localPosition ?? target.localPosition
        return Self.horizontalAzimuth(of: position - levelMiddle)
    }

    /// Takes in the windows put down since the last frame, where they are: each keeps to the row and the
    /// two windows it was put between. What one overlaps of another there, the user made so, and the two
    /// stay like that: room is made only for what pulling in or growing adds.
    func settlePutDown() {
        let resting = windows.filter { $0.activity == .resting && !newlyOpenedAgentIDs.contains($0.agentID) }
        let placements = putDown
        putDown = [:]
        let put = Set(resting.map(\.agentID).filter { placements[$0] != nil })
        guard !put.isEmpty else { return }
        let unresolved = put.filter { placements[$0] == .released }
        guard !unresolved.isEmpty else {
            layoutChangedByModel = true
            return
        }
        overlaps = overlaps.filter { pair, _ in !unresolved.contains(pair.first) && !unresolved.contains(pair.second) }
        // As they stand once each is drawn at the size of its own place, so what is kept is what stays.
        let shown = spread(standingRows(resting.filter { !unresolved.contains($0.agentID) }), settled: true)

        let places = resting.map { shown[$0.agentID] ?? $0 }
        for row in rows(of: resting) where !row.agentIDs.isDisjoint(with: unresolved) {
            let standing = places.filter { row.agentIDs.contains($0.agentID) }
            recordOverlaps(of: unresolved, among: standing)
            let others = circle(resting.filter { row.agentIDs.contains($0.agentID) && !unresolved.contains($0.agentID) })
            let own = circle(standing.filter { unresolved.contains($0.agentID) }).windows.map { window in
                var window = window
                if others.windows.contains(where: { overlaps[WindowPair(window.agentID, $0.agentID)] != nil }) {
                    window.offset = self.own(window.offset, among: others, shown: shown)
                }
                window.isFixed = true
                return window
            }
            let multiplier = leastMultiplier(RowCircle(others.windows + own, eyeHeight: -rowLevel) { overlaps[$0] })
            for window in own {
                guard let index = index(of: window.agentID) else { continue }
                let place = Self.pushed(levelMiddle + window.offset, by: 1 / multiplier, about: levelMiddle)
                guard simd_distance(place, windows[index].localPosition) > 1e-5 else { continue }
                setPlace(index, to: place)
                rebaseGrab([window.agentID])
            }
        }
        layoutChangedByModel = true
    }

    /// Remembers how far each of `put` is over the others of its row, as they stand. One that is not keeps
    /// its distance, if that is less than the smallest gap, until one of the two grows.
    private func recordOverlaps(of put: Set<String>, among standing: [SpatialChatWindow]) {
        let row = circle(standing)
        let reaches = row.reaches(times: 1, nearest: 0, effects: row.windows.map { settledLayoutEffects($0.agentID) })
        for i in row.windows.indices {
            for j in row.windows.indices where j > i {
                let pair = WindowPair(row.windows[i].agentID, row.windows[j].agentID)
                guard put.contains(pair.first) || put.contains(pair.second) else { continue }
                let turn = Double(Self.shortestAngleDelta(
                    from: Self.horizontalAzimuth(of: row.windows[i].offset), to: Self.horizontalAzimuth(of: row.windows[j].offset)
                ))
                let widths = turn >= 0 ? reaches[i].right + reaches[j].left : reaches[i].left + reaches[j].right
                let overlap = max(0, widths + RowCircle.gap - abs(turn))
                overlaps[pair] = overlap > 0 ? Float(overlap) : nil
            }
        }
    }

    /// How far round each window is over another by the user's own hand, by window, to be remembered
    /// with their places.
    var savedOverlaps: [String: [String: Float]] {
        windows.reduce(into: [:]) { saved, window in
            saved[window.agentID] = overlaps.reduce(into: [:]) { others, pair in
                if pair.key.first == window.agentID { others[pair.key.second] = pair.value }
                if pair.key.second == window.agentID { others[pair.key.first] = pair.value }
            }
        }
    }

    /// Puts back what `savedOverlaps` gave, as a visit begins. Windows it knows nothing of count as put
    /// down where they are.
    func restoreOverlaps(_ saved: [String: [String: Float]]) {
        for window in windows {
            guard let others = saved[window.agentID] else { continue }
            putDown.removeValue(forKey: window.agentID)
            for (other, overlap) in others where saved[other] != nil { overlaps[WindowPair(window.agentID, other)] = overlap }
        }
        settlePutDown()
        let depthTarget = stepViewEffects(deltaTime: 0)
        updateTemporaryPlaces(depthTarget: depthTarget)
        let eye = effectEye
        for var window in windows {
            guard let target = temporaryPlaces[window.agentID] else { continue }
            window.localPosition = target.position
            Self.aim(&window, at: eye)
            drawn[window.agentID]?.snapPose(to: window)
        }
    }

    // MARK: - Temporary Places

    /// How far each peeking window peeks now.
    var peeks: [String: WindowPeek] { temporaryPlaces.compactMapValues(\.peek) }

    /// Works out where every resting window stands this frame, in one pass from the windows' own places
    /// and the sizes they are drawn at: in its row with room beside it (`spread`), and from there as far
    /// aside as it must peek. This is the one place that moves a window from its own place, and nothing it
    /// does changes that place or the window's size.
    ///
    /// Peeks are worked out in true 3D from the eye, by one rule: what a resting window must satisfy
    /// where it is drawn, and the smallest move around the eye that satisfies it.
    ///
    /// It must:
    /// 1. hide nothing of a window held by hand, which never moves for another;
    /// 2. be in sight: not all but hidden behind the windows before it, all together;
    /// 3. not leave another resting window all but hidden that its own place in its row does not.
    ///
    /// Windows are placed nearest the eye first, after the held ones, so a window moves for those
    /// in front of it. One whose place in its row (home, here) satisfies all three is drawn there.
    ///
    /// Every choice this makes holds until it is clearly wrong, so a head that sways and a hand that
    /// trembles cannot make a window swing to and fro:
    /// - A window stays where it is, at home or where it already peeks, while half a peek strip is
    ///   in sight; less is all but hidden. Only when its place fails does it look for another.
    /// - It only moves to where a whole strip is in sight and a held window is clear by half a
    ///   strip's width, in depth too.
    /// - It remembers the scene in which its place failed, home or not (`PeekScene`), and while
    ///   things are still about where they were then, it only goes to a place that would have been
    ///   right there too, home included. Once no such scene is left, home is as good as before.
    /// - Two windows change places in the order only once one is clearly the nearer.
    func updateTemporaryPlaces(depthTarget: String?) {
        let eye = effectEye
        let restingWindows = windows.filter { $0.activity == .resting }
        var rows = standingRows(restingWindows)
        rememberStandingFits(rows)
        var proposed: [String: SpatialChatWindow] = [:]
        if let hold, let position = hold.openedAt, var held = window(for: hold.agentID) {
            held.localPosition = position
            if let placement = room(for: held, among: restingWindows, rows: rows, gap: Self.tileRowGap, acrossRows: false) {
                // Preview the same real places a drop would save. The held panel itself still
                // follows the hand, and every scale still comes from the current real layout.
                let forecast = (restingWindows + [held]).map { window in
                    var window = window
                    window.localPosition = placement.positions[window.agentID] ?? window.localPosition
                    return window
                }
                proposed = Dictionary(uniqueKeysWithValues: forecast.map { ($0.agentID, $0) })
                rows = standingRows(forecast)
            }
        }
        let inRow = spread(rows, proposed: proposed, includeDepth: true), last = temporaryPlaces
        let byID = Dictionary(uniqueKeysWithValues: windows.map { window in
            (window.agentID, window.activity == .resting
                ? atDrawnDepth(inRow[window.agentID] ?? window) : drawnWindow(window))
        })
        let scales = Dictionary(uniqueKeysWithValues: windows.map { window in
            (window.agentID, window.activity == .resting ? viewEffects(window.agentID).x : drawnScale(window.agentID))
        })
        updatePeekOrder(byID, eye: eye)
        let held = windows.filter { $0.activity != .resting }.map(heldFootprint)
        let places = byID.mapValues { window in
            PeekScene.Place(
                position: window.localPosition, isHeld: window.activity != .resting,
                size: SIMD2(Float(window.size.width), Float(window.size.height)) * scales[window.agentID]! / WindowOcclusion.pointsPerMeter
            )
        }
        let resting = peekOrder.compactMap { byID[$0] }
        let homes = resting.map { Self.footprint(of: $0, scale: scales[$0.agentID]!) }

        let rowMates = rows.reduce(into: [String: [String]]()) { peers, row in
            let ids = row.circle.windows.map(\.agentID)
            for id in ids { peers[id] = ids.filter { $0 != id } }
        }
        let homeFootprints = Dictionary(uniqueKeysWithValues: zip(resting.map(\.agentID), homes))
        var placedByID: [String: WindowFootprint] = [:]

        var placed: [WindowFootprint] = []
        var found: [String: TemporaryPlace] = [:]
        for (index, window) in resting.enumerated() {
            let agentID = window.agentID
            let now = PeekScene(
                eye: eye, places: places, held: held, before: placed, after: Array(homes[(index + 1)...]), window: window,
                scale: scales[agentID]!, rowMates: (rowMates[agentID] ?? []).compactMap { placedByID[$0] ?? homeFootprints[$0] }
            )
            peekScenes[agentID]?.removeAll { !$0.isAbout(now) }
            let home = WindowPeek(way: .right, angle: 0), lastPeek = last[agentID]?.peek
            let lastHolds = now.allowsStaying(at: lastPeek ?? home)
            if !lastHolds { peekScenes[agentID, default: []].append(now) }
            let isHome: Bool
            if lastPeek == nil {
                isHome = lastHolds
            } else if peekScenes[agentID, default: []].isEmpty {
                // What sent it away is gone: home is as good as it was before.
                isHome = now.allowsStaying(at: home)
            } else {
                isHome = canMove(to: home, in: now)
            }
            var peek = isHome ? nil : smallestPeek(in: now)
            if agentID == depthTarget, let lastPeek, lastHolds, now.preservesRowClearance(at: lastPeek) {
                // Pulling a peeking panel past its neighbour can make its usual position clear.
                // Keep the valid peek if returning would take it out from under the head ray
                // and undo the pull that made room in the first place.
                let ray = headRay.direction
                func hits(_ peek: WindowPeek) -> Bool {
                    let panel = now.footprint(at: peek).panel
                    return depthRetention(of: panel, scale: now.scale).hitDistance(from: eye, along: ray) != nil
                }
                if hits(lastPeek), !hits(peek ?? home) { peek = lastPeek }
            }
            var place = TemporaryPlace(position: window.localPosition)
            if let peek {
                peekMemory[agentID] = peek
                place.peek = peek
                place.position = Self.aside(window, peek.way, by: peek.angle, around: eye).localPosition
            }
            let footprint = place.peek.map(now.footprint(at:)) ?? homes[index]
            placed.append(footprint)
            placedByID[agentID] = footprint
            // The angular move preserves radius. Put the same travel back before the pose spring,
            // so rendering reapplies it once to the spring's result.
            let unshifted = inRow[agentID] ?? self.window(for: agentID) ?? window
            place.position = Self.pulling(place.position, by: -depthTravel(of: unshifted, from: eye), toward: eye)
            found[agentID] = place
        }
        temporaryPlaces = found
        // A window back home and no longer in the way may choose its way afresh next time.
        for agentID in peekMemory.keys where found[agentID]?.peek == nil {
            let window = byID[agentID]
            if window == nil || window?.activity != .resting || drawn[agentID]?.isPoseAtRest != false {
                peekMemory[agentID] = nil
            }
        }
    }

    /// Orders the resting windows nearest the eye first, keeping the order they had except where one
    /// is clearly nearer than the one before it.
    private func updatePeekOrder(_ byID: [String: SpatialChatWindow], eye: SIMD3<Float>) {
        func distance(_ agentID: String) -> Float { byID[agentID].map { simd_distance($0.localPosition, eye) } ?? 0 }
        var order = peekOrder.filter { byID[$0]?.activity == .resting }
        for window in windows where window.activity == .resting && !order.contains(window.agentID) {
            let place = order.firstIndex { distance($0) > distance(window.agentID) } ?? order.endIndex
            order.insert(window.agentID, at: place)
        }
        var isSettled = false
        while !isSettled {
            isSettled = true
            for index in order.indices.dropLast()
            where distance(order[index]) > distance(order[index + 1]) + PeekScene.clearDistance {
                order.swapAt(index, index + 1)
                isSettled = false
            }
        }
        peekOrder = order
    }

    /// Whether the window can move to `peek` now, and could have in every scene that moved it out of
    /// a place while things were about where they are now.
    private func canMove(to peek: WindowPeek, in now: PeekScene) -> Bool {
        now.allowsMoving(to: peek) && (peekScenes[now.window.agentID] ?? []).allSatisfy { $0.allowsMoving(to: peek) }
    }

    /// Where the window of `now` peeks: where it already does while it can stay there, coming back
    /// only as far as it could move to; else the smallest move to where it can be, over every way
    /// round. An angle counts more across what it is getting out of the way of, and up or down, than
    /// toward the side the window is already on (`AsideWay`), and half as much the way it peeks.
    private func smallestPeek(in now: PeekScene) -> WindowPeek? {
        let window = now.window, agentID = window.agentID
        let kept = peekMemory[agentID]
        if let kept, now.allowsStaying(at: kept), now.preservesRowClearance(at: kept) {
            guard canMove(to: kept, in: now) else { return kept }
            return WindowPeek(way: kept.way, angle: WindowOcclusion.lowestAngle(below: kept.angle) {
                let candidate = WindowPeek(way: kept.way, angle: $0)
                return now.preservesRowClearance(at: candidate) && canMove(to: candidate, in: now)
            })
        }

        let home = now.footprint(at: WindowPeek(way: .right, angle: 0))
        let inTheWay = (now.held + now.before).first { Self.overlap(home, $0, from: now.eye) }?.panel.center ?? home.panel.center
        let isOnRight = simd_dot(inTheWay - now.eye, Self.direction(.right, of: window)) <= 0
        func weight(_ way: AsideWay) -> Float {
            let weight = switch way {
            case .up, .down: AsideWay.uprightWeight
            case .right: isOnRight || kept?.way == way ? 1 : AsideWay.acrossWeight
            case .left: !isOnRight || kept?.way == way ? 1 : AsideWay.acrossWeight
            }
            return kept?.way == way ? weight / 2 : weight
        }
        func smallest(_ allows: (WindowPeek) -> Bool) -> WindowPeek? {
            var best: WindowPeek?
            var bestCost = Float.infinity
            for way in AsideWay.allCases.sorted(by: { weight($0) < weight($1) }) {
                // No farther than would still be the smallest.
                let limit = min(bestCost / weight(way), .pi)
                if let angle = WindowOcclusion.smallestAngle(upTo: limit, { allows(WindowPeek(way: way, angle: $0)) }),
                   angle * weight(way) < bestCost {
                    best = WindowPeek(way: way, angle: angle)
                    bestCost = angle * weight(way)
                }
            }
            return best
        }
        // Where there is no room for a whole strip, half of one is still in sight.
        return smallest { now.preservesRowClearance(at: $0) && canMove(to: $0, in: now) }
            ?? smallest { now.preservesRowClearance(at: $0) && now.allowsMoving(to: $0) }
            ?? smallest { canMove(to: $0, in: now) }
            ?? smallest(now.allowsMoving(to:))
            ?? smallest(now.allowsStaying(at:))

    }

    /// The body and tabs of a window held by hand, at the scale actually drawn.
    private func heldFootprint(_ window: SpatialChatWindow) -> WindowFootprint {
        WindowFootprint(window: drawnWindow(window), orientation: drawnOrientation(window), scale: drawnScale(window.agentID))
    }

    // MARK: - Rows

    /// How far apart in height the middles of two windows in one row may be, in meters: a good half of
    /// a window's height. Windows farther apart than that are in different rows. It does not go by how
    /// far away the windows are, so pushing everything out or pulling it in, which leaves every height
    /// as it is, leaves the rows as they are.
    nonisolated static let rowSpread: Float = 0.4

    /// The rows `windows` stand in around a user at `eye`, lowest first: every window is in one, and
    /// the windows in it are at about the same height, all the way round. This is the one place that
    /// says which windows are in a row. It goes by where windows were placed, not where they peek.
    ///
    /// There are as few rows as `rowSpread` allows, each with its windows as close together in
    /// height as can be, so a clear gap always parts two rows and a flight of stairs becomes several
    /// rows. A window so tall that it reaches past a whole row joins the row it overlaps most.
    nonisolated static func rows(of windows: [SpatialChatWindow], around eye: SIMD3<Float>) -> [SpatialRow] {
        guard !windows.isEmpty else { return [] }
        func half(_ window: SpatialChatWindow) -> Float { Float(window.size.height) / WindowOcclusion.pointsPerMeter / 2 }
        let heights = windows.map { 2 * half($0) }
        // Windows stacked edge to edge are always in different rows.
        let spread = min(rowSpread, median(heights))
        let tallest = max(2 * spread, median(heights))
        let tall = windows.filter { 2 * half($0) > tallest }

        var rows = parted(windows.filter { 2 * half($0) <= tallest }, spread: spread)
        let reaches = rows.map { row in
            (bottom: row.map { $0.localPosition.y - half($0) }.min()!, top: row.map { $0.localPosition.y + half($0) }.max()!)
        }
        var apart: [SpatialChatWindow] = []
        for window in tall {
            let y = window.localPosition.y, reach = half(window)
            func overlap(_ row: Int) -> Float { min(y + reach, reaches[row].top) - max(y - reach, reaches[row].bottom) }
            func away(_ row: Int) -> Float { abs((reaches[row].bottom + reaches[row].top) / 2 - y) }
            let beside = reaches.indices.filter { away($0) <= reach }
            if let row = beside.max(by: { (overlap($0), -away($0)) < (overlap($1), -away($1)) }) {
                rows[row].append(window)
            } else {
                apart.append(window)
            }
        }
        return (rows + parted(apart, spread: spread)).map(SpatialRow.init).sorted { $0.height < $1.height }
    }

    /// `windows` in as few groups as can be with no group's middles more than `spread` apart in
    /// height, and of those, the groups whose windows are closest together.
    private nonisolated static func parted(_ windows: [SpatialChatWindow], spread: Float) -> [[SpatialChatWindow]] {
        let sorted = windows.sorted { ($0.localPosition.y, $0.agentID) < ($1.localPosition.y, $1.agentID) }
        let heights = sorted.map(\.localPosition.y)
        let halfHeights = sorted.map { Float($0.size.height) / WindowOcclusion.pointsPerMeter / 2 }
        var topBelow = zip(heights, halfHeights).map { $0 + $1 }
        var bottomAbove = zip(heights, halfHeights).map { $0 - $1 }
        for index in topBelow.indices.dropFirst() {
            topBelow[index] = max(topBelow[index], topBelow[index - 1])
        }
        for index in bottomAbove.indices.dropLast().reversed() {
            bottomAbove[index] = min(bottomAbove[index], bottomAbove[index + 1])
        }
        // The best way to part the first `count` windows: how many groups, how loose they are, and
        // where the last one starts.
        var best: [(groups: Int, looseness: Float, start: Int)] = [(0, 0, 0)]
        var first = 0
        for count in 1..<(sorted.count + 1) {
            let last = count - 1
            // Only a clear band across every panel is a boundary. A taller panel can bridge it.
            if last > 0, bottomAbove[last] > topBelow[last - 1] {
                first = last
            }
            var choice = (groups: Int.max, looseness: Float.infinity, start: count - 1)
            for start in (first..<count).reversed() where heights[last] - heights[start] <= spread {
                let group = heights[start..<count], middle = group.reduce(0, +) / Float(group.count)
                let looseness = best[start].looseness + group.reduce(0) { $0 + ($1 - middle) * ($1 - middle) }
                if (best[start].groups + 1, looseness) < (choice.groups, choice.looseness) {
                    choice = (best[start].groups + 1, looseness, start)
                }
            }
            best.append(choice)
        }
        var groups: [[SpatialChatWindow]] = []
        var end = sorted.count
        while end > 0 {
            groups.append(Array(sorted[best[end].start..<end]))
            end = best[end].start
        }
        return groups
    }

    private nonisolated static func median(_ values: [Float]) -> Float {
        let sorted = values.sorted()
        return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
    }

    /// The rows of the windows on the turntable now, lowest first. One held by hand is in none until
    /// it is put down.
    func rows() -> [SpatialRow] {
        rows(of: windows.filter { $0.activity == .resting })
    }

    func rows(of candidates: [SpatialChatWindow]) -> [SpatialRow] {
        Self.rows(of: candidates, around: layoutEye)
    }

    /// Put the carried window's intended height and bearing at the mean home radius of its row.
    func indicatorCarryTarget(for window: SpatialChatWindow, at point: SIMD3<Float>) -> SIMD3<Float> {
        let resting = windows.filter { $0.activity == .resting && $0.agentID != window.agentID }
        var candidate = window
        candidate.localPosition = point
        let row = rows(of: resting + [candidate]).first { $0.agentIDs.contains(window.agentID) }
        let radii = resting.filter { row?.agentIDs.contains($0.agentID) == true }.map {
            hypot($0.localPosition.x - layoutEye.x, $0.localPosition.z - layoutEye.z)
        }
        let radius = radii.isEmpty ? Self.defaultArcRadius : radii.reduce(0, +) / Float(radii.count)
        let offset = point - layoutEye
        let bearing = offset.x == 0 && offset.z == 0 ? 0 : atan2(offset.x, -offset.z)
        return layoutEye + Self.arcPosition(azimuth: bearing, radius: radius, height: offset.y)
    }

    /// The middle of the level rows rest at, around a user at `eye`. Pushing out and pulling in are
    /// about this point, so a row at the level stays at it.
    func levelPoint(around eye: SIMD3<Float>) -> SIMD3<Float> { eye + SIMD3(0, rowLevel, 0) }

    /// The current row: the one at the level, or nearest to it.
    func currentRow(eye: SIMD3<Float>) -> SpatialRow? {
        let level = levelPoint(around: eye).y
        return rows().min { abs($0.height - level) < abs($1.height - level) }
    }

    /// The row of the first drawn window along the head's forward ray. When the ray misses, pick
    /// the row nearest in height to where the head points, whichever way round it points.
    func rowLookedAt(from headTransform: simd_float4x4) -> SpatialRow? {
        let eye = localEyePoint(from: headTransform), ahead = -headTransform.columns.2
        let direction = SIMD3(ahead.x, ahead.y, ahead.z)
        // A window the fists are putting down as they close belongs to its row already.
        let rows = self.rows(of: windows.filter { $0.activity == .resting || $0.activity.carry?.phase == .placing })
        let hit = windows.compactMap { window -> (agentID: String, depth: Float)? in
            guard window.activity == .resting else { return nil }
            let footprint = WindowFootprint(
                window: drawnWindow(window), orientation: drawnOrientation(window), scale: drawnScale(window.agentID)
            )
            let depths = footprint.quads.compactMap { $0.hitDistance(from: eye, along: direction) }
            return depths.min().map { (window.agentID, $0) }
        }.min { $0.depth < $1.depth }
        if let hit { return rows.first { $0.agentIDs.contains(hit.agentID) } }
        let tilt = atan2(ahead.y, hypot(ahead.x, ahead.z))
        func off(_ row: SpatialRow) -> Float {
            let distances = windows.filter { row.agentIDs.contains($0.agentID) }
                .map { hypot($0.localPosition.x - eye.x, $0.localPosition.z - eye.z) }
            return abs(atan2(row.height - eye.y, Self.median(distances)) - tilt)
        }
        return rows.min { off($0) < off($1) }
    }

    // MARK: - Gap Closers

    struct GapMove: Equatable {
        let agentID: String
        let padding: Float
    }

    struct GapCloser: Equatable {
        /// Allow the shown marker to survive a small head movement outside its border.
        static let exitPadding: Float = 0.08

        let pair: WindowPair
        let gap: RowCircle.Gap
        /// The visible border leaves space for each neighbour's scaled controls.
        let border: RowCircle.Gap
        let center: SIMD3<Float>
        let radius: Float
        let halfHeight: Float
        let plan: RowCircle.GapPlan
        /// Windows following the gap, up to the open sector or around to the fixed window.
        let moving: [GapMove]
        /// In a full circle the last gap is between the last moved window and the fixed one.
        let closingGap: RowCircle.Gap?

        var surface: RowMarkerSurface { .init(border: border, center: center, radius: radius, halfHeight: halfHeight) }
        var halfWidth: Float { surface.halfWidth }
        var cornerRadius: Float { surface.cornerRadius }

        func hitDistance(from eye: SIMD3<Float>, along ray: SIMD3<Float>, padding: Float = 0) -> Float? {
            surface.hitDistance(from: eye, along: ray, padding: padding)
        }
    }

    struct RowMarkerSurface: Equatable {
        let border: RowCircle.Gap
        let center: SIMD3<Float>
        let radius: Float
        let halfHeight: Float

        var halfWidth: Float { border.width * radius / 2 }
        var cornerRadius: Float { min(0.08, halfWidth / 2, halfHeight / 2) }

        /// Intersect the head ray with the marker's cylindrical surface in turntable space.
        /// Only a marker that is already shown gets the extra room around its edges.
        func hitDistance(from eye: SIMD3<Float>, along ray: SIMD3<Float>, padding: Float = 0) -> Float? {
            let halfStroke = ChatWindowControlLayout.strokeWidth / 2
            guard halfWidth > halfStroke, halfHeight > halfStroke else { return nil }
            let offset = eye - center
            let ground = SIMD2(offset.x, offset.z), direction = SIMD2(ray.x, ray.z)
            let a = simd_length_squared(direction), b = simd_dot(ground, direction)
            let discriminant = b * b - a * (simd_length_squared(ground) - radius * radius)
            guard a > 0, discriminant >= 0 else { return nil }
            let root = discriminant.squareRoot()
            let middle = (border.start + border.end) / 2
            return [(-b - root) / a, (-b + root) / a].first { distance in
                guard distance > 0 else { return false }
                let hit = offset + ray * distance
                let angle = SpatialTurntableController.shortestAngleDelta(
                    from: middle, to: SpatialTurntableController.horizontalAzimuth(of: hit)
                )
                let corner = SIMD2(
                    max(0, abs(angle) * radius - halfWidth + cornerRadius),
                    max(0, abs(hit.y) - halfHeight + cornerRadius)
                )
                return simd_length(corner) <= cornerRadius + padding
            }
        }
    }

    enum RowMarker: Equatable {
        enum ID: Hashable {
            case gap(WindowPair)
            case edge(String)

            var rowWindow: String {
                switch self {
                case .gap(let pair): pair.first
                case .edge(let window): window
                }
            }
        }

        case gap(GapCloser)
        case edge(window: String, surface: RowMarkerSurface)

        var id: ID {
            switch self {
            case .gap(let gap): .gap(gap.pair)
            case .edge(let window, _): .edge(window)
            }
        }

        var surface: RowMarkerSurface {
            switch self {
            case .gap(let gap): gap.surface
            case .edge(_, let surface): surface
            }
        }
    }

    func headDirectedRowMarker(retaining id: RowMarker.ID?) -> RowMarker? {
        let (eye, direction) = headRay
        let visible = windows.filter { drawnOpacity($0.agentID) > 0 }
        guard firstVisibleWindowHit(from: eye, along: direction, among: visible, includingTabs: true) == nil else { return nil }
        return Self.headDirectedRowMarker(in: rowMarkers(), from: eye, along: direction, retaining: id)
    }

    private nonisolated static func headDirectedRowMarker(
        in markers: [RowMarker], from eye: SIMD3<Float>, along direction: SIMD3<Float>, retaining id: RowMarker.ID?
    ) -> RowMarker? {
        let entry = markers.compactMap { marker in
            marker.surface.hitDistance(from: eye, along: direction).map { (marker, $0) }
        }.min { $0.1 < $1.1 }?.0
        return entry ?? markers.first {
            $0.id == id && $0.surface.hitDistance(from: eye, along: direction, padding: GapCloser.exitPadding) != nil
        }
    }

    func headDirectedGap(retaining pair: WindowPair?) -> GapCloser? {
        guard case .gap(let gap) = headDirectedRowMarker(retaining: pair.map(RowMarker.ID.gap)) else { return nil }
        return gap
    }

    /// Compare the drawn surfaces without taking part in input hit testing.
    func crosshairSurface(
        from eye: SIMD3<Float>, along ray: SIMD3<Float>, marker: RowMarker?
    ) -> (distance: Float, normal: SIMD3<Float>, kind: String)? {
        let visible = windows.filter { drawnOpacity($0.agentID) > 0 }
        let window = firstVisibleWindowHit(from: eye, along: ray, among: visible, includingTabs: true)
        if let marker, let distance = marker.surface.hitDistance(from: eye, along: ray),
           window.map({ distance < $0.distance }) ?? true {
            let radial = (eye + ray * distance) - marker.surface.center
            let kind = switch marker {
            case .gap: "gap"
            case .edge: "tile"
            }
            return (distance, simd_normalize(SIMD3(radial.x, 0, radial.z)), kind)
        }
        return window.map { ($0.distance, $0.quad.normal, "window") }
    }

    /// The precise rendered hit, before a caller's settings or retention policy.
    private func firstVisibleWindowHit(
        from eye: SIMD3<Float>, along ray: SIMD3<Float>, among candidates: [SpatialChatWindow], includingTabs: Bool
    ) -> (id: String, distance: Float, quad: WindowQuad)? {
        var nearest: (id: String, distance: Float, quad: WindowQuad)?
        for window in candidates {
            let footprint = heldFootprint(window)
            for quad in includingTabs ? footprint.quads : [footprint.panel] {
                if let distance = quad.hitDistance(from: eye, along: ray),
                   nearest.map({ distance < $0.distance }) ?? true {
                    nearest = (window.agentID, distance, quad)
                }
            }
        }
        return nearest
    }

    nonisolated static func headDirectedGap(
        in gaps: [GapCloser], from eye: SIMD3<Float>, along direction: SIMD3<Float>,
        retaining pair: WindowPair?
    ) -> GapCloser? {
        guard case .gap(let gap) = headDirectedRowMarker(in: gaps.map(RowMarker.gap), from: eye, along: direction,
                                                        retaining: pair.map(RowMarker.ID.gap)) else { return nil }
        return gap
    }

    func gapClosers() -> [GapCloser] {
        rowMarkers().compactMap {
            if case .gap(let gap) = $0 { return gap }
            return nil
        }
    }

    func rowMarkers() -> [RowMarker] {
        let center = levelMiddle
        return rows().flatMap { row -> [RowMarker] in
            guard row.agentIDs.count >= 2 else { return [] }
            let order = circle(windows.filter { row.agentIDs.contains($0.agentID) })
            let rowWindows = order.windows.compactMap { window(for: $0.agentID) }
            func gaps(in footprints: [WindowFootprint]) -> [RowCircle.Gap] {
                order.gaps(edges: zip(order.windows, footprints).map { item, footprint in
                    Self.gapEdges(of: footprint, about: center, relativeTo: Self.horizontalAzimuth(of: item.offset))
                })
            }
            let footprints = rowWindows.map { gapFootprint($0, at: $0.localPosition) }
            let gapsAtRest = gaps(in: footprints)
            let plans = RowCircle.gapPlans(gapsAtRest)
            let open = RowCircle.openSector(in: gapsAtRest)
            guard !plans.isEmpty || open != nil else { return [] }
            let radii = footprints.map { hypot($0.panel.center.x - center.x, $0.panel.center.z - center.z) }
            let radius = radii.reduce(0, +) / Float(radii.count)
            guard radius > 0 else { return [] }
            let height = footprints.reduce(0) { $0 + $1.panel.center.y } / Float(footprints.count)
            let rowCenter = SIMD3(center.x, height, center.z)
            let controls = 2 * ChatWindowControlLayout.controlGap + ChatWindowControlLayout.strokeWidth
            let ordinary = plans.map { plan -> RowMarker in
                let index = plan.index, gap = gapsAtRest[index], countInRow = gapsAtRest.count
                let next = (index + 1) % countInRow
                let leftPadding = controls * edgeScale(at: rowWindows[index].localPosition) / radius
                let rightPadding = controls * edgeScale(at: rowWindows[next].localPosition) / radius
                let border = RowCircle.Gap(start: gap.start + leftPadding, end: gap.end - rightPadding)
                let count = plan.openSector.map { ($0 - index + countInRow) % countInRow } ?? countInRow - 1
                let moving = (0..<count).map { offset in
                    GapMove(agentID: order.windows[(next + offset) % countInRow].agentID,
                            padding: offset == 0 ? plan.reference : gapsAtRest[(index + offset) % countInRow].width)
                }
                let closingGap = plan.openSector == nil ? gapsAtRest[(index + countInRow - 1) % countInRow] : nil
                return .gap(GapCloser(
                    pair: WindowPair(order.windows[index].agentID, order.windows[next].agentID),
                    gap: gap, border: border, center: rowCenter, radius: radius,
                    halfHeight: min(footprints[index].panel.halfHeight, footprints[next].panel.halfHeight),
                    plan: plan, moving: moving, closingGap: closingGap
                ))
            }
            guard let open else { return ordinary }
            let sector = gapsAtRest[open], next = (open + 1) % rowWindows.count
            let width = min(0.34 / radius, sector.width / 3)
            let ends = [(open, sector.start, Float(1)), (next, sector.end, Float(-1))]
            let edges = ends.compactMap { index, angle, direction -> RowMarker? in
                let separation = (controls * edgeScale(at: rowWindows[index].localPosition) + 0.04) / radius
                guard separation + width <= sector.width / 2 else { return nil }
                let near = angle + direction * separation, far = near + direction * width
                let surface = RowMarkerSurface(border: .init(start: min(near, far), end: max(near, far)),
                                               center: rowCenter, radius: radius, halfHeight: width * radius / 2)
                return .edge(window: rowWindows[index].agentID, surface: surface)
            }
            return ordinary + edges
        }
    }

    func gapMarkerPeeks() -> [WindowQuad] {
        peeks.keys.compactMap { window(for: $0) }.flatMap { heldFootprint($0).quads }
    }

    private func gapFootprint(_ window: SpatialChatWindow, at position: SIMD3<Float>) -> WindowFootprint {
        var candidate = window
        candidate.localPosition = position
        Self.aim(&candidate, at: effectEye)
        return layoutFootprint(candidate, scale: edgeScale(at: position))
    }

    private nonisolated static func gapEdges(
        of footprint: WindowFootprint, about center: SIMD3<Float>, relativeTo middle: Float
    ) -> (left: Float, right: Float) {
        let angles = footprint.quads.flatMap(\.corners).map {
            Self.shortestAngleDelta(from: middle, to: Self.horizontalAzimuth(of: $0 - center))
        }
        return (angles.min()!, angles.max()!)
    }

    @discardableResult
    func closeGap(_ pair: WindowPair) -> Bool {
        guard !isTurntableManipulated, let closer = gapClosers().first(where: { $0.pair == pair }) else { return false }
        finishWindowCoasts(Set(closer.moving.map(\.agentID) + [pair.first, pair.second]))
        let center = levelMiddle
        func place(sharing share: Float) -> (positions: [String: SIMD3<Float>], lastEdge: Float) {
            var previousEdge = closer.gap.start
            var positions: [String: SIMD3<Float>] = [:]
            for move in closer.moving {
                guard let window = window(for: move.agentID) else { continue }
                let offset = window.localPosition - center
                let radius = hypot(offset.x, offset.z)
                var angle = Self.horizontalAzimuth(of: offset)
                func position() -> SIMD3<Float> { center + Self.arcPosition(azimuth: angle, radius: radius, height: offset.y) }
                func edges() -> (left: Float, right: Float) {
                    Self.gapEdges(of: gapFootprint(window, at: position()), about: center, relativeTo: angle)
                }
                let target = previousEdge + move.padding + share
                for _ in 0..<12 {
                    let error = Self.shortestAngleDelta(from: angle + edges().left, to: target)
                    angle += error
                    if abs(error) < 1e-4 { break }
                }
                positions[move.agentID] = position()
                previousEdge = angle + edges().right
            }
            return (positions, previousEdge)
        }
        var share = closer.plan.share
        var result = place(sharing: share)
        if let last = closer.closingGap {
            // Scale can change the sum of window widths. Reconcile the gap back
            // to the fixed window with the same share already given to the other gaps.
            for _ in 0..<12 {
                let error = Self.shortestAngleDelta(from: result.lastEdge + last.width + share, to: last.end)
                if abs(error) < 1e-4 { break }
                share += error / Float(closer.moving.count + 1)
                result = place(sharing: share)
            }
        }
        makePermanent(result.positions)
        return true
    }

    // MARK: - Tile Row

    /// The room between neighbors in the row, seen from the eye.
    nonisolated static let tileRowGap: Float = 5 * .pi / 180
    /// The least it shrinks to: the resize corners of both neighbors still fit between them.
    nonisolated static let tileRowSmallestGap: Float = 2.5 * .pi / 180
    /// How far to either side of straight ahead a window of the row can reach and still be in front.
    nonisolated static let tileRowFront: Float = 45 * .pi / 180

    /// The room between neighbors in a row centered ahead: the most, up to `tileRowGap` and what the full circle has, that keeps as many of them
    /// in front as `tileRowSmallestGap` to `tileRowGap` can.
    nonisolated static func tileRowGap(between reaches: [Float]) -> Float {
        tileRowGap(between: reaches.map { (left: $0, right: $0) })
    }

    private struct TileRowSpan {
        let left: Float
        let right: Float
        let gaps: Float

        nonisolated func isInFront(at gap: Float) -> Bool {
            left + gaps * gap > -SpatialTurntableController.tileRowFront - 1e-4
                && right + gaps * gap < SpatialTurntableController.tileRowFront + 1e-4
        }

        nonisolated func boundaryGap(leading: Bool) -> Float {
            let front = SpatialTurntableController.tileRowFront
            return leading ? (-front - left) / gaps : (front - right) / gaps
        }
    }

    private nonisolated static func tileRowSpans(
        between reaches: [(left: Float, right: Float)]
    ) -> (windows: [TileRowSpan], width: Float, widest: Float) {
        let width = reaches.reduce(0) { $0 + $1.left + $1.right }, count = Float(reaches.count)
        let widest = min(tileRowGap, max((2 * .pi - width) / count, tileRowSmallestGap))
        var edge = -width / 2
        let windows = reaches.enumerated().map { index, reach in
            let right = edge + reach.left + reach.right
            defer { edge = right }
            return TileRowSpan(left: edge, right: right, gaps: Float(index) - (count - 1) / 2)
        }
        return (windows, width, widest)
    }

    private nonisolated static func tileRowGap(between reaches: [(left: Float, right: Float)]) -> Float {
        let row = tileRowSpans(between: reaches)
        let candidates = row.windows.filter { $0.gaps != 0 }.flatMap {
            [$0.boundaryGap(leading: true), $0.boundaryGap(leading: false)]
        }
        func inFront(_ gap: Float) -> Int { row.windows.count { $0.isInFront(at: gap) } }
        return ([row.widest] + candidates.filter { $0 >= tileRowSmallestGap && $0 < row.widest })
            .max { (inFront($0), $0) < (inFront($1), $1) }!
    }

    /// Puts the windows of the current row next to each other in front of the user, centered on where
    /// they face, keeping them in order from left to right; one behind goes to the end of the row it
    /// is nearer. One alone is straight ahead and two are side by side about the middle. More windows
    /// carry on as far round either side, and behind when those are full; if even the full circle has
    /// no room the row moves out just until it has. They are as far apart as the sizes they are drawn at
    /// with the head facing the middle of the row need. The row stays at its height, at the level or not, and
    /// its windows share that and the middle one of their distances. These are real moves: homes change and are
    /// saved, and the windows spring there. The gap between them shrinks first, if that keeps more of them
    /// in front or saves moving out (`tileRowGap(between:)`).
    func tileRow(headTransform: simd_float4x4, windowInRow: String? = nil, centeringAzimuth: Float? = nil) {
        finishMoves()
        latestHeadTransform = headTransform
        settlePutDown()
        let eye = localEyePoint(from: headTransform), gaze = Self.headForwardAzimuth(from: headTransform)
        let ahead = centeringAzimuth ?? gaze
        let selected = windowInRow.map { id in rows().first { $0.agentIDs.contains(id) } } ?? currentRow(eye: eye)
        guard let current = selected else { return }
        stopTurning(current.agentIDs)
        finishWindowCoasts(current.agentIDs)

        // From where they stand, which is not in their own places while the turntable is pulled in.
        let shown = spread(standingRows())
        let row = windows.indices.filter { current.agentIDs.contains(windows[$0].agentID) }.map { index in
            let offset = (shown[windows[index].agentID] ?? windows[index]).localPosition - eye
            return (index: index, aside: Self.shortestAngleDelta(from: gaze, to: Self.horizontalAzimuth(of: offset)),
                    distance: hypot(offset.x, offset.z))
        }.sorted { ($0.aside, $0.index) < ($1.aside, $1.index) }

        let height = SpatialRow(row.map { shown[windows[$0.index].agentID] ?? windows[$0.index] }).height, rise = height - eye.y
        let items = row.map { rowWindow(windows[$0.index]) }
        func place(_ aside: Float, at distance: Float) -> SIMD3<Float> { Self.arcPosition(azimuth: ahead + aside, radius: distance, height: rise) }
        /// Settle the drawn widths for a particular gap or front boundary before comparing how
        /// many fit in front. Changing the chosen boundary inside the size iteration can cycle.
        func tiled(at distance: Float) -> (asides: [Float], needed: Float) {
            typealias Preview = (asides: [Float], needed: Float, gap: Float, inFront: Int)
            let center = place(0, at: distance)
            func preview(boundary: (index: Int, leading: Bool)? = nil) -> Preview {
                var scales = [Float](repeating: 1, count: row.count)
                var result: Preview = ([], 0, Self.tileRowGap, 0)
                for _ in 0..<60 {
                    let reaches = zip(items, scales).map { item, scale in
                        RowCircle.reach(item.half * scale, leadingWidth: item.leadingWidth * scale, distance: distance, rise: rise)
                    }
                    let spans = Self.tileRowSpans(between: reaches)
                    let candidate = boundary.map { spans.windows[$0.index].boundaryGap(leading: $0.leading) } ?? spans.widest
                    let gap = min(max(candidate, Self.tileRowSmallestGap), spans.widest)
                    let asides = zip(spans.windows, reaches).map { span, reach in
                        span.left + span.gaps * gap + reach.left
                    }
                    result = (asides, spans.width + Float(row.count) * Self.tileRowSmallestGap,
                              gap, spans.windows.count { $0.isInFront(at: gap) })
                    let next = asides.map {
                        edgeScaling.scale(ofWindowAt: place(min(max($0, -.pi), .pi), at: distance), from: .zero, facing: center)
                    }
                    let change = zip(next, scales).map { abs($0 - $1) }.max() ?? 0
                    if change < 1e-5 { break }
                    scales = zip(scales, next).map { ($0 + $1) / 2 }
                }
                return result
            }

            var best = preview()
            if best.inFront < row.count, best.gap > Self.tileRowSmallestGap {
                // A smaller gap only earns its place by bringing another panel fully in front.
                for index in row.indices where 2 * index != row.count - 1 {
                    for leading in [true, false] {
                        let candidate = preview(boundary: (index, leading))
                        if (candidate.inFront, candidate.gap) > (best.inFront, best.gap) { best = candidate }
                    }
                }
            }
            return (best.asides, best.needed)
        }
        var distance = Self.median(row.map(\.distance))
        if !isTurntableGrabbed { layoutEye = eye }
        // Next to each other, none is over another any more.
        overlaps = overlaps.filter { !current.agentIDs.contains($0.key.first) || !current.agentIDs.contains($0.key.second) }
        for _ in 0..<12 {
            let tile = tiled(at: distance)
            // Preserve the order in the provisional circle until there is room to fit the whole row.
            let fraction = min(1, 2 * .pi / tile.needed)
            for (item, aside) in zip(row, tile.asides) {
                windows[item.index].localPosition = eye + place(aside * fraction, at: distance)
            }
            // Far enough that they also fit as they grow and shrink with the head turned elsewhere.
            let more = leastMultiplier(circle(row.map { windows[$0.index] }))
            if more < 1.0001 { break }
            distance *= more
        }
        for item in row {
            Self.aim(&windows[item.index], at: eye)
            windows[item.index].hasCustomPlacement = true
            putDown[windows[item.index].agentID] = nil
            savedCustomPlacements[windows[item.index].agentID] = windows[item.index].localPosition
        }
        rebaseGrab(row.map { windows[$0.index].agentID })
        layoutChangedByModel = true
    }

    // MARK: - In the Hand

    /// What a hand has hold of: one spot of a window, which stays under the hand as the window moves,
    /// turns to face the user and is drawn smaller or larger.
    struct HandHold: Equatable, Sendable {
        let agentID: String
        /// The spot, in the window's own space at its full size, in meters from its middle.
        let spot: SIMD3<Float>
        /// Where the hand is in the room.
        var hand: SIMD3<Float>
        /// Keep the pickup's forward travel out of the real drag, even as drawn depth changes.
        let depthAtPickup: Float
        /// The corner it resizes the window by, and the size that had, in points.
        var resizing: Resizing?

        struct Resizing: Equatable, Sendable {
            let corner: ChatResizeCorner
            let startSize: CGSize
            let depthOffset: SIMD3<Float>
        }
    }

    /// The hand takes a window by its bar, or another spot of it, at `hand` on the turntable.
    @discardableResult
    func beginDrag(agentID: String, at hand: SIMD3<Float>) -> Bool {
        guard beginDrag(agentID: agentID) else { return false }
        hold(agentID, at: hand)
        return true
    }

    /// The hand takes a window by a bottom corner, at `hand` on the turntable, to resize it.
    @discardableResult
    func beginResize(agentID: String, corner: ChatResizeCorner, at hand: SIMD3<Float>) -> Bool {
        guard beginResize(agentID: agentID) else { return false }
        hold(agentID, at: hand, corner: corner)
        return true
    }

    private func hold(_ agentID: String, at hand: SIMD3<Float>, corner: ChatResizeCorner? = nil) {
        guard let window = window(for: agentID) else { return }
        holdDepthReach(of: window)
        let resizing = corner.map {
            HandHold.Resizing(corner: $0, startSize: window.size,
                              depthOffset: drawnWindow(window).localPosition - window.localPosition)
        }
        handHold = HandHold(
            agentID: agentID, spot: spot(of: window, at: hand), hand: turntableOrigin + hand,
            depthAtPickup: depthTravel(of: window, from: effectEye), resizing: resizing
        )
    }

    /// The hand that has hold of a window has moved to `hand` on the turntable.
    func moveHand(to hand: SIMD3<Float>) {
        guard hand.x.isFinite, hand.y.isFinite, hand.z.isFinite else { return }
        handHold?.hand = turntableOrigin + hand
        followHand()
    }

    /// Which spot of a window, as it is drawn, is at `point` on the turntable.
    func spot(of window: SpatialChatWindow, at point: SIMD3<Float>) -> SIMD3<Float> {
        let shown = drawnWindow(window)
        return drawnOrientation(window).inverse.act(point - shown.localPosition) / max(drawnScale(window.agentID), 1e-3)
    }

    /// Puts a window the hand drags where its spot is under the hand, at the size it is drawn now.
    func followHand() {
        guard let held = handHold, held.resizing == nil, window(for: held.agentID)?.activity == .dragging else { return }
        let eye = localEyePoint(from: latestHeadTransform)
        let pivot = effectEye
        let middle = Self.middle(holding: held.spot * drawnScale(held.agentID), at: held.hand - turntableOrigin, facing: eye)
        let position = Self.pulling(middle, by: -held.depthAtPickup, toward: pivot)
        // When the pull and grip use different eyes, face the real eye from the displayed center.
        let drawnCenter = pivot != eye && held.depthAtPickup > 0 ? middle : nil
        moveWindow(agentID: held.agentID, toLocalPosition: position, headTransform: latestHeadTransform, facingFrom: drawnCenter)
    }

    /// Where a window in the hand would be put down now: where it is drawn, less the Depth it still
    /// has. Depth eased out after pickup leaves the grip on the hand's sight ray, so this is not where
    /// the window's middle was pushed back to as it was taken.
    func placeInHand(_ window: SpatialChatWindow) -> SpatialChatWindow {
        var shown = drawnWindow(window)
        shown.localPosition = Self.pulling(shown.localPosition, by: -depthTravel(of: window, from: effectEye), toward: effectEye)
        return shown
    }

    /// Put the window down where it is seen, less the Depth it still has, so the release spring starts
    /// at rest. Its middle as pushed back at pickup sits higher than that for a bar below the panel.
    func finishDrawnGrip(at index: Int) {
        let window = windows[index]
        guard window.activity == .dragging, let held = handHold, held.agentID == window.agentID,
              depthTravel(of: window, from: effectEye) != held.depthAtPickup else { return }
        let put = placeInHand(window)
        windows[index].localYaw = put.localYaw
        windows[index].localPitch = put.localPitch
        setPlace(index, to: put.localPosition)
        drawn[window.agentID]?.snapPose(to: put)
    }

    /// Where the middle of a window that faces `eye` is when its `spot`, in its own space as it is
    /// drawn, is at `hand`. A hand nearer the eye than the spot is to the middle has the window at the eye.
    nonisolated static func middle(holding spot: SIMD3<Float>, at hand: SIMD3<Float>, facing eye: SIMD3<Float>) -> SIMD3<Float> {
        let toHand = hand - eye
        // The spot as seen from the eye by a window straight ahead: no farther away than the hand is.
        let ahead = max(simd_length_squared(toHand) - spot.x * spot.x - spot.y * spot.y, 0).squareRoot()
        // Tilted until it is as high as the hand, then turned until it is the same way round.
        let reach = hypot(spot.y, ahead)
        guard reach > 1e-6 else { return eye }
        let pitch = asin(min(max(toHand.y / reach, -1), 1)) - atan2(spot.y, ahead)
        let tilted = simd_quatf(angle: pitch, axis: SIMD3(1, 0, 0)).act(SIMD3(spot.x, spot.y, -ahead))
        let yaw = atan2(toHand.x, toHand.z) - atan2(tilted.x, tilted.z)
        let facing = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: pitch, axis: SIMD3(1, 0, 0))
        return eye - facing.act(SIMD3(0, 0, spot.z + ahead))
    }

    /// The real size, in points, from the hand's travel in the panel plane at its drawn scale.
    /// Depth after pickup changes the display, so it does not count as hand travel.
    var sizeInHand: (agentID: String, size: CGSize)? {
        guard let held = handHold, let resizing = held.resizing, let window = window(for: held.agentID),
              window.activity == .resizing else { return nil }
        let hand = held.hand - turntableOrigin - resizing.depthOffset
        let point = Self.orientation(of: window).inverse.act(hand - window.localPosition) / max(drawnScale(window.agentID), 1e-3)
        let moved = (point - held.spot) * WindowOcclusion.pointsPerMeter
        return (held.agentID, CGSize(
            width: resizing.startSize.width + CGFloat(2 * resizing.corner.outward * moved.x),
            height: resizing.startSize.height - CGFloat(2 * moved.y)
        ))
    }

    // MARK: - Springs

    /// How far round the user a window's spring reaches ahead of it at most.
    nonisolated static let springReach: Float = .pi / 3

    /// Where a window drawn at `position` springs toward on its way to `target`: there, or while that
    /// is far round `eye`, a place on the way round, so it goes round the user and not through them.
    nonisolated static func onTheWay(
        to target: SpatialChatWindow, from position: SIMD3<Float>, around eye: SIMD3<Float>
    ) -> SpatialChatWindow {
        let offset = target.localPosition - eye
        let round = shortestAngleDelta(from: horizontalAzimuth(of: position - eye), to: horizontalAzimuth(of: offset))
        guard abs(round) > springReach else { return target }
        var onTheWay = target
        let back = round - (round < 0 ? -springReach : springReach)
        onTheWay.localPosition = eye + simd_quatf(angle: back, axis: SIMD3(0, 1, 0)).act(offset)
        aim(&onTheWay, at: eye)
        return onTheWay
    }

    /// Moves every window's drawn pose a frame along its spring toward its target: where the hand
    /// has it if held, else its temporary place. Scale and opacity spring to 1, which is a
    /// new window's pop-in.
    func stepWindowSprings(deltaTime: Float) {
        let omega = Self.windowSpringStiffness
        let eye = effectEye
        var next: [String: DrawnWindow] = [:]
        for window in windows {
            var state = drawn[window.agentID] ?? DrawnWindow(window)
            if window.activity != .resting {
                state.snapPose(to: window)
            } else {
                var place = window
                if let temporary = temporaryPlaces[window.agentID], temporary.position != window.localPosition {
                    place.localPosition = temporary.position
                    Self.aim(&place, at: eye)
                }
                let target = Self.onTheWay(to: place, from: state.position, around: eye)
                let targetAngles = SIMD2(
                    state.angles.x + Self.shortestAngleDelta(from: state.angles.x, to: target.localYaw),
                    target.localPitch
                )
                var radius = simd_distance(state.position, eye)
                let targetRadius = simd_distance(target.localPosition, eye)
                LayoutSpring.step(&radius, &state.radialVelocity, toward: targetRadius, omega: omega, deltaTime: deltaTime)
                LayoutSpring.step(&state.position, &state.velocity, toward: target.localPosition, omega: omega, deltaTime: deltaTime)
                let offset = state.position - eye, distance = simd_length(offset)
                if distance > 0 { state.position = eye + offset * (radius / distance) }
                // The position spring follows the direction. Its radial component would
                // otherwise keep pushing on a chord we are already correcting above.
                if distance > 0 {
                    let direction = offset / distance
                    state.velocity -= direction * simd_dot(state.velocity, direction)
                }
                LayoutSpring.step(&state.angles, &state.angularVelocity, toward: targetAngles, omega: omega, deltaTime: deltaTime)
                if simd_distance(state.position, target.localPosition) < 1e-5, simd_length(state.velocity) < 1e-4, abs(state.radialVelocity) < 1e-4,
                   simd_distance(state.angles, targetAngles) < 1e-5, simd_length(state.angularVelocity) < 1e-4 {
                    state.snapPose(to: target)
                }
            }
            LayoutSpring.step(&state.appearance, &state.appearanceVelocity, toward: .one, omega: omega, deltaTime: deltaTime)
            if simd_distance(state.appearance, .one) < 1e-5, simd_length(state.appearanceVelocity) < 1e-4 {
                state.appearance = .one
                state.appearanceVelocity = .zero
            }
            next[window.agentID] = state
        }
        drawn = next
    }

    /// WK27: taking hold of a window takes it from where it is drawn, which becomes where it is.
    func commitDrawnPose(at index: Int) {
        let agentID = windows[index].agentID
        temporaryPlaces[agentID] = nil
        peekMemory[agentID] = nil
        guard windows[index].activity == .resting, var state = drawn[agentID] else { return }
        let moved = simd_distance(state.position, windows[index].localPosition) > 1e-6
        windows[index].localPosition = state.position
        windows[index].localYaw = state.angles.x
        windows[index].localPitch = state.angles.y
        if moved {
            windows[index].hasCustomPlacement = true
            savedCustomPlacements[agentID] = state.position
        }
        state.velocity = .zero
        state.angularVelocity = .zero
        state.radialVelocity = 0
        drawn[agentID] = state
    }
}
