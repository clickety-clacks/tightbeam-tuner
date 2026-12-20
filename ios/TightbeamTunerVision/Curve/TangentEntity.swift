import Lines3D
import RealityKit
import UIKit

/// One tangent of the curve: a thin line, a handle on each end and one in the middle.
@MainActor
final class TangentEntity: Entity {
    private let line = LineEntity(curve: .segments([]), style: LineStyle(thickness: .meters(0.0015)))
    private let handles = Dictionary(uniqueKeysWithValues: TangentHandle.Part.allCases.map { ($0, TangentHandle($0)) })

    var tangent: Tangent {
        didSet { layOut() }
    }

    /// The tangent touched last is orange, the others blue.
    var isSelected = false {
        didSet { if isSelected != oldValue { color() } }
    }

    init(_ tangent: Tangent) {
        self.tangent = tangent
        super.init()
        addChild(line)
        for handle in handles.values { addChild(handle) }
        layOut()
        color()
    }

    required convenience init() {
        self.init(Tangent(middle: .zero, reach: .zero))
    }

    func handle(_ part: TangentHandle.Part) -> TangentHandle { handles[part]! }

    /// Moves one point, or both with the middle.
    func move(_ part: TangentHandle.Part, by offset: SIMD3<Float>) {
        var moved = tangent
        if part != .b { moved.a += offset }
        if part != .a { moved.b += offset }
        tangent = moved
    }

    private func layOut() {
        line.curve = .segments([tangent.a, tangent.b])
        handle(.a).position = tangent.a
        handle(.b).position = tangent.b
        handle(.middle).position = tangent.middle
    }

    private func color() {
        let color: SIMD3<Float> = isSelected ? [1, 0.55, 0.12] : [0.3, 0.6, 1]
        line.style.color = color
        handle(.a).color = color
        handle(.b).color = color
    }
}

/// Something to look at and pinch: a small dot in the middle of a larger target.
@MainActor
final class TangentHandle: Entity {
    enum Part: String, CaseIterable { case a, middle, b }

    let part: Part
    private let dot: ModelEntity

    var color: SIMD3<Float> = [1, 1, 1] {
        didSet {
            dot.model?.materials = [SimpleMaterial(
                color: UIColor(red: CGFloat(color.x), green: CGFloat(color.y), blue: CGFloat(color.z), alpha: 1),
                roughness: 0.4, isMetallic: false
            )]
        }
    }

    init(_ part: Part) {
        self.part = part
        dot = ModelEntity(
            mesh: .generateSphere(radius: part == .middle ? 0.006 : 0.009),
            materials: [SimpleMaterial(color: .white, roughness: 0.4, isMetallic: false)]
        )
        super.init()
        addChild(dot)
        components.set([
            CollisionComponent(shapes: [.generateSphere(radius: part == .middle ? 0.02 : 0.028)]),
            CurveHandleComponent(),
            InputTargetComponent(allowedInputTypes: .all),
            HoverEffectComponent(.highlight(.init(color: .white, strength: 3))),
        ])
    }

    required convenience init() {
        self.init(.middle)
    }
}
