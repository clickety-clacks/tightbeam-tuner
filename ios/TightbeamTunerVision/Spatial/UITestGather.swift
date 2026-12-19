#if DEBUG
import Foundation
import RealityKit
import simd

/// Tells a UI test of the one-fist gather how the windows' badges are drawn, since the simulator
/// does not expose the Immersive Space's panels. `UITestGatherArm` holds the fist.
///
/// With `TUNER_UITEST_GATHER_REPORT` set to an address, the app asks for it twice a second with
/// what it measures in the query's `state`.
@MainActor
struct UITestGather {
    private static let address = ProcessInfo.processInfo.environment["TUNER_UITEST_GATHER_REPORT"]

    /// One panel as drawn.
    struct Panel {
        var name: String
        var quad: GatherBadgeClearance.Quad
    }

    struct Report: Codable {
        struct Badge: Codable {
            var name: String
            /// How much of the badge the fist, the indicators, a window or another badge hides
            /// from the eye that sees less of it, `0` to `1`.
            var covered: Float
            /// How much of it the ring's line crosses, the same way.
            var crossed: Float
            /// How much of it would be hidden or crossed where it belongs, with the room left round
            /// the line and the indicators counted in.
            var wouldBe: Float
            /// How far it is from where it belongs, in meters.
            var moved: Float
        }

        /// Which of the arm's poses this is, and for how long it has been held, in seconds.
        var pose: Int
        var held: Float
        var flags: Int
        var badges: [Badge]
    }

    private var untilReport: Float = 0

    /// Where each badge belongs, by name.
    var homes: [String: GatherBadgeClearance.Quad] = [:]

    /// Measures the drawn badges against the fist and the drawn ring, flags and windows, by rays from each eye.
    mutating func report(
        deltaTime: Float, arm: UITestGatherArm, eyes: GatherBadgeClearance.Eyes, badges: [(panel: Panel, moved: Float)], flags: [Panel],
        line: GatherBadgeClearance.Line?, palm: SIMD3<Float>?, windows: [Panel]
    ) {
        guard let address = Self.address else { return }
        untilReport -= deltaTime
        guard untilReport <= 0 else { return }
        untilReport = 0.5
        let blockers = GatherBadgeClearance.blockers(line: line, flags: flags.map(\.quad), palm: palm, from: eyes.center)
        let measured = badges.map { badge, moved in
            let inTheWay = (flags + windows + badges.map(\.panel).filter { $0.name != badge.name }).map(\.quad.corners)
                + (palm.map { [GatherBadgeClearance.fist(at: $0, from: eyes.center)] } ?? [])
            func share(of quad: GatherBadgeClearance.Quad? = nil, hiddenBy outlines: [[SIMD3<Float>]]) -> Float {
                let quad = quad ?? badge.quad
                let hidden = [eyes.left, eyes.right].map { eye in
                    outlines.reduce(Float(0)) { $0 + GatherBadgeClearance.hiddenArea(of: quad, by: $1, from: eye) }
                }
                return max(hidden[0], hidden[1]) / (4 * quad.halfWidth * quad.halfHeight)
            }
            return Report.Badge(
                name: badge.name, covered: share(hiddenBy: inTheWay), crossed: share(hiddenBy: line?.strips(from: eyes.center) ?? []),
                wouldBe: share(of: homes[badge.name], hiddenBy: blockers.solid + blockers.line), moved: moved
            )
        }
        let report = Report(pose: arm.index, held: arm.held, flags: flags.count, badges: measured)
        guard let state = try? JSONEncoder().encode(report), var components = URLComponents(string: address) else { return }
        components.queryItems = [URLQueryItem(name: "state", value: String(decoding: state, as: UTF8.self))]
        if let url = components.url { URLSession.shared.dataTask(with: url).resume() }
    }
}
#endif
