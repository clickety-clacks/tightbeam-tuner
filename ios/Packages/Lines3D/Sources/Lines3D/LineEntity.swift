import Foundation
import RealityKit
import simd

/// A line in a RealityKit scene. Set `curve` or `style` at any time, as often as every frame.
@MainActor
public final class LineEntity: Entity {
    public var curve: LineCurve {
        didSet { if curve != oldValue { rebuildMesh() } }
    }
    public var style: LineStyle {
        didSet { if style != oldValue { rebuildMesh(); applyStyle() } }
    }

    private var tube = TubeMesh()

    public init(curve: LineCurve, style: LineStyle = LineStyle()) {
        self.curve = curve
        self.style = style
        super.init()
        rebuildMesh()
        applyStyle()
    }

    public required convenience init() {
        self.init(curve: .segments([]))
    }

    private func rebuildMesh() {
        let radius: Float
        switch style.thickness {
        case .meters(let width): radius = width / 2
        case .angle(let angle): radius = tan(angle / 2)  // as seen from one meter, for now
        }
        let changedResource = tube.update(lines: curve.sampledPolylines(), radius: radius)
        if changedResource || components[ModelComponent.self] == nil {
            if let mesh = tube.resource {
                components.set(ModelComponent(mesh: mesh, materials: [material()]))
            } else {
                components.remove(ModelComponent.self)
            }
        }
    }

    private func applyStyle() {
        guard var model = components[ModelComponent.self] else { return }
        model.materials = [material()]
        components.set(model)
    }

    private func material() -> any Material {
        var material = UnlitMaterial(color: platformColor(style.color))
        if style.opacity < 1 {
            material.blending = .transparent(opacity: .init(floatLiteral: max(0, style.opacity)))
        }
        return material
    }
}

#if canImport(UIKit)
import UIKit
private typealias PlatformColor = UIColor
#else
import AppKit
private typealias PlatformColor = NSColor
#endif

private func platformColor(_ linear: SIMD3<Float>) -> PlatformColor {
    let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    let cg = CGColor(colorSpace: space,
                     components: [CGFloat(linear.x), CGFloat(linear.y), CGFloat(linear.z), 1])!
    #if canImport(UIKit)
    return PlatformColor(cgColor: cg)
    #else
    return PlatformColor(cgColor: cg) ?? .white
    #endif
}
