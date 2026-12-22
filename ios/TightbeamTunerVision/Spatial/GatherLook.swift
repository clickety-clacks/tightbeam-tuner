import Foundation
import RealityKit
import simd

/// How the scene looks while a fist gathers the indicators: everything else fades back to a
/// quarter of its opacity and a thin white circle is drawn round the fist, facing the head, under
/// the indicators, easing in as the fist closes and back out when it opens. While the arm list is
/// up, everything but the list fades back the same way, the indicators too, and there is no circle.
struct GatherLook: Sendable {
    enum Change: Sendable {
        case began
        case ended
    }

    /// How long the fade takes each way, in seconds.
    static let fadeDuration: Float = 0.3
    /// Opacity of everything but the gathered indicators during a gather, and of everything but the
    /// arm list while that is up.
    static let dimmedOpacity: Float = 0.25
    /// How long after a fist opens its hand may take to show the arm list without the scene coming
    /// back in between, in seconds.
    static let handoverTime: Float = 0.3

    private(set) var isGathering = false
    /// `0` no gather to `1` gathered, linear in time.
    private var gathered: Float = 0
    /// How far the scene has faded back, and the indicators with it, the same way.
    private var sceneFade: Float = 0
    private var indicatorFade: Float = 0
    private var agentBarFade: Float = 0

    mutating func reset() {
        isGathering = false
        gathered = 0
        sceneFade = 0
        indicatorFade = 0
        agentBarFade = 0
    }

    /// Moves the fades one frame toward `gathering` and `listShown`, the arm list being up. Between
    /// the one and the other, while `changingOver`, the scene stays as faint as it is. Returns the
    /// change when a gather begins or ends this frame.
    @discardableResult
    mutating func step(
        gathering: Bool, turntableGrabbed: Bool = false, listShown: Bool = false,
        listFolding: Bool = false, changingOver: Bool = false, deltaTime: Float
    ) -> Change? {
        func move(_ fade: inout Float, in fadesIn: Bool) {
            let step = deltaTime / Self.fadeDuration
            fade = fadesIn ? min(1, fade + step) : max(0, fade - step)
        }
        move(&gathered, in: gathering)
        let suppressBar = gathering || turntableGrabbed || listShown || listFolding
        if suppressBar || !changingOver { move(&agentBarFade, in: suppressBar) }
        if gathering || listShown || !changingOver { move(&sceneFade, in: gathering || listShown) }
        move(&indicatorFade, in: listShown && !gathering)
        guard gathering != isGathering else { return nil }
        isGathering = gathering
        return gathering ? .began : .ended
    }

    /// `0` to `1`, eased in and out.
    var amount: Float { Self.eased(gathered) }

    /// The opacity of everything other than the indicators and the arm list.
    var sceneOpacity: Float { 1 - (1 - Self.dimmedOpacity) * Self.eased(sceneFade) }
    /// The opacity of the indicators.
    var indicatorOpacity: Float { 1 - (1 - Self.dimmedOpacity) * Self.eased(indicatorFade) }

    /// The bar stays suppressed through the final Recents fold and handover.
    var agentBarOpacity: Float { 1 - Self.eased(agentBarFade) }

    private static func eased(_ fade: Float) -> Float { fade * fade * (3 - 2 * fade) }
}

/// The thin white line of the ring round the fist (`GatherRing`).
///
/// It is drawn as many short pieces, end to end. RealityKit draws see-through things the furthest
/// first, going by the middle of each, and the middle of a ring in one piece is nearer than the
/// indicators on it, so it would be drawn over them.
@MainActor
final class GatherRingEntity {
    /// Width of the line at the fist, as an angle seen from the head.
    nonisolated static let strokeAngle: Float = 0.2 * .pi / 180
    /// Opacity of the line once gathered.
    nonisolated static let opacity: Float = 0.25
    nonisolated static let pieceCount = 120

    /// A circle of radius one facing +Z.
    let entity = Entity()
    private let pieces: [ModelEntity]
    /// Opacity of the line as drawn.
    private(set) var lineOpacity: Float = 0
    private var meshThickness: Float?

    init() {
        var material = UnlitMaterial(color: .white)
        material.blending = .transparent(opacity: .init(scale: 1))
        pieces = (0..<Self.pieceCount).map { index in
            let piece = ModelEntity(mesh: .generateSphere(radius: 0.001), materials: [material])
            piece.orientation = simd_quatf(angle: 2 * .pi * Float(index) / Float(Self.pieceCount), axis: SIMD3(0, 0, 1))
            piece.position = piece.orientation.act(SIMD3(cos(.pi / Float(Self.pieceCount)), 0, 0))
            return piece
        }
        entity.name = "gather-ring"
        entity.isEnabled = false
        pieces.forEach { entity.addChild($0) }
    }

