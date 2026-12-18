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

    func drawnScale(_ agentID: String) -> Float { max(drawn[agentID]?.appearance.x ?? 1, 0) }
    func isPoppingIn(_ agentID: String) -> Bool { drawn[agentID].map { $0.appearance != .one } ?? false }
    func drawnOpacity(_ agentID: String) -> Float { min(max(drawn[agentID]?.appearance.y ?? 1, 0), 1) }

    /// The window's panel as the eye sees it, in turntable space.
    nonisolated static func quad(of window: SpatialChatWindow) -> WindowQuad {
        WindowQuad(position: window.localPosition, orientation: orientation(of: window), size: window.size)
    }

    /// `window` turned `turn` radians to the right around the vertical line through `eye`, still
    /// facing the way it faced relative to the eye.
    nonisolated static func turned(_ window: SpatialChatWindow, by turn: Float, around eye: SIMD3<Float>) -> SpatialChatWindow {
        guard turn != 0 else { return window }
        var turned = window
        let rotation = simd_quatf(angle: -turn, axis: SIMD3(0, 1, 0))
        let offset = window.localPosition - eye
        turned.localPosition = eye + rotation.act(SIMD3(offset.x, 0, offset.z)) + SIMD3(0, offset.y, 0)
        turned.localYaw = window.localYaw - turn
        return turned
    }

    /// Which way round the eye `point` is from `reference`, in radians to the right.
    nonisolated static func relativeAzimuth(of point: SIMD3<Float>, from reference: SIMD3<Float>, eye: SIMD3<Float>) -> Float {
        func azimuth(_ p: SIMD3<Float>) -> Float { atan2(p.x - eye.x, -(p.z - eye.z)) }
        return shortestAngleDelta(from: azimuth(reference), to: azimuth(point))
    }

    nonisolated static func overlap(_ a: WindowQuad, _ b: WindowQuad, from eye: SIMD3<Float>) -> Bool {
        WindowOcclusion.covers(a, b, from: eye) || WindowOcclusion.covers(b, a, from: eye)
    }

    // MARK: - Peek

    /// Works out this frame's peeks, in true 3D from the eye. Windows held by hand come first and
    /// never move for anyone; then resting windows, nearest the eye first, each tested only against
    /// those before it as they will be drawn. A resting window in front of a held window that hides
    /// any of it gets out of its way entirely; any other resting window with no edge strip left in
    /// sight turns aside until one shows. The real position (home) never changes for a peek.
    func updatePeeks(eye: SIMD3<Float>) {
        var placed: [WindowQuad] = []
        var held: [WindowQuad] = []
        for window in windows where window.activity != .resting {
            held.append(Self.quad(of: window))
        }
        placed = held
        let resting = windows.filter { $0.activity == .resting }.sorted {
            let a = simd_distance($0.localPosition, eye), b = simd_distance($1.localPosition, eye)
            return a != b ? a < b : $0.agentID < $1.agentID
        }
        var turns: [String: Float] = [:]
        for window in resting {
            let home = Self.quad(of: window)
            let occluders = placed
            var turn: Float = 0
            if let blocked = held.first(where: { WindowOcclusion.covers(home, $0, from: eye) }) {
                turn = peekTurn(window.agentID, home: home, awayFrom: blocked, eye: eye) { _, turn in
                    let moved = home.turned(by: turn, around: eye)
                    return !held.contains { WindowOcclusion.covers(moved, $0, from: eye) }
                }
            } else if !WindowOcclusion.isPeeking(home, past: occluders, from: eye),
                      let cover = occluders.first(where: { WindowOcclusion.covers($0, home, from: eye) }) {
                turn = peekTurn(window.agentID, home: home, awayFrom: cover, eye: eye) { direction, turn in
                    WindowOcclusion.isPeekStripClear(
                        of: home.turned(by: turn, around: eye), side: direction, past: occluders, from: eye
                    )
                }
            }
            if turn != 0 { turns[window.agentID] = turn }
            placed.append(turn == 0 ? home : home.turned(by: turn, around: eye))
        }
        peekTurns = turns
        peekEye = eye
        // A window back home and no longer in the way may choose its way afresh next time.
        for agentID in peekDirections.keys where turns[agentID] == nil {
            let window = self.window(for: agentID)
            if window == nil || window?.activity != .resting || drawn[agentID]?.isPoseAtRest != false {
                peekDirections[agentID] = nil
            }
        }
    }

    /// The smallest turn that makes `holds` true: the way it already peeks, or else its own side
    /// of what it is getting out of the way of, unless the other way is less than half as far
    /// (WK13: the other direction counts double).
    private func peekTurn(
        _ agentID: String, home: WindowQuad, awayFrom other: WindowQuad, eye: SIMD3<Float>,
        holds: (Float, Float) -> Bool
    ) -> Float {
        if let kept = peekDirections[agentID] {
            return WindowOcclusion.smallestTurn(direction: kept) { holds(kept, $0) } ?? 0
        }
        let own: Float = Self.relativeAzimuth(of: home.center, from: other.center, eye: eye) >= 0 ? 1 : -1
        let ownTurn = WindowOcclusion.smallestTurn(direction: own) { holds(own, $0) }
        let otherTurn = WindowOcclusion.smallestTurn(direction: -own) { holds(-own, $0) }
        let chosen: Float?
        switch (ownTurn, otherTurn) {
        case let (a?, b?): chosen = abs(b) * 2 < abs(a) ? b : a
        case let (a?, nil): chosen = a
        case let (nil, b?): chosen = b
        case (nil, nil): chosen = nil
        }
        guard let chosen, chosen != 0 else { return 0 }
        peekDirections[agentID] = chosen > 0 ? 1 : -1
        return chosen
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
                // Straight above or below the eye, turning aside parts nothing at any distance:
                // leave the windows where they are.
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
            let turn = turns[id] ?? 0
            guard turn != 0 || scale != 1 else { continue }
            var moved = Self.scaled(windows[index], by: scale, about: eye)
            moved = Self.turned(moved, by: turn, around: eye)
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
    private func sweep(around agentID: String, eye: SIMD3<Float>, scale: Float) -> [String: Float]? {
        guard let opened = window(for: agentID) else { return nil }
        let openedQuad = Self.quad(of: opened)
        let others = windows.filter { $0.activity == .resting && $0.agentID != agentID }.map {
            (window: Self.scaled($0, by: scale, about: eye),
             azimuth: Self.relativeAzimuth(of: $0.localPosition, from: opened.localPosition, eye: eye))
        }
        func overlapsAny(_ quad: WindowQuad, _ quads: [WindowQuad]) -> Bool {
            quads.contains { Self.overlap(quad, $0, from: eye) }
        }
        var turns: [String: Float] = [:]
        var sides: [(all: [WindowQuad], pushed: [WindowQuad])] = []
        for side: Float in [1, -1] {
            let list = others.filter { side > 0 ? $0.azimuth >= 0 : $0.azimuth < 0 }
                .sorted { (abs($0.azimuth), $0.window.agentID) < (abs($1.azimuth), $1.window.agentID) }
            var settled = [openedQuad]
            var pushed: [WindowQuad] = []
            for item in list {
                let quad = Self.quad(of: item.window)
                guard overlapsAny(quad, [openedQuad] + pushed) else {
                    settled.append(quad)
                    continue
                }
                guard let turn = WindowOcclusion.smallestTurn(direction: side, {
                    !overlapsAny(quad.turned(by: $0, around: eye), settled)
                }), abs(item.azimuth + turn) < .pi else { return nil }
                turns[item.window.agentID] = turn
                let moved = quad.turned(by: turn, around: eye)
                settled.append(moved)
                pushed.append(moved)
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
    /// has it if held, else its home turned by its peek. Scale and opacity spring to 1, which is a
    /// new window's pop-in.
    func stepWindowSprings(deltaTime: Float) {
        let omega = Self.windowSpringStiffness
        var next: [String: DrawnWindow] = [:]
        for window in windows {
            var state = drawn[window.agentID] ?? DrawnWindow(window)
            if window.activity != .resting {
                state.snapPose(to: window)
            } else {
                let target = Self.turned(window, by: peekTurns[window.agentID] ?? 0, around: peekEye)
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
        peekTurns[agentID] = nil
        peekDirections[agentID] = nil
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
