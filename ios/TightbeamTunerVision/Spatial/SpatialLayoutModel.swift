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
    /// Scale and opacity: a window popping in starts small and clear and springs to 1 and 1.
    var appearance: SIMD2<Float> = .one
    var appearanceVelocity: SIMD2<Float> = .zero
    /// How much smaller it is drawn away from the head's direction (`EdgeScaling`), on its own spring.
    /// Nil until the first frame, which takes it as it is.
    var edgeScale: Float?
    var edgeScaleVelocity: Float = 0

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
    }

    var isPoseAtRest: Bool { velocity == .zero && angularVelocity == .zero }
}

/// Where a resting window stands for now, beside its own place, which this never changes: worked out
/// from all the windows' own places and sizes every frame (`updateTemporaryPlaces`).
struct TemporaryPlace: Equatable, Sendable {
    /// Where it stands in its row, with room for the windows beside it.
    var inRow: SIMD3<Float>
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

    /// Nil without any rows. `rows` need not be near the level. `ending` is the row that comes to the
    /// level, or nil for the one their speed takes them to.
    init?(rows: [Float], velocity: Float, pull: Float, ending: Int? = nil) {
        guard !rows.isEmpty else { return nil }
        self.rows = rows
        self.velocity = velocity
        self.pull = pull
        self.ending = ending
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

    /// Pushes or pulls the rows `scale` times as far from the level.
    mutating func scale(by scale: Float) { rows = rows.map { $0 * scale } }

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

    /// The window as it is drawn this frame. A window held by hand is drawn where the hand has it.
    func drawnWindow(_ window: SpatialChatWindow) -> SpatialChatWindow {
        guard window.activity == .resting, let drawn = drawn[window.agentID] else { return window }
        var shown = window
        shown.localPosition = drawn.position
        shown.localYaw = drawn.angles.x
        shown.localPitch = drawn.angles.y
        return shown
    }

    /// How big the window is drawn: springing up as it pops in, or growing out of its indicator's
    /// flag as it is carried, and smaller the further it is from the head's direction. One coming out
    /// of its flag is as large as that at first, wherever it is.
    func drawnScale(_ agentID: String) -> Float {
        let edge = edgeScale(agentID)
        if let window = window(for: agentID), let carry = window.activity.carry {
            return edge * IndicatorWindowMorph.scale(
                carry.morph.progress, flagWidth: Float(carry.flagSize.width), windowWidth: Float(window.size.width) * edge
            )
        }
        return edge * max(drawn[agentID]?.appearance.x ?? 1, 0)
    }

    /// How much smaller the window is drawn than it is, for being away from the head's direction.
    func edgeScale(_ agentID: String) -> Float {
        if let scale = drawn[agentID]?.edgeScale { return scale }
        return window(for: agentID).map { edgeScale(at: $0.localPosition) } ?? 1
    }

    /// The same for a window that rests with its middle at `position`.
    func edgeScale(at position: SIMD3<Float>) -> Float {
        edgeScaling.scale(ofWindowAt: position, from: localEyePoint(from: latestHeadTransform), head: latestHeadTransform)
    }

    /// Moves every window's scale a frame along its spring toward what it is from where the head is now
    /// and the window's own place, or where it is held. Where it peeks or makes room for another does not
    /// count: that goes by these sizes.
    func stepEdgeScales(deltaTime: Float, rows: [StandingRow]) {
        let standing = rows.reduce(into: [String: SIMD3<Float>]()) { places, row in
            for window in row.circle.windows where window.pinned == nil { places[window.agentID] = levelMiddle + row.place(of: window) }
        }
        for window in windows {
            var state = drawn[window.agentID] ?? DrawnWindow(window)
            let target = edgeScale(at: standing[window.agentID] ?? window.localPosition)
            var scale = state.edgeScale ?? target
            LayoutSpring.step(&scale, &state.edgeScaleVelocity, toward: target, omega: EdgeScaling.stiffness, deltaTime: deltaTime)
            if abs(scale - target) < 1e-5, abs(state.edgeScaleVelocity) < 1e-4 { (scale, state.edgeScaleVelocity) = (target, 0) }
            state.edgeScale = scale
            drawn[window.agentID] = state
        }
    }

    /// Which way the window is drawn facing, in turntable space. One coming out of its indicator
    /// turns from the way the indicator faces to its own.
    func drawnOrientation(_ window: SpatialChatWindow) -> simd_quatf {
        let own = Self.orientation(of: drawnWindow(window))
        guard let carry = window.activity.carry, let indicator = indicators.worldPose(of: window.agentID) else { return own }
        return simd_slerp(indicator.orientation, own, carry.morph.progress)
    }

    func isPoppingIn(_ agentID: String) -> Bool { drawn[agentID].map { $0.appearance != .one } ?? false }
    func drawnOpacity(_ agentID: String) -> Float { min(max(drawn[agentID]?.appearance.y ?? 1, 0), 1) }

    /// The window's panel as the eye sees it, in turntable space.
    nonisolated static func quad(of window: SpatialChatWindow) -> WindowQuad {
        WindowQuad(position: window.localPosition, orientation: orientation(of: window), size: window.size)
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

    // MARK: - Rows Round the User

    /// The middle of the level rows rest at, around where the user last arranged the windows from.
    var levelMiddle: SIMD3<Float> { levelPoint(around: layoutEye) }

    /// One row, as near as it stands now.
    struct StandingRow {
        let circle: RowCircle
        /// How many times as far away as their own places its windows stand: one, or more for a row that
        /// is full and comes no nearer.
        let multiplier: Float
        let nearest: Float

        /// Where a window of the row stands, from the middle of the level, before it makes room for others.
        func place(of window: RowCircle.Window) -> SIMD3<Float> {
            RowCircle.place(window.offset, times: multiplier, nearest: nearest)
        }
    }

    private func circle(_ windows: [SpatialChatWindow]) -> RowCircle {
        RowCircle(windows.map {
            RowCircle.Window(
                agentID: $0.agentID, offset: $0.localPosition - levelMiddle,
                half: SIMD2(Float($0.size.width), Float($0.size.height)) / WindowOcclusion.pointsPerMeter / 2
            )
        }) { overlaps[$0] }
    }

    private func circles(_ windows: [SpatialChatWindow]) -> [RowCircle] {
        Self.rows(of: windows, around: layoutEye).map { row in circle(windows.filter { row.agentIDs.contains($0.agentID) }) }
    }

    /// The least multiple of its distance, from `least` up, at which all of a row fits round the user, at
    /// the sizes it is drawn wherever they face.
    func leastMultiplier(_ circle: RowCircle, from least: Float = 1) -> Float {
        let eye = SIMD3<Float>(0, -rowLevel, 0)
        return circle.leastMultiplier(from: least, nearest: Self.headClearance) { direction in
            circle.windows.map { edgeScaling.scale(ofWindowAt: $0.offset, from: eye, facing: direction - eye) }
        }
    }

    /// The rows `windows` stand in. A row that would be too full to fit round the user stands farther out
    /// than its windows' own places, just until it fits. Past where nothing can come nearer, everything
    /// gives a little with the pull.
    func standingRows(_ windows: [SpatialChatWindow]) -> [StandingRow] {
        let give = exp(pullGive)
        return circles(windows).map { circle in
            StandingRow(circle: circle, multiplier: max(leastMultiplier(circle) / give, 1), nearest: Self.headClearance / give)
        }
    }

    /// The rows the resting windows stand in, with room in one of them for the window in the hand while it
    /// is held still there.
    func standingRows() -> [StandingRow] {
        let resting = windows.filter { $0.activity == .resting }, rows = standingRows(resting)
        return openSpace.flatMap { self.rows(rows, of: resting, making: $0) }?.rows ?? rows
    }

    // MARK: - Room for a Window Held Still

    /// Room in a row for the window a hand holds still over it.
    struct OpenSpace: Equatable, Sendable {
        let agentID: String
        /// Where the window was when the room opened, which is where it goes if it is let go there.
        let place: SIMD3<Float>
        /// Where the hand was then, in the room.
        let hand: SIMD3<Float>
    }

    /// How far, in meters, the hand can stray and still hold a window still, or leave the room it opened.
    nonisolated static let holdStillDistance: Float = 0.1

    /// Where the hand that moves a window is in the room, and the window.
    private var movingHand: (agentID: String, hand: SIMD3<Float>)? {
        for window in windows {
            if window.activity == .dragging {
                return (window.agentID, handHold?.agentID == window.agentID ? handHold!.hand : turntableOrigin + window.localPosition)
            }
            if let carry = window.activity.carry, carry.phase == .carrying, carry.morph.isSettled { return (window.agentID, carry.hand) }
        }
        return nil
    }

    /// Opens room for a window once the hand has held it still long enough, and closes it as the hand
    /// goes on, or two fists take the turntable.
    func stepHold(deltaTime: Float) {
        if let openSpace, window(for: openSpace.agentID)?.activity.carry?.phase == .placing { return }
        guard !isTurntableGrabbed, let (agentID, hand) = movingHand else {
            (holdStill, openSpace) = (nil, nil)
            return
        }
        guard let still = holdStill, still.agentID == agentID, simd_distance(still.hand, hand) <= Self.holdStillDistance else {
            (holdStill, openSpace) = ((agentID, hand, 0), nil)
            return
        }
        guard openSpace == nil, let window = window(for: agentID) else { return }
        holdStill?.time += deltaTime
        guard still.time + deltaTime >= holdTime else { return }
        holdStill?.hand = hand
        openSpace = OpenSpace(agentID: agentID, place: window.localPosition, hand: hand)
    }

    /// `rows` of the `resting` windows with `space` made in the row its window would be in: the windows
    /// beside it go aside as for any neighbour, with Tile Row's room between while there is enough. If the
    /// row is too full for one more, everything stands farther out until it fits, by `scale`. Nil if it
    /// would be in a row of its own.
    private func rows(_ rows: [StandingRow], of resting: [SpatialChatWindow], making space: OpenSpace) -> (rows: [StandingRow], scale: Float)? {
        guard var held = window(for: space.agentID) else { return nil }
        held.localPosition = space.place
        let shown = spread(rows), places = resting.map { shown[$0.agentID] ?? $0 }
        guard let joined = Self.rows(of: places + [held], around: layoutEye).first(where: { $0.agentIDs.contains(held.agentID) }),
              joined.agentIDs.count > 1 else { return nil }
        let others = circle(resting.filter { joined.agentIDs.contains($0.agentID) })
        var item = circle([held]).windows[0]
        item.pinned = Self.horizontalAzimuth(of: item.offset)
        item.offset = own(item.offset, among: others, shown: shown)
        item.isFixed = true
        var circle = RowCircle(others.windows + [item]) { $0.contains(held.agentID) ? nil : overlaps[$0] }

        let before = max(leastMultiplier(others), 1), full = leastMultiplier(circle, from: before), scale = full / before
        let least = max(full, scale)
        let reaches = circle.reaches(times: least, nearest: Self.headClearance, scales: circle.windows.map { edgeScale($0.agentID) })
        circle.pinnedGap = min(max(RowCircle.gap + (2 * .pi - circle.needed(reaches)) / 2, RowCircle.gap), Double(Self.tileRowGap))
        let apart = resting.filter { !joined.agentIDs.contains($0.agentID) }
        return (circles(apart).map {
            StandingRow(circle: $0, multiplier: max(leastMultiplier($0), scale), nearest: Self.headClearance)
        } + [StandingRow(circle: circle, multiplier: least, nearest: Self.headClearance)], scale)
    }

    /// Puts the window let go in the room that opened for it, if the hand has not left that. The windows
    /// that went aside for it, and the turntable if it went out, stay as they stand: those are their own
    /// places now. Returns whether it did.
    func takeOpenSpace(_ agentID: String) -> Bool {
        guard let space = openSpace, space.agentID == agentID else { return false }
        openSpace = nil
        // Where it was let go, which may be after the last frame.
        if let hand = window(for: agentID)?.activity.carry?.hand ?? movingHand?.hand,
           simd_distance(hand, space.hand) > Self.holdStillDistance { return false }
        let resting = windows.filter { $0.activity == .resting && $0.agentID != agentID }, without = standingRows(resting)
        guard let (rows, scale) = rows(without, of: resting, making: space),
              let row = rows.first(where: { $0.circle.windows.contains { $0.agentID == agentID } }), let index = index(of: agentID) else { return false }
        let before = spread(without), after = spread(rows), middle = levelMiddle
        func azimuth(_ position: SIMD3<Float>) -> Float { Self.horizontalAzimuth(of: position - middle) }
        for other in resting {
            guard let index = self.index(of: other.agentID), let was = before[other.agentID], let now = after[other.agentID] else { continue }
            var offset = (other.localPosition - middle) * scale
            let hasMoved = abs(Self.shortestAngleDelta(from: azimuth(was.localPosition), to: azimuth(now.localPosition))) > 1e-4
            if hasMoved {
                let turn = Self.shortestAngleDelta(from: azimuth(other.localPosition), to: azimuth(now.localPosition))
                offset = simd_quatf(angle: -turn, axis: SIMD3(0, 1, 0)).act(offset)
            }
            guard hasMoved || scale != 1 else { continue }
            windows[index].hasCustomPlacement = true
            setPlace(index, to: middle + offset)
        }
        let others = circle(row.circle.windows.compactMap { $0.agentID == agentID ? nil : window(for: $0.agentID) })
        windows[index].hasCustomPlacement = true
        setPlace(index, to: middle + own(space.place - middle, among: others, shown: after) * scale / row.multiplier)
        overlaps = overlaps.filter { !$0.key.contains(agentID) }
        (placesJump, layoutChangedByModel) = (true, true)
        rebaseGrab(windows.map(\.agentID))
        return true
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

    /// The least multiple of every window's distance at which any row could still come nearer: at one, the
    /// turntable is pulled in as far as it goes. A row comes no nearer once it is full round the user, or
    /// its farthest window is as near the head as windows go.
    func nearestPull() -> Float {
        circles(windows.filter { $0.activity == .resting }).map { circle in
            let farthest = circle.windows.map { simd_length($0.offset) }.max() ?? 0
            return max(leastMultiplier(circle, from: 0), Self.headClearance / max(farthest, 1e-3))
        }.min() ?? 0
    }

    /// Where each window of `rows` stands, with room for the ones beside it: in its own place, or as far
    /// round as it must go, at the sizes the windows are drawn.
    func spread(_ rows: [StandingRow]) -> [String: SpatialChatWindow] {
        let eye = localEyePoint(from: latestHeadTransform)
        var places: [String: SpatialChatWindow] = [:]
        for row in rows {
            let reaches = row.circle.reaches(times: row.multiplier, nearest: row.nearest, scales: row.circle.windows.map { edgeScale($0.agentID) })
            for (item, moved) in zip(row.circle.windows, row.circle.spread(reaches)) where item.pinned == nil {
                guard var window = window(for: item.agentID) else { continue }
                let place = row.place(of: item)
                if place != item.offset || abs(moved) > 1e-6 {
                    window.localPosition = levelMiddle + simd_quatf(angle: -Float(moved), axis: SIMD3(0, 1, 0)).act(place)
                    Self.aim(&window, at: eye)
                }
                places[item.agentID] = window
            }
        }
        return places
    }

    /// Which way round the turntable's middle `target` stands once its row has turned for the head to face
    /// it: the windows beside it are then drawn as large as they are there.
    func azimuthOnceFaced(_ target: SpatialChatWindow) -> Float {
        guard let row = standingRows().first(where: { $0.circle.windows.contains { $0.agentID == target.agentID } }),
              let index = row.circle.windows.firstIndex(where: { $0.agentID == target.agentID }) else {
            return Self.horizontalAzimuth(of: target.localPosition - levelMiddle)
        }
        let own = Self.horizontalAzimuth(of: row.circle.windows[index].offset)
        var azimuth = own
        for _ in 0..<20 {
            let facing = Self.arcPosition(azimuth: azimuth, radius: 1, height: 0)
            let scales = row.circle.windows.map { edgeScaling.scale(ofWindowAt: $0.offset * SIMD3(1, 0, 1), from: .zero, facing: facing) }
            let next = own + Float(row.circle.spread(row.circle.reaches(times: row.multiplier, nearest: row.nearest, scales: scales))[index])
            if abs(next - azimuth) < 1e-5 { return next }
            azimuth = (azimuth + next) / 2
        }
        return azimuth
    }

    /// Takes in the windows put down since the last frame, where they are: each keeps to the row and the
    /// two windows it was put between. What one overlaps of another there, the user made so, and the two
    /// stay like that: room is made only for what pulling in or growing adds.
    func settlePutDown() {
        let resting = windows.filter { $0.activity == .resting && !newlyOpenedAgentIDs.contains($0.agentID) }
        let put = putDown.intersection(resting.map(\.agentID))
        putDown = []
        guard !put.isEmpty else { return }
        overlaps = overlaps.filter { pair, _ in !put.contains(pair.first) && !put.contains(pair.second) }
        let shown = spread(standingRows(resting.filter { !put.contains($0.agentID) }))
        if !isTurntableGrabbed, !isAnimatingFocus { layoutEye = localEyePoint(from: latestHeadTransform) }
        placesJump = true

        let places = resting.map { shown[$0.agentID] ?? $0 }
        for row in Self.rows(of: places, around: layoutEye) where !row.agentIDs.isDisjoint(with: put) {
            let standing = places.filter { row.agentIDs.contains($0.agentID) }
            recordOverlaps(of: put, among: standing)
            let others = circle(resting.filter { row.agentIDs.contains($0.agentID) && !put.contains($0.agentID) })
            let own = circle(standing.filter { put.contains($0.agentID) }).windows.map { window in
                var window = window
                window.offset = self.own(window.offset, among: others, shown: shown)
                window.isFixed = true
                return window
            }
            let multiplier = leastMultiplier(RowCircle(others.windows + own) { overlaps[$0] })
            for window in own {
                guard let index = index(of: window.agentID) else { continue }
                let place = levelMiddle + window.offset / multiplier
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
        let row = circle(standing), full = [Float](repeating: 1, count: row.windows.count)
        let now = row.reaches(times: 1, nearest: 0, scales: row.windows.map { edgeScale($0.agentID) })
        let own = row.reaches(times: 1, nearest: 0, scales: full)
        func record(all: Bool) {
            for i in row.windows.indices {
                for j in row.windows.indices where j > i {
                    let pair = WindowPair(row.windows[i].agentID, row.windows[j].agentID)
                    guard put.contains(pair.first) || put.contains(pair.second) else { continue }
                    let apart = Double(abs(Self.shortestAngleDelta(
                        from: Self.horizontalAzimuth(of: row.windows[i].offset), to: Self.horizontalAzimuth(of: row.windows[j].offset)
                    )))
                    let isOver = now[i] + now[j] > apart + RowCircle.gap / 2
                    let over = (all || isOver ? own[i] + own[j] : now[i] + now[j]) + RowCircle.gap - apart
                    overlaps[pair] = over > 1e-4 ? Float(over) : nil
                }
            }
        }
        record(all: false)
        // As full as that, they would have to move out as they grow: they stay where they were put.
        if leastMultiplier(circle(standing)) > 1 { record(all: true) }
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
            putDown.remove(window.agentID)
            for (other, overlap) in others where saved[other] != nil { overlaps[WindowPair(window.agentID, other)] = overlap }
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
    func updateTemporaryPlaces(rows: [StandingRow]) {
        let eye = localEyePoint(from: latestHeadTransform)
        let inRow = spread(rows), last = temporaryPlaces
        let byID = Dictionary(uniqueKeysWithValues: windows.map { window in
            var shown = inRow[window.agentID] ?? window
            let scale = CGFloat(window.activity == .resting ? edgeScale(window.agentID) : drawnScale(window.agentID))
            shown.size = CGSize(width: window.size.width * scale, height: window.size.height * scale)
            return (window.agentID, shown)
        })
        updatePeekOrder(byID, eye: eye)
        let held = windows.filter { $0.activity != .resting }.map { window in
            WindowQuad(position: window.localPosition, orientation: drawnOrientation(window), size: byID[window.agentID]!.size)
        }
        let places = byID.mapValues { window in
            PeekScene.Place(
                position: window.localPosition, isHeld: window.activity != .resting,
                size: SIMD2(Float(window.size.width), Float(window.size.height)) / WindowOcclusion.pointsPerMeter
            )
        }
        let resting = peekOrder.compactMap { byID[$0] }
        let homes = resting.map(Self.quad(of:))

        var placed: [WindowQuad] = []
        var found: [String: TemporaryPlace] = [:]
        for (index, window) in resting.enumerated() {
            let agentID = window.agentID
            let now = PeekScene(
                eye: eye, places: places, held: held, before: placed, after: Array(homes[(index + 1)...]), window: window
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
            var place = TemporaryPlace(inRow: window.localPosition, position: window.localPosition)
            if !isHome, let peek = smallestPeek(in: now) {
                peekMemory[agentID] = peek
                place.peek = peek
                place.position = Self.aside(window, peek.way, by: peek.angle, around: eye).localPosition
            }
            placed.append(place.peek.map(now.quad(at:)) ?? homes[index])
            found[agentID] = place
        }
        temporaryPlaces = found
        carryDrawn(with: rows, from: last)
        // A window back home and no longer in the way may choose its way afresh next time.
        for agentID in peekMemory.keys where found[agentID]?.peek == nil {
            let window = byID[agentID]
            if window == nil || window?.activity != .resting || drawn[agentID]?.isPoseAtRest != false {
                peekMemory[agentID] = nil
            }
        }
    }

    /// Takes each window's drawn place along as its place in its row moves: the turntable, the growing
    /// windows beside it and a pull already move smoothly. Only a place that is suddenly elsewhere is left
    /// for the window's own spring to bring it to.
    private func carryDrawn(with rows: [StandingRow], from last: [String: TemporaryPlace]) {
        let order = Set(rows.map { row -> [String] in
            // In order round the user, from the same window wherever the row has turned to.
            let agentIDs = row.circle.windows.map(\.agentID), first = agentIDs.indices.min { agentIDs[$0] < agentIDs[$1] } ?? 0
            return Array(agentIDs[first...] + agentIDs[..<first])
        })
        defer { (rowOrder, placesJump, isArriving) = (order, false, false) }
        let middle = levelMiddle
        for (agentID, place) in temporaryPlaces {
            guard var state = drawn[agentID] else { continue }
            if isArriving, var window = window(for: agentID) {
                window.localPosition = place.position
                Self.aim(&window, at: localEyePoint(from: latestHeadTransform))
                state.snapPose(to: window)
            } else if !placesJump, order == rowOrder, let was = last[agentID]?.inRow, was != place.inRow {
                let round = Self.shortestAngleDelta(
                    from: Self.horizontalAzimuth(of: was - middle), to: Self.horizontalAzimuth(of: place.inRow - middle)
                )
                let turn = simd_quatf(angle: -round, axis: SIMD3(0, 1, 0))
                state.position = place.inRow + turn.act(state.position - was)
                state.velocity = turn.act(state.velocity)
                state.angles.x -= round
            }
            drawn[agentID] = state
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
        if let kept, now.allowsStaying(at: kept) {
            guard canMove(to: kept, in: now) else { return kept }
            return WindowPeek(way: kept.way, angle: WindowOcclusion.lowestAngle(below: kept.angle) {
                canMove(to: WindowPeek(way: kept.way, angle: $0), in: now)
            })
        }

        let home = now.quad(at: WindowPeek(way: .right, angle: 0))
        let inTheWay = (now.held + now.before).first { Self.overlap(home, $0, from: now.eye) }?.center ?? home.center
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
        return smallest { canMove(to: $0, in: now) } ?? smallest(now.allowsStaying(at:))
    }

    // MARK: - Room for a New Window

    /// Makes room for each window opened since the last frame: every resting window it overlaps,
    /// seen from the eye at the sizes they are drawn, turns aside around the eye toward its own side
    /// just until it is clear, pushing on any neighbour it then overlaps; windows not in the way stay
    /// put. If the two sides meet behind the user, the turntable grows: every resting window but the new
    /// one, which stays where it opened, moves out from the eye in proportion, just enough for the sweep
    /// to fit. These are real moves: homes change and are saved.
    /// Anything still on its way somewhere is taken to be there already, and springs on there.
    func makeRoomForOpenedWindows() {
        guard !newlyOpenedAgentIDs.isEmpty else { return }
        let opened = newlyOpenedAgentIDs
        newlyOpenedAgentIDs = []
        finishMoves(staying: opened)
        let eye = localEyePoint(from: latestHeadTransform)
        for agentID in windows.map(\.agentID) where opened.contains(agentID) {
            makeRoom(for: agentID, eye: eye)
            settlePutDown()
        }
        layoutChangedByModel = true
    }

    private func makeRoom(for agentID: String, eye: SIMD3<Float>) {
        guard var opened = window(for: agentID), opened.activity == .resting else { return }
        putDown.insert(agentID)
        /// `window` as large as it is drawn.
        func seen(_ window: SpatialChatWindow) -> SpatialChatWindow {
            var seen = window
            let scale = CGFloat(edgeScale(window.agentID))
            seen.size = CGSize(width: window.size.width * scale, height: window.size.height * scale)
            return seen
        }
        opened = seen(opened)
        // The others where they stand, which is not in their own places while the turntable is pulled in.
        let others = spread(standingRows(windows.filter { $0.activity == .resting && $0.agentID != agentID })).values.map(seen)
        guard others.contains(where: { Self.overlap(Self.quad(of: $0), Self.quad(of: opened), from: eye) }) else { return }
        func sweep(_ scale: Float) -> [String: WindowPeek]? {
            Self.sweep(around: opened, others.map { Self.scaled($0, by: scale, about: eye) }, eye: eye)
        }

        var scale: Float = 1
        var turns = sweep(scale)
        if turns == nil {
            // No room around the user: find the least outward push that leaves room.
            var low: Float = 1
            var high: Float = 2
            while sweep(high) == nil {
                low = high
                high *= 2
                // Tiny by now and still in the way: leave the windows where they are, to peek.
                guard high < 1024 else { return }
            }
            for _ in 0..<24 {
                let middle = (low + high) / 2
                if sweep(middle) == nil { low = middle } else { high = middle }
            }
            scale = high
            turns = sweep(scale)
        }
        guard let turns else { return }
        for other in others where turns[other.agentID] != nil || scale != 1 {
            guard let index = index(of: other.agentID) else { continue }
            var moved = Self.scaled(other, by: scale, about: eye)
            if let turn = turns[other.agentID] { moved = Self.aside(moved, turn.way, by: turn.angle, around: eye) }
            windows[index].localPosition = moved.localPosition
            windows[index].localYaw = moved.localYaw
            windows[index].localPitch = moved.localPitch
            windows[index].hasCustomPlacement = true
            savedCustomPlacements[other.agentID] = moved.localPosition
            putDown.insert(other.agentID)
        }
        rebaseGrab(windows.map(\.agentID))
    }

    /// A window moved out from (or in toward) the eye in proportion, still facing the same way.
    nonisolated static func scaled(_ window: SpatialChatWindow, by scale: Float, about eye: SIMD3<Float>) -> SpatialChatWindow {
        guard scale != 1 else { return window }
        var scaled = window
        scaled.localPosition = eye + (window.localPosition - eye) * scale
        return scaled
    }

    /// The turns that clear the opened window of `others`, sweeping outward on each side. Only a window
    /// the opened one, or one already pushed, overlaps is moved; windows that overlapped each other
    /// before are left to it. Nil if the two sides meet behind the user.
    private static func sweep(
        around opened: SpatialChatWindow, _ others: [SpatialChatWindow], eye: SIMD3<Float>
    ) -> [String: WindowPeek]? {
        let openedQuad = Self.quad(of: opened)
        // How far round to the right of the opened window, as the eye sees it, each window is.
        let ahead = simd_normalize(opened.localPosition - eye), right = Self.direction(.right, of: opened)
        let others = others.map {
            (window: $0, aside: atan2(simd_dot($0.localPosition - eye, right), simd_dot($0.localPosition - eye, ahead)))
        }
        func overlapsAny(_ quad: WindowQuad, _ quads: [WindowQuad]) -> Bool {
            quads.contains { Self.overlap(quad, $0, from: eye) }
        }
        var turns: [String: WindowPeek] = [:]
        var sides: [(all: [WindowQuad], pushed: [WindowQuad])] = []
        for side: Float in [1, -1] {
            let list = others.filter { side > 0 ? $0.aside >= 0 : $0.aside < 0 }
                .sorted { (abs($0.aside), $0.window.agentID) < (abs($1.aside), $1.window.agentID) }
            var settled = [openedQuad]
            var pushed: [WindowQuad] = []
            for item in list {
                let quad = Self.quad(of: item.window)
                guard overlapsAny(quad, [openedQuad] + pushed) else {
                    settled.append(quad)
                    continue
                }
                // Its own way round that goes on to this side: near straight up, its right may be
                // the opened window's left.
                let onward = simd_cross(simd_cross(ahead, right), item.window.localPosition - eye)
                let way: AsideWay = simd_dot(Self.direction(.right, of: item.window), onward) * side >= 0 ? .right : .left
                func moved(by angle: Float) -> WindowQuad {
                    Self.quad(of: Self.aside(item.window, way, by: angle, around: eye))
                }
                guard let angle = WindowOcclusion.smallestAngle(upTo: .pi - abs(item.aside), {
                    !overlapsAny(moved(by: $0), settled)
                }) else { return nil }
                turns[item.window.agentID] = WindowPeek(way: way, angle: angle)
                settled.append(moved(by: angle))
                pushed.append(moved(by: angle))
            }
            sides.append((Array(settled.dropFirst()), pushed))
        }
        // A window pushed round into the other side: the two sides met.
        if sides[0].pushed.contains(where: { overlapsAny($0, sides[1].all) })
            || sides[1].pushed.contains(where: { overlapsAny($0, sides[0].all) }) { return nil }
        return turns
    }

    // MARK: - Rows

    /// How far apart in height the middles of two windows in one row may be, as a share of how far
    /// away the windows are: 0.4 m at the usual distance, a good half of a window's height. Windows
    /// farther apart than that are in different rows. A share, so that pushing everything out or
    /// pulling it in, which moves heights apart and together, leaves the rows as they are.
    nonisolated static let rowSpread: Float = 0.26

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
        let distances = windows.map { hypot($0.localPosition.x - eye.x, $0.localPosition.z - eye.z) }
        // Windows stacked edge to edge are always in different rows, however far away.
        let spread = min(rowSpread * median(distances), median(heights))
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
        // The best way to part the first `count` windows: how many groups, how loose they are, and
        // where the last one starts.
        var best: [(groups: Int, looseness: Float, start: Int)] = [(0, 0, 0)]
        for count in 1..<(sorted.count + 1) {
            var choice = (groups: Int.max, looseness: Float.infinity, start: count - 1)
            for start in (0..<count).reversed() where heights[count - 1] - heights[start] <= spread {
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
    func rows(around eye: SIMD3<Float>) -> [SpatialRow] {
        Self.rows(of: windows.filter { $0.activity == .resting }, around: eye)
    }

    /// The middle of the level rows rest at, around a user at `eye`. Pushing out and pulling in are
    /// about this point, so a row at the level stays at it.
    func levelPoint(around eye: SIMD3<Float>) -> SIMD3<Float> { eye + SIMD3(0, rowLevel, 0) }

    /// The current row: the one at the level, or nearest to it.
    func currentRow(eye: SIMD3<Float>) -> SpatialRow? {
        let level = levelPoint(around: eye).y
        return rows(around: eye).min { abs($0.height - level) < abs($1.height - level) }
    }

    /// The row the user looks at, as near as the head can tell, since visionOS gives apps no eye
    /// direction: the one that looks nearest in height to where the head points, whichever way round it
    /// points. This is the row two fists turn.
    func rowLookedAt(from headTransform: simd_float4x4) -> SpatialRow? {
        let eye = localEyePoint(from: headTransform), ahead = -headTransform.columns.2
        let tilt = atan2(ahead.y, hypot(ahead.x, ahead.z))
        func off(_ row: SpatialRow) -> Float {
            let distances = windows.filter { row.agentIDs.contains($0.agentID) }
                .map { hypot($0.localPosition.x - eye.x, $0.localPosition.z - eye.z) }
            return abs(atan2(row.height - eye.y, Self.median(distances)) - tilt)
        }
        return rows(around: eye).min { off($0) < off($1) }
    }

    // MARK: - Tile Row

    /// The room between neighbors in the row, seen from the eye.
    nonisolated static let tileRowGap: Float = 5 * .pi / 180
    /// The least it shrinks to: the resize corners of both neighbors still fit between them.
    nonisolated static let tileRowSmallestGap: Float = 2.5 * .pi / 180
    /// How far to either side of straight ahead a window of the row can reach and still be in front.
    nonisolated static let tileRowFront: Float = 45 * .pi / 180

    /// The room between neighbors in a row centered ahead, whose windows reach `reaches` to either side of
    /// their own middle: the most, up to `tileRowGap` and what the full circle has, that keeps as many of them
    /// in front as `tileRowSmallestGap` to `tileRowGap` can.
    nonisolated static func tileRowGap(between reaches: [Float]) -> Float {
        let width = 2 * reaches.reduce(0, +), count = Float(reaches.count)
        let widest = min(tileRowGap, max((2 * .pi - width) / count, tileRowSmallestGap))
        // Each window's edges without gaps, and how many gaps there are between its middle and the row's.
        var edge = -width / 2
        let windows = reaches.enumerated().map { index, reach in
            defer { edge += 2 * reach }
            return (left: edge, right: edge + 2 * reach, gaps: Float(index) - (count - 1) / 2)
        }
        // More come in front only at a gap that has one just reach the side of the front.
        let candidates = windows.filter { $0.gaps != 0 }.flatMap { [(-tileRowFront - $0.left) / $0.gaps, (tileRowFront - $0.right) / $0.gaps] }
        let inFront = { (gap: Float) in
            windows.count { $0.left + $0.gaps * gap > -tileRowFront - 1e-4 && $0.right + $0.gaps * gap < tileRowFront + 1e-4 }
        }
        return ([widest] + candidates.filter { $0 >= tileRowSmallestGap && $0 < widest })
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
    func tileRow(headTransform: simd_float4x4) {
        finishMoves()
        latestHeadTransform = headTransform
        settlePutDown()
        let eye = localEyePoint(from: headTransform), ahead = Self.headForwardAzimuth(from: headTransform)
        guard let current = currentRow(eye: eye) else { return }
        stopTurning(current.agentIDs)

        // From where they stand, which is not in their own places while the turntable is pulled in.
        let shown = spread(standingRows())
        let row = windows.indices.filter { current.agentIDs.contains(windows[$0].agentID) }.map { index in
            let offset = (shown[windows[index].agentID] ?? windows[index]).localPosition - eye
            return (index: index, aside: Self.shortestAngleDelta(from: ahead, to: Self.horizontalAzimuth(of: offset)),
                    distance: hypot(offset.x, offset.z))
        }.sorted { ($0.aside, $0.index) < ($1.aside, $1.index) }

        let height = SpatialRow(row.map { shown[windows[$0.index].agentID] ?? windows[$0.index] }).height, rise = height - eye.y
        let halves = row.map { SIMD2(Float(windows[$0.index].size.width), Float(windows[$0.index].size.height)) / WindowOcclusion.pointsPerMeter / 2 }
        func place(_ aside: Float, at distance: Float) -> SIMD3<Float> { Self.arcPosition(azimuth: ahead + aside, radius: distance, height: rise) }
        /// How far round to the right of ahead each window's middle is in a row `distance` away over the
        /// floor, and how much of the circle they need: a window's size goes by its place, and the places by
        /// the sizes, so from full sizes on until they agree.
        func tiled(at distance: Float) -> (asides: [Float], needed: Float) {
            var asides: [Float] = [], needed: Float = 0, scales = [Float](repeating: 1, count: row.count)
            for _ in 0..<60 {
                let reaches = zip(halves, scales).map { RowCircle.reach($0 * $1, distance: distance, rise: rise) }
                let gap = Self.tileRowGap(between: reaches)
                var edge = -reaches.reduce(0, +) - gap * Float(row.count - 1) / 2
                asides = reaches.map { reach in
                    defer { edge += 2 * reach + gap }
                    return edge + reach
                }
                needed = reaches.reduce(0) { $0 + 2 * $1 + Self.tileRowSmallestGap }
                let next = asides.map {
                    edgeScaling.scale(ofWindowAt: place(min(max($0, -.pi), .pi), at: distance), from: .zero, facing: place(0, at: distance))
                }
                let change = zip(next, scales).map { abs($0 - $1) }.max() ?? 0
                scales = zip(scales, next).map { ($0 + $1) / 2 }
                if change < 1e-5 { break }
            }
            return (asides, needed)
        }
        var distance = Self.median(row.map(\.distance))
        if tiled(at: distance).needed > 2 * .pi {
            var near = distance, far = max(2 * distance, Self.defaultArcRadius)
            while tiled(at: far).needed > 2 * .pi, far < 1024 { (near, far) = (far, 2 * far) }
            for _ in 0..<24 {
                let middle = (near + far) / 2
                if tiled(at: middle).needed > 2 * .pi { near = middle } else { far = middle }
            }
            distance = far
        }

        if !isTurntableGrabbed { layoutEye = eye }
        // Next to each other, none is over another any more.
        overlaps = overlaps.filter { !current.agentIDs.contains($0.key.first) || !current.agentIDs.contains($0.key.second) }
        for _ in 0..<12 {
            for (item, aside) in zip(row, tiled(at: distance).asides) {
                windows[item.index].localPosition = eye + place(aside, at: distance)
            }
            // Far enough that they also fit as they grow and shrink with the head turned elsewhere.
            let more = leastMultiplier(circle(row.map { windows[$0.index] }))
            if more < 1.0001 { break }
            distance *= more
        }
        for item in row {
            Self.aim(&windows[item.index], at: eye)
            windows[item.index].hasCustomPlacement = true
            savedCustomPlacements[windows[item.index].agentID] = windows[item.index].localPosition
        }
        placesJump = true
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
        /// The corner it resizes the window by, and the size that had, in points.
        var resizing: Resizing?

        struct Resizing: Equatable, Sendable {
            let corner: ChatResizeCorner
            let startSize: CGSize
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
        guard beginResize(agentID: agentID), let window = window(for: agentID) else { return false }
        hold(agentID, at: hand, resizing: .init(corner: corner, startSize: window.size))
        return true
    }

    private func hold(_ agentID: String, at hand: SIMD3<Float>, resizing: HandHold.Resizing? = nil) {
        guard let window = window(for: agentID) else { return }
        handHold = HandHold(
            agentID: agentID, spot: spot(of: window, at: hand), hand: turntableOrigin + hand, resizing: resizing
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
        let middle = Self.middle(
            holding: held.spot * drawnScale(held.agentID), at: held.hand - turntableOrigin, facing: localEyePoint(from: latestHeadTransform)
        )
        moveWindow(agentID: held.agentID, toLocalPosition: middle, headTransform: latestHeadTransform)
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

    /// The real size, in points, of the window the hand resizes: as large as it must be, about its
    /// middle, for the corner to be under the hand at the size it is drawn now.
    var sizeInHand: (agentID: String, size: CGSize)? {
        guard let held = handHold, let resizing = held.resizing, let window = window(for: held.agentID),
              window.activity == .resizing else { return nil }
        let moved = (spot(of: window, at: held.hand - turntableOrigin) - held.spot) * WindowOcclusion.pointsPerMeter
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
        var next: [String: DrawnWindow] = [:]
        for window in windows {
            var state = drawn[window.agentID] ?? DrawnWindow(window)
            if window.activity != .resting {
                state.snapPose(to: window)
            } else {
                let eye = localEyePoint(from: latestHeadTransform)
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
                LayoutSpring.step(&state.position, &state.velocity, toward: target.localPosition, omega: omega, deltaTime: deltaTime)
                LayoutSpring.step(&state.angles, &state.angularVelocity, toward: targetAngles, omega: omega, deltaTime: deltaTime)
                if simd_distance(state.position, target.localPosition) < 1e-5, simd_length(state.velocity) < 1e-4,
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
        drawn[agentID] = state
    }
}
