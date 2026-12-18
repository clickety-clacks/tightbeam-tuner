#if DEBUG
import Foundation
import RealityKit
import simd

/// Stands in for a fist in a UI test of the one-fist gather, since the simulator tracks no hands,
/// and tells the test what is drawn, since it does not expose the Immersive Space's panels.
///
/// `TUNER_UITEST_FORCE_GATHER` is `1` for a fist low in front of the head, or places for the fist
/// in head space in meters, such as `0.06,-0.12,-0.42 -0.24,-0.1,-0.42`, each held for
/// `holdTime` and the last for good. With `TUNER_UITEST_GATHER_REPORT` set to an address, the app
/// asks for it twice a second with what it measures in the query's `state`.
struct UITestGather {
    static let holdTime: Float = 8

    private static let fists: [SIMD3<Float>] = {
        guard let value = ProcessInfo.processInfo.environment["TUNER_UITEST_FORCE_GATHER"] else { return [] }
        let places = value.split(separator: " ").compactMap { place -> SIMD3<Float>? in
            let parts = place.split(separator: ",").compactMap { Float($0) }
            return parts.count == 3 ? SIMD3(parts[0], parts[1], parts[2]) : nil
        }
        return places.isEmpty ? [SIMD3(0.06, -0.12, -0.42)] : places
    }()
    private static let address = ProcessInfo.processInfo.environment["TUNER_UITEST_GATHER_REPORT"]

    /// One panel as drawn.
    struct Panel {
        var name: String
        var quad: GatherBadgeClearance.Quad
    }

    struct Report: Codable {
        struct Badge: Codable {
            var name: String
            /// How much of the badge the ring, the indicators or another badge hides, `0` to `1`.
            var covered: Float
            /// How far it is from where it belongs, in meters.
            var moved: Float
        }

        /// Which of the fist's places this is, and for how long it has been held, in seconds.
        var fist: Int
        var held: Float
        var flags: Int
        var badges: [Badge]
    }

    private var time: Float = 0
    private var untilReport: Float = 0

    private var index: Int { min(Int(time / Self.holdTime), Self.fists.count - 1) }

    mutating func fist(deltaTime: Float) -> SIMD3<Float>? {
        guard !Self.fists.isEmpty else { return nil }
        time += deltaTime
        return Self.fists[index]
    }

    /// Measures the drawn badges against the drawn ring and flags, by rays from the eye.
    mutating func report(
        deltaTime: Float, eye: SIMD3<Float>, badges: [(panel: Panel, moved: Float)], flags: [Panel], ring: [SIMD3<Float>]
    ) {
        guard let address = Self.address, !Self.fists.isEmpty else { return }
        untilReport -= deltaTime
        guard untilReport <= 0 else { return }
        untilReport = 0.5
        let measured = badges.map { badge, moved in
            let inTheWay = flags + badges.map(\.panel).filter { $0.name != badge.name }
            let hidden = inTheWay.reduce(Float(0)) { $0 + GatherBadgeClearance.hiddenArea(of: badge.quad, by: $1.quad.corners, from: eye) }
                + GatherBadgeClearance.hiddenArea(of: badge.quad, by: ring, from: eye)
            return Report.Badge(
                name: badge.name, covered: hidden / (4 * badge.quad.halfWidth * badge.quad.halfHeight), moved: moved
            )
        }
        let report = Report(fist: index, held: time - Float(index) * Self.holdTime, flags: flags.count, badges: measured)
        guard let state = try? JSONEncoder().encode(report), var components = URLComponents(string: address) else { return }
        components.queryItems = [URLQueryItem(name: "state", value: String(decoding: state, as: UTF8.self))]
        if let url = components.url { URLSession.shared.dataTask(with: url).resume() }
    }
}

extension GatherBadgeClearance.Quad {
    /// An entity's view, `size` points across, where it is drawn.
    @MainActor
    init(_ entity: Entity, size: CGSize) {
        let scale = entity.scale(relativeTo: nil).x
        self.init(
            position: entity.position(relativeTo: nil),
            orientation: entity.orientation(relativeTo: nil),
            size: CGSize(width: size.width * CGFloat(scale), height: size.height * CGFloat(scale))
        )
    }
}
#endif