    /// Draws `ring`, `amount` of the way faded in.
    func update(_ ring: GatherRing, amount: Float) {
        guard amount > 0 else {
            entity.isEnabled = false
            lineOpacity = 0
            return
        }
        // Built for a ring of radius one.
        let thickness = simd_length(ring.center) * Self.strokeAngle / ring.radius
        if meshThickness.map({ abs($0 - thickness) > 0.02 * thickness }) ?? true,
           let mesh = Self.pieceMesh(thickness: thickness) {
            pieces.forEach { $0.model?.mesh = mesh }
            meshThickness = thickness
        }
        entity.position = ring.center
        entity.orientation = simd_quatf(from: SIMD3(0, 0, 1), to: ring.normal)
        entity.scale = SIMD3(repeating: ring.radius)
        if lineOpacity != amount * Self.opacity {
            lineOpacity = amount * Self.opacity
            pieces.forEach { $0.components.set(OpacityComponent(opacity: lineOpacity)) }
        }
        entity.isEnabled = true
    }

    /// The line as drawn, in world space. Nil while it is not drawn.
    var line: GatherBadgeClearance.Line? {
        guard entity.isEnabled, let meshThickness else { return nil }
        let toWorld = entity.transformMatrix(relativeTo: nil)
        return GatherBadgeClearance.Line(
            points: (0..<24).map { step in
                let angle = 2 * Float.pi * Float(step) / 24
                let point = toWorld * SIMD4(cos(angle), sin(angle), 0, 1)
                return SIMD3(point.x, point.y, point.z)
            },
            halfWidth: meshThickness / 2 * entity.scale(relativeTo: nil).x
        )
    }

    /// The middle of each piece as drawn, round the ring, in `space` or the world.
    func middles(in space: Entity? = nil) -> [SIMD3<Float>] {
        pieces.map { $0.position(relativeTo: space) }
    }

    /// One piece of a circle of radius one, about its own middle, running along Y with the outside
    /// of the circle at +X. Round in section, so it is as wide seen from any side.
    static func pieceMesh(thickness: Float) -> MeshResource? {
        let half = Float.pi / Float(pieceCount), sides = 8
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        for end in [-half, half] {
            let outward = SIMD3(cos(end), sin(end), 0)
            for side in 0..<sides {
                let turn = 2 * Float.pi * Float(side) / Float(sides)
                let normal = outward * cos(turn) + SIMD3(0, 0, sin(turn))
                positions.append(outward + normal * thickness / 2 - SIMD3(cos(half), 0, 0))
                normals.append(normal)
            }
        }
        for side in 0..<sides {
            let beside = (side + 1) % sides
            indices += [side, sides + side, sides + beside, side, sides + beside, beside].map(UInt32.init)
        }
        var descriptor = MeshDescriptor(name: "gather-ring")
        descriptor.positions = MeshBuffers.Positions(positions)
        descriptor.normals = MeshBuffers.Normals(normals)
        descriptor.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [descriptor])
    }
}

/// While a fist gathers the indicators, each window in the field of view shows its agent's or site's
/// name on an opaque badge over the dimmed window. Badges fade in as windows come into view and
/// out as they leave it, and all fade out when the fist opens.
enum GatherBadges {
    /// Whether any part of `panel` is in the headset's field of view from `headTransform`: the
    /// panel's rectangle, clipped to the space in front of the head and inside the view's edges,
    /// is not empty.
    static func isInView(_ panel: SpatialPanel, headTransform: simd_float4x4) -> Bool {
        let headFromPanel = headTransform.inverse * panel.transform
        var polygon = [
            SIMD2(panel.lower.x, panel.lower.y), SIMD2(panel.upper.x, panel.lower.y),
            SIMD2(panel.upper.x, panel.upper.y), SIMD2(panel.lower.x, panel.upper.y)
        ].map { corner -> SIMD3<Float> in
            let point = headFromPanel * SIMD4(corner.x, corner.y, 0, 1)
            return SIMD3(point.x, point.y, point.z)
        }
        let slope = SIMD2(tan(PeripheralIndicatorLayout.viewHalfAngles.x), tan(PeripheralIndicatorLayout.viewHalfAngles.y))
        // Each edge of the view as a test that is positive inside it; the head looks down -z.
        let inside: [(SIMD3<Float>) -> Float] = [
            { -$0.z - 0.01 },
            { slope.x * -$0.z - $0.x },
            { slope.x * -$0.z + $0.x },
            { slope.y * -$0.z - $0.y },
            { slope.y * -$0.z + $0.y },
        ]
        for test in inside {
            var clipped: [SIMD3<Float>] = []
            for (index, point) in polygon.enumerated() {
                let next = polygon[(index + 1) % polygon.count]
                let here = test(point)
                let there = test(next)
                if here >= 0 { clipped.append(point) }
                if (here >= 0) != (there >= 0) {
                    clipped.append(point + (next - point) * (here / (here - there)))
                }
            }
            polygon = clipped
            if polygon.isEmpty { return false }
        }
        return true
    }
}

