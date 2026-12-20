#if DEBUG
import Foundation
import RealityKit
import simd

/// Stands in for the hands that move the curve's handles in a UI test, since the simulator tracks
/// none and a UI test's own taps do not reach the Immersive Space. With `TUNER_UITEST_CURVE` set to
/// an address, the app asks for it ten times a second with a `Report` in the query's `state`, and the
/// answer is what to do (`Orders`).
///
/// A hand pinches the nearest thing on the line from the eye through its handle, and only if that is
/// the handle does it take hold. From there it goes through the same code as a tracked hand.
@MainActor
final class UITestCurve {
    struct Orders: Codable {
        struct Hand: Codable {
            /// Counted from the start of the curve.
            var tangent: Int
            var part: String
            /// How far the hand has gone since it pinched, in meters in the curve's own space.
            var moved: [Float]
        }

        var hands: [Hand] = []
        /// The settings to change, by key, as their sliders do.
        var settings: [String: Double] = [:]
    }

    struct Report: Codable {
        var isShown: Bool
        /// Each tangent's two points, and each span's four, as drawn.
        var tangents: [[Float]]
        var spans: [[Float]]
        /// The curve's thickness in meters, its glow and its softness, as drawn.
        var style: [Float]
        /// How many hands hold a handle.
        var held: Int
    }

    private static let address = ProcessInfo.processInfo.environment["TUNER_UITEST_CURVE"].flatMap(URL.init(string:))
    /// How fast the hands move, in meters a second.
    private static let handSpeed: Float = 0.1

    private var orders = Orders()
    /// Where each hand pinched and how far it has gone.
    private var landed: [Int: (point: SIMD3<Float>, moved: SIMD3<Float>)] = [:]
    private var untilReport: Float = 0
    private var isAsking = false

    func step(deltaTime: Float, curve: ImmersiveCurve, head: simd_float4x4) {
        guard let address = Self.address else { return }
        for index in landed.keys where !orders.hands.indices.contains(index) {
            landed[index] = nil
            curve.endDrag(index)
        }
        for (index, hand) in orders.hands.enumerated() {
            guard let part = TangentHandle.Part(rawValue: hand.part), curve.tangents.indices.contains(hand.tangent) else { continue }
            if var held = landed[index] {
                let left = SIMD3(hand.moved[0], hand.moved[1], hand.moved[2]) - held.moved
                let step = Self.handSpeed * deltaTime
                held.moved += simd_length(left) > step ? simd_normalize(left) * step : left
                landed[index] = held
                curve.drag(index, handle: nil, hand: held.point + held.moved)
            } else if let hit = Self.pinch(curve.tangents[hand.tangent].handle(part), head: head) {
                let point = curve.root.convert(position: hit, from: nil)
                landed[index] = (point, .zero)
                curve.drag(index, handle: curve.tangents[hand.tangent].handle(part), hand: point)
            }
        }

        untilReport -= deltaTime
        guard untilReport <= 0, !isAsking else { return }
        untilReport = 0.1
        func array(_ points: SIMD3<Float>...) -> [Float] { points.flatMap { [$0.x, $0.y, $0.z] } }
        let report = Report(
            isShown: curve.root.isEnabled,
            tangents: curve.tangents.map { array($0.tangent.a, $0.tangent.b) },
            spans: curve.spans.map { array($0.p0, $0.c1, $0.c2, $0.p1) },
            style: [curve.thickness, curve.style.glow, curve.style.softness],
            held: landed.count
        )
        guard let state = try? JSONEncoder().encode(report) else { return }
        let ask = address.appending(queryItems: [URLQueryItem(name: "state", value: String(decoding: state, as: UTF8.self))])
        isAsking = true
        Task {
            defer { isAsking = false }
            guard let (answer, _) = try? await URLSession.shared.data(from: ask),
                  let orders = try? JSONDecoder().decode(Orders.self, from: answer) else { return }
            self.orders = orders
            for (key, value) in orders.settings { UserDefaults.standard.set(value, forKey: key) }
        }
    }

    /// Where a look and pinch at `handle` lands on it, or nil if something is in front of it.
    private static func pinch(_ handle: TangentHandle, head: simd_float4x4) -> SIMD3<Float>? {
        let eye = SIMD3(head.columns.3.x, head.columns.3.y, head.columns.3.z)
        let toward = simd_normalize(handle.position(relativeTo: nil) - eye)
        let hit = (handle.scene?.raycast(from: eye, to: eye + toward * 5, query: .all) ?? [])
            .filter { $0.entity.components.has(InputTargetComponent.self) }
            .min { $0.distance < $1.distance }
        return hit?.entity === handle ? hit?.position : nil
    }
}

private extension ImmersiveCurve {
    var thickness: Float {
        if case .meters(let width) = style.thickness { width } else { 0 }
    }
}
#endif
