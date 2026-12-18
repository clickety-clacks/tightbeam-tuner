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
    /// flag as it is carried.
    func drawnScale(_ agentID: String) -> Float {
        if let window = window(for: agentID), let carry = window.activity.carry {
            return IndicatorWindowMorph.scale(
                carry.morph.progress, flagWidth: Float(carry.flagSize.width), windowWidth: Float(window.size.width)
            )
        }
        return max(drawn[agentID]?.appearance.x ?? 1, 0)
    }

    /// Which way the window is drawn facing, in turntable space. One coming out of its indicator
    /// turns from the way the indicator faces to its own.
    func drawnOrientation(_ window: SpatialChatWindow) -> simd_quatf {
        let own = Self.orientation(of: drawnWindow(window))
        guard let carry = window.activity.carry, let indicator = indicators.worldPose(of: window.agentID) else { return own }
        let turntable = simd_quatf(angle: turntableYaw, axis: SIMD3(0, 1, 0))
        return turntable.inverse * simd_slerp(indicator.orientation, turntable * own, carry.morph.progress)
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
    private nonisolated static func direction(_ way: AsideWay, of facing: SpatialChatWindow) -> SIMD3<Float> {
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
    /// must satisfy where it is drawn, and the smallest move around the eye that satisfies it.
    ///
    /// It must:
    /// 1. hide nothing of a window held by hand, which never moves for another;
    /// 2. be in sight: not all but hidden behind the windows before it, all together;
    /// 3. not leave another resting window all but hidden that its own place does not.
    ///
    /// Windows are placed nearest the eye first, after the held ones, so a window moves for those
    /// in front of it. One whose own place (home) satisfies all three is drawn there.
    ///
    /// A window stays where it is, at home or where it already peeks, while half a peek strip is in
    /// sight; less is all but hidden. It only moves to where a whole strip is, and where it clears a
    /// held window by half a strip's width. The slack between staying and moving is what a head
    /// that sways uses up, so it cannot make a window swing to and fro.
    func updatePeeks(eye: SIMD3<Float>) {
        let strip = WindowOcclusion.peekStripPoints / WindowOcclusion.pointsPerMeter
        let held = windows.filter { $0.activity != .resting }.map(heldQuad)
        // How far each window counts as being changes only once it has by half a strip, so two at one
        // distance keep their order.
        for window in windows {
            let distance = simd_distance(window.localPosition, eye)
            if abs(distance - (depths[window.agentID] ?? .infinity)) > strip / 2 { depths[window.agentID] = distance }
        }
        let resting = windows.filter { $0.activity == .resting }
            .map { (window: $0, home: Self.quad(of: $0), depth: depths[$0.agentID] ?? 0) }
            .sorted { ($0.depth, $0.window.agentID) < ($1.depth, $1.window.agentID) }

        var placed: [WindowQuad] = []
        var found: [String: WindowPeek] = [:]
        for (index, item) in resting.enumerated() {
            let before = held + placed
            let after = resting[(index + 1)...].map(\.home)
            /// How many peek strips of `quad` can be seen past `occluders`.
            func strips(_ quad: WindowQuad, past occluders: [WindowQuad]) -> Float {
                WindowOcclusion.visibleArea(of: quad, past: occluders, from: eye) / WindowOcclusion.peekArea(of: quad)
            }
            /// The rule, with `least` strips of every window in sight and `clearance` around a held one.
            func satisfies(_ quad: WindowQuad, least: Float, clearance: Float) -> Bool {
                func hides(_ window: WindowQuad, seenPast others: [WindowQuad], without: [WindowQuad]) -> Bool {
                    guard WindowOcclusion.covers(quad, window, from: eye) else { return false }
                    let left = strips(window, past: others + [quad])
                    return left < least && left < strips(window, past: others + without) - 1e-3
                }
                return !held.contains { WindowOcclusion.covers(quad, $0.grown(by: clearance), from: eye) }
                    && strips(quad, past: before) >= least
                    && !placed.indices.contains { other in
                        var others = before
                        let window = others.remove(at: held.count + other)
                        return hides(window, seenPast: others, without: [])
                    }
                    // One after this in order still makes its own move if this window's home hides it.
                    && !after.contains { hides($0, seenPast: before, without: [item.home]) }
            }
            func canStay(_ quad: WindowQuad) -> Bool { satisfies(quad, least: 0.5, clearance: 0) }
            func canMoveTo(_ quad: WindowQuad) -> Bool { satisfies(quad, least: 1, clearance: strip / 2) }

            let agentID = item.window.agentID
            var quad = item.home
            if !(peekMemory[agentID] == nil ? canStay(item.home) : canMoveTo(item.home)) {
                let inTheWay = before.first { Self.overlap(item.home, $0, from: eye) }?.center ?? item.home.center
                if let peek = smallestPeek(of: item.window, awayFrom: inTheWay, eye: eye, canStay: canStay, canMoveTo: canMoveTo) {
                    found[agentID] = peek
                    peekMemory[agentID] = peek
                    quad = Self.quad(of: Self.aside(item.window, peek.way, by: peek.angle, around: eye))
                }
            }
            placed.append(quad)
        }
        peeks = found
        peekEye = eye
        // A window back home and no longer in the way may choose its way afresh next time.
        for agentID in peekMemory.keys where found[agentID] == nil {
            let window = self.window(for: agentID)
            if window == nil || window?.activity != .resting || drawn[agentID]?.isPoseAtRest != false {
                peekMemory[agentID] = nil
            }
        }
    }

    /// The smallest move of `window` to where it can be, over every way round. An angle counts more
    /// across what it is getting out of the way of, and up or down, than toward the side the window
    /// is already on (`AsideWay`). Where it already peeks counts half of what moving there would,
    /// and it comes back from there only as far as it could move to.
    private func smallestPeek(
        of window: SpatialChatWindow, awayFrom other: SIMD3<Float>, eye: SIMD3<Float>,
        canStay: @escaping (WindowQuad) -> Bool, canMoveTo: @escaping (WindowQuad) -> Bool
    ) -> WindowPeek? {
        func at(_ way: AsideWay, _ holds: @escaping (WindowQuad) -> Bool) -> (Float) -> Bool {
            { holds(Self.quad(of: Self.aside(window, way, by: $0, around: eye))) }
        }
        func weight(_ way: AsideWay) -> Float {
            switch way {
            case .up, .down: return AsideWay.uprightWeight
            case .left, .right:
                let isOnRight = simd_dot(other - eye, Self.direction(.right, of: window)) <= 0
                return (way == .right) == isOnRight ? 1 : AsideWay.acrossWeight
            }
        }
        var best: WindowPeek?
        var bestCost = Float.infinity
        if let kept = peekMemory[window.agentID], at(kept.way, canStay)(kept.angle) {
            let moves = at(kept.way, canMoveTo)
            let angle = moves(kept.angle) ? WindowOcclusion.lowestAngle(below: kept.angle, moves) : kept.angle
            best = WindowPeek(way: kept.way, angle: angle)
            bestCost = angle * (kept.way == .up || kept.way == .down ? AsideWay.uprightWeight : 1) / 2
        }
        // Where there is no room for a whole strip, half of one is still in sight.
        for holds in [canMoveTo, canStay] {
            for way in AsideWay.allCases.sorted(by: { weight($0) < weight($1) }) {
                // No farther than would still be the smallest.
                let limit = min(bestCost / weight(way), .pi)
                if let angle = WindowOcclusion.smallestAngle(upTo: limit, at(way, holds)), angle * weight(way) < bestCost {
                    best = WindowPeek(way: way, angle: angle)
                    bestCost = angle * weight(way)
                }
            }
            if best != nil { break }
        }
        return best
    }

    /// The panel of a window held by hand, as it is drawn: still growing, if it is coming out of
    /// its indicator.
    private func heldQuad(_ window: SpatialChatWindow) -> WindowQuad {
        let scale = CGFloat(drawnScale(window.agentID))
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
    /// Measured from where the head will be once any swing to the front has ended.
    func makeRoomForOpenedWindows() {
        guard !newlyOpenedAgentIDs.isEmpty else { return }
        let opened = newlyOpenedAgentIDs
        newlyOpenedAgentIDs = []
        let frame = isAnimatingFocus ? Self.worldTransform(yaw: targetYaw, origin: targetOrigin) : turntableWorldTransform
        let eye = Self.localPoint(Self.eyePoint(from: latestHeadTransform), in: frame)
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

    // MARK: - Springs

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
                let target = peeks[window.agentID].map { Self.aside(window, $0.way, by: $0.angle, around: peekEye) } ?? window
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