/// How far each window's badge has faded in, `0` to `1`, eased.
struct GatherBadgeFades: Sendable {
    private var progress: [String: Float] = [:]

    mutating func reset() { progress = [:] }

    /// Fades the badges of `shown` in and every other badge out, one frame.
    mutating func step(shown: Set<String>, deltaTime: Float) {
        let step = deltaTime / GatherLook.fadeDuration
        for key in Set(progress.keys).union(shown) {
            let value = shown.contains(key) ? min(1, (progress[key] ?? 0) + step) : max(0, (progress[key] ?? 0) - step)
            progress[key] = value > 0 ? value : nil
        }
    }

    func amount(for key: String) -> Float {
        let value = progress[key] ?? 0
        return value * value * (3 - 2 * value)
    }
}

/// The thin white line drawn along the edge of the Safe Area while an indicator on it drags it: across
/// the whole width for the top or bottom, the whole height for a side. It rides in the head the
/// indicators ride on, as far away as they are, and is drawn only during the drag.
@MainActor
final class SafeAreaGuideEntity {
    /// Width of the line, as an angle seen from the head.
    nonisolated static let strokeAngle: Float = GatherRingEntity.strokeAngle
    nonisolated static let opacity: Float = 0.6
    nonisolated static let pieceCount = 48

    let entity = Entity()
    private let pieces: [ModelEntity]
    /// The edge drawn, and its ends as (azimuth, elevation) in radians. Nil while nothing is drawn.
    private(set) var drawn: (edge: ViewSafeArea.Edge, ends: (SIMD2<Float>, SIMD2<Float>))?

    init() {
        var material = UnlitMaterial(color: .white)
        material.blending = .transparent(opacity: .init(scale: 1))
        pieces = (0..<Self.pieceCount).map { _ in
            let piece = ModelEntity(mesh: .generateBox(size: 1), materials: [material])
            piece.components.set(OpacityComponent(opacity: Self.opacity))
            return piece
        }
        entity.name = "safe-area-guide"
        entity.isEnabled = false
        pieces.forEach { entity.addChild($0) }
    }

    /// Draws the line along `edge` of `area`, or hides it for nil.
    func update(_ edge: ViewSafeArea.Edge?, of area: ViewSafeArea) {
        guard let edge else {
            entity.isEnabled = false
            drawn = nil
            return
        }
        let ends = area.guide(along: edge)
        let distance = PeripheralIndicatorLayout.distance, stroke = distance * Self.strokeAngle
        func point(_ step: Int) -> SIMD3<Float> {
            let fraction = Float(step) / Float(Self.pieceCount)
            return HeadSpace.point(at: ends.0 + (ends.1 - ends.0) * fraction, distance: distance)
        }
        for (index, piece) in pieces.enumerated() {
            let start = point(index), end = point(index + 1), middle = (start + end) / 2
            let along = simd_normalize(end - start)
            // Flat side to the head.
            let facing = simd_normalize(-middle - simd_dot(-middle, along) * along)
            piece.transform = Transform(
                scale: SIMD3(simd_length(end - start) + stroke, stroke, stroke),
                rotation: simd_quatf(simd_float3x3(along, simd_cross(facing, along), facing)),
                translation: middle
            )
        }
        drawn = (edge, ends)
        entity.isEnabled = true
    }

    /// The ends of the line as drawn, in world space. Nil while it is not drawn.
    func worldEnds() -> (SIMD3<Float>, SIMD3<Float>)? {
        guard entity.isEnabled, let ends = drawn?.ends else { return nil }
        let toWorld = entity.transformMatrix(relativeTo: nil)
        func world(_ angles: SIMD2<Float>) -> SIMD3<Float> {
            let point = toWorld * SIMD4(HeadSpace.point(at: angles, distance: PeripheralIndicatorLayout.distance), 1)
            return SIMD3(point.x, point.y, point.z)
        }
        return (world(ends.0), world(ends.1))
    }
}
