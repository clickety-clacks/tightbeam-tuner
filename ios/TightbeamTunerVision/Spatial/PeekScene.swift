import Foundation
import simd

/// What a resting window's place depends on at one moment: the eye, the windows held by hand, and
/// the other resting windows. The rule for where it may be drawn is asked of a scene, either now or
/// one in which its place failed.
struct PeekScene: Sendable {
    /// Where a window is, as far as whether the scene has changed goes.
    struct Place: Sendable {
        var position: SIMD3<Float>
        var isHeld: Bool
        /// In meters.
        var size: SIMD2<Float>
    }

    /// How far, in meters, the head or a window has to go to be clearly somewhere else: well over
    /// what a head sways and a hand trembles by.
    static let clearDistance: Float = 0.05

    var eye: SIMD3<Float>
    var places: [String: Place]
    /// Windows held by hand, which never move for another.
    var held: [WindowQuad]
    /// Resting windows before this one in order, where they are drawn.
    var before: [WindowQuad]
    /// Resting windows after it, in their own places.
    var after: [WindowQuad]
    /// The window itself, in its own place.
    var window: SpatialChatWindow
    var rowMates: [WindowQuad] = []

    /// A peek should preserve any clearance its standing place had within its row.
    func preservesRowClearance(at peek: WindowPeek) -> Bool {
        let home = SpatialTurntableController.quad(of: window)
        let moved = quad(at: peek)
        return rowMates.allSatisfy {
            SpatialTurntableController.overlap(home, $0, from: eye)
                || !SpatialTurntableController.overlap(moved, $0, from: eye)
        }
    }

    /// Whether everything is about where it is in `other`, and the same windows are held.
    func isAbout(_ other: PeekScene) -> Bool {
        guard places.count == other.places.count, simd_distance(eye, other.eye) <= Self.clearDistance else { return false }
        return places.allSatisfy { agentID, place in
            guard let now = other.places[agentID], now.isHeld == place.isHeld else { return false }
            return simd_distance(now.position, place.position) <= Self.clearDistance
                && simd_distance(now.size, place.size) <= Self.clearDistance
        }
    }

    /// The window's panel, drawn at `peek`.
    func quad(at peek: WindowPeek) -> WindowQuad {
        SpatialTurntableController.quad(
            of: SpatialTurntableController.aside(window, peek.way, by: peek.angle, around: eye)
        )
    }

    /// Whether the window can stay at `peek`: nothing held is covered, and no window is all but
    /// hidden, itself included, that it can do something about.
    func allowsStaying(at peek: WindowPeek) -> Bool { allows(quad(at: peek), isMoving: false) }

    /// Whether the window can move to `peek`: the same with a whole strip of every window in sight,
    /// and well clear of what is held.
    func allowsMoving(to peek: WindowPeek) -> Bool { allows(quad(at: peek), isMoving: true) }

    private func allows(_ quad: WindowQuad, isMoving: Bool) -> Bool {
        let least: Float = isMoving ? 1 : 0.5
        guard !held.contains(where: { coversHeld(quad, $0, isMoving: isMoving) }) else { return false }
        let others = held + before
        guard strips(quad, past: others) >= least else { return false }

        /// Whether `quad` takes `window` out of sight, that can be seen past `others` and `without`.
        func hides(_ window: WindowQuad, past others: [WindowQuad], without: [WindowQuad] = []) -> Bool {
            guard WindowOcclusion.covers(quad, window, from: eye) else { return false }
            let left = strips(window, past: others + [quad])
            guard left < least else { return false }
            let seen = strips(window, past: others + without)
            return (left < 0.5 && seen >= 0.5) || (isMoving && seen >= 1)
        }
        for index in before.indices {
            var rest = others
            let window = rest.remove(at: held.count + index)
            if hides(window, past: rest) { return false }
        }
        // One after this in order still makes its own move if this window's own place hides it.
        let home = SpatialTurntableController.quad(of: window)
        return !after.contains { hides($0, past: others, without: [home]) }
    }

    /// Whether `quad` covers any of `window`, which is held; when moving, or comes within half a
    /// strip's width of it, to the side or in depth.
    private func coversHeld(_ quad: WindowQuad, _ window: WindowQuad, isMoving: Bool) -> Bool {
        guard isMoving else { return WindowOcclusion.covers(quad, window, from: eye) }
        let clearance = WindowOcclusion.peekStripWidth(of: window, from: eye) / 2
        let grown = window.grown(by: clearance)
        var farther = grown
        farther.center += simd_normalize(window.center - eye) * clearance
        return WindowOcclusion.covers(quad, grown, from: eye) || WindowOcclusion.covers(quad, farther, from: eye)
    }

    /// How many peek strips' worth of `window` can be seen past `others`.
    private func strips(_ window: WindowQuad, past others: [WindowQuad]) -> Float {
        WindowOcclusion.visibleArea(of: window, past: others, from: eye) / WindowOcclusion.peekArea(of: window, from: eye)
    }
}
