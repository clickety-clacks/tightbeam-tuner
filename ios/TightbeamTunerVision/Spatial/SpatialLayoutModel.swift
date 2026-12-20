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
    /// flag as it is carried, and smaller the further it is from the head's direction.
    func drawnScale(_ agentID: String) -> Float { scale(of: agentID, atEdge: edgeScale(agentID)) }

    /// How big the window is drawn where it would be `edge` times its size away from the head's
    /// direction. One coming out of its flag is as large as that at first, wherever it is.
    private func scale(of agentID: String, atEdge edge: Float) -> Float {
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
        return window(for: agentID).map { edgeScale(at: drawnWindow($0).localPosition) } ?? 1
    }

    /// The same for a window that rests with its middle at `position`.
    func edgeScale(at position: SIMD3<Float>) -> Float {
        edgeScaling.scale(ofWindowAt: position, from: localEyePoint(from: latestHeadTransform), head: latestHeadTransform)
    }

    /// Moves every window's scale a frame along its spring toward what it is from where the head is now
    /// and where the window is drawn, or held.
    func stepEdgeScales(deltaTime: Float) {
        for window in windows {
            var state = drawn[window.agentID] ?? DrawnWindow(window)
            let target = edgeScale(at: drawnWindow(window).localPosition)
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

    // MARK: - Peek

    /// Works out this frame's peeks, in true 3D from the eye, by one rule: what a resting window
    /// must satisfy where it is drawn, and the smallest move around the eye that satisfies it. Every
    /// window counts at its full size, so that none slides about as the head turns (`EdgeScaling`).
    ///
    /// It must:
    /// 1. hide nothing of a window held by hand, which never moves for another;
    /// 2. be in sight: not all but hidden behind the windows before it, all together;
    /// 3. not leave another resting window all but hidden that its own place does not.
    ///
    /// Windows are placed nearest the eye first, after the held ones, so a window moves for those
    /// in front of it. One whose own place (home) satisfies all three is drawn there.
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
    func updatePeeks(eye: SIMD3<Float>) {
        let byID = Dictionary(uniqueKeysWithValues: windows.map { ($0.agentID, $0) })
        updatePeekOrder(byID, eye: eye)
        let held = windows.filter { $0.activity != .resting }.map(heldQuad)
        let places = byID.mapValues { window in
            PeekScene.Place(
                position: window.localPosition, isHeld: window.activity != .resting,
                size: SIMD2(Float(window.size.width), Float(window.size.height)) / WindowOcclusion.pointsPerMeter
            )
        }
        let resting = peekOrder.compactMap { byID[$0] }
        let homes = resting.map(Self.quad(of:))

        var placed: [WindowQuad] = []
        var found: [String: WindowPeek] = [:]
        for (index, window) in resting.enumerated() {
            let agentID = window.agentID
            let now = PeekScene(
                eye: eye, places: places, held: held, before: placed, after: Array(homes[(index + 1)...]), window: window
            )
            peekScenes[agentID]?.removeAll { !$0.isAbout(now) }
            let home = WindowPeek(way: .right, angle: 0), last = peeks[agentID]
            let lastHolds = now.allowsStaying(at: last ?? home)
            if !lastHolds { peekScenes[agentID, default: []].append(now) }
            let isHome: Bool
            if last == nil {
                isHome = lastHolds
            } else if peekScenes[agentID, default: []].isEmpty {
                // What sent it away is gone: home is as good as it was before.
                isHome = now.allowsStaying(at: home)
            } else {
                isHome = canMove(to: home, in: now)
            }
            var quad = homes[index]
            if !isHome, let peek = smallestPeek(in: now) {
                found[agentID] = peek
                peekMemory[agentID] = peek
                quad = now.quad(at: peek)
            }
            placed.append(quad)
        }
        peeks = found
        peekEye = eye
        // A window back home and no longer in the way may choose its way afresh next time.
        for agentID in peekMemory.keys where found[agentID] == nil {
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

    /// The panel of a window held by hand, at its full size: still growing, if it is coming out of
    /// its indicator.
    private func heldQuad(_ window: SpatialChatWindow) -> WindowQuad {
        let scale = CGFloat(scale(of: window.agentID, atEdge: 1))
        return WindowQuad(
            position: window.localPosition, orientation: drawnOrientation(window),
            size: CGSize(width: window.size.width * scale, height: window.size.height * scale)
        )
    }

    // MARK: - Room for a New Window

    /// Makes room for each window opened since the last frame: every resting window it overlaps,
    /// seen from the eye, turns aside around the eye toward its own side just until it is clear,
    /// pushing on any neighbour it then overlaps; windows not in the way stay put. If the two sides
    /// meet behind the user, the turntable grows: every resting window but the new one, which stays
    /// where it opened, moves out from the eye in proportion, just enough for the sweep to fit.
    /// These are real moves: homes change and are saved.
    /// Anything still on its way somewhere is taken to be there already, and springs on there.
    func makeRoomForOpenedWindows() {
        guard !newlyOpenedAgentIDs.isEmpty else { return }
        let opened = newlyOpenedAgentIDs
        newlyOpenedAgentIDs = []
        finishMoves(staying: opened)
        let eye = localEyePoint(from: latestHeadTransform)
        for agentID in windows.map(\.agentID) where opened.contains(agentID) {
            makeRoom(for: agentID, eye: eye)
        }
        layoutChangedByModel = true
    }

    private func makeRoom(for agentID: String, eye: SIMD3<Float>) {
        guard let opened = window(for: agentID), opened.activity == .resting else { return }
        let openedQuad = Self.quad(of: opened)
        let movable = windows.filter { $0.activity == .resting && $0.agentID != agentID }
        guard movable.contains(where: { Self.overlap(Self.quad(of: $0), openedQuad, from: eye) }) else { return }

        var scale: Float = 1
        var turns = sweep(around: agentID, eye: eye, scale: scale)
        if turns == nil {
            // No room around the user: find the least outward push that leaves room.
            var low: Float = 1
            var high: Float = 2
            while sweep(around: agentID, eye: eye, scale: high) == nil {
                low = high
                high *= 2
                // Tiny by now and still in the way: leave the windows where they are, to peek.
                guard high < 1024 else { return }
            }
            for _ in 0..<24 {
                let middle = (low + high) / 2
                if sweep(around: agentID, eye: eye, scale: middle) == nil { low = middle } else { high = middle }
            }
            scale = high
            turns = sweep(around: agentID, eye: eye, scale: scale)
        }
        guard let turns else { return }
        for index in windows.indices where windows[index].activity == .resting && windows[index].agentID != agentID {
            let id = windows[index].agentID
            guard turns[id] != nil || scale != 1 else { continue }
            var moved = Self.scaled(windows[index], by: scale, about: eye)
            if let turn = turns[id] { moved = Self.aside(moved, turn.way, by: turn.angle, around: eye) }
            windows[index].localPosition = moved.localPosition
            windows[index].localYaw = moved.localYaw
            windows[index].localPitch = moved.localPitch
            windows[index].hasCustomPlacement = true
            savedCustomPlacements[id] = moved.localPosition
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

    /// The turns that clear the opened window when the other resting windows are `scale` times as
    /// far away, sweeping outward on each side. Only a window the opened one, or one already
    /// pushed, overlaps is moved; windows that overlapped each other before are left to it. Nil if
    /// the two sides meet behind the user.
    private func sweep(around agentID: String, eye: SIMD3<Float>, scale: Float) -> [String: WindowPeek]? {
        guard let opened = window(for: agentID) else { return nil }
        let openedQuad = Self.quad(of: opened)
        // How far round to the right of the opened window, as the eye sees it, each window is.
        let ahead = simd_normalize(opened.localPosition - eye), right = Self.direction(.right, of: opened)
        let others = windows.filter { $0.activity == .resting && $0.agentID != agentID }.map {
            (window: Self.scaled($0, by: scale, about: eye),
             aside: atan2(simd_dot($0.localPosition - eye, right), simd_dot($0.localPosition - eye, ahead)))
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
    /// no room the row moves out just until it has. The row stays at its height, at the level or not, and its windows
    /// share that and the middle one of their distances. These are real moves: homes change and are
    /// saved, and the windows spring there. The gap between them shrinks first, if that keeps more of them
    /// in front or saves moving out (`tileRowGap(between:)`).
    func tileRow(headTransform: simd_float4x4) {
        finishMoves()
        let eye = localEyePoint(from: headTransform), ahead = Self.headForwardAzimuth(from: headTransform)
        guard let current = currentRow(eye: eye) else { return }
        stopTurning(current.agentIDs)

        let row = windows.indices.filter { current.agentIDs.contains(windows[$0].agentID) }.map { index in
            let offset = windows[index].localPosition - eye
            return (index: index, aside: Self.shortestAngleDelta(from: ahead, to: Self.horizontalAzimuth(of: offset)),
                    distance: hypot(offset.x, offset.z))
        }.sorted { ($0.aside, $0.index) < ($1.aside, $1.index) }

        let rise = current.height - eye.y
        var distance = Self.median(row.map(\.distance))
        /// How far round to either side each window reaches at its widest, `distance` from the eye over
        /// the floor: at the corners that tilt toward the user.
        func reaches(at distance: Float) -> [Float] {
            row.map { item in
                let half = SIMD2(Float(windows[item.index].size.width), Float(windows[item.index].size.height))
                    / WindowOcclusion.pointsPerMeter / 2
                return atan2(half.x, distance - half.y * abs(sin(atan2(rise, distance))))
            }
        }
        func needed(at distance: Float) -> Float {
            reaches(at: distance).reduce(0) { $0 + 2 * $1 + Self.tileRowSmallestGap }
        }
        if needed(at: distance) > 2 * .pi {
            var near = distance, far = max(2 * distance, Self.defaultArcRadius)
            while needed(at: far) > 2 * .pi, far < 1024 { (near, far) = (far, 2 * far) }
            for _ in 0..<24 {
                let middle = (near + far) / 2
                if needed(at: middle) > 2 * .pi { near = middle } else { far = middle }
            }
            distance = far
        }

        let reaches = reaches(at: distance), gap = Self.tileRowGap(between: reaches)
        var edge = ahead - reaches.reduce(0, +) - gap * Float(row.count - 1) / 2
        for (item, reach) in zip(row, reaches) {
            let position = SIMD3(eye.x, 0, eye.z) + Self.arcPosition(azimuth: edge + reach, radius: distance, height: current.height)
            edge += 2 * reach + gap
            windows[item.index].localPosition = position
            Self.aim(&windows[item.index], at: eye)
            windows[item.index].hasCustomPlacement = true
            savedCustomPlacements[windows[item.index].agentID] = position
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
    /// has it if held, else its home or where it peeks. Scale and opacity spring to 1, which is a
    /// new window's pop-in.
    func stepWindowSprings(deltaTime: Float) {
        let omega = Self.windowSpringStiffness
        var next: [String: DrawnWindow] = [:]
        for window in windows {
            var state = drawn[window.agentID] ?? DrawnWindow(window)
            if window.activity != .resting {
                state.snapPose(to: window)
            } else {
                let place = peeks[window.agentID].map { Self.aside(window, $0.way, by: $0.angle, around: peekEye) } ?? window
                let target = Self.onTheWay(to: place, from: state.position, around: peekEye)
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
        peeks[agentID] = nil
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
