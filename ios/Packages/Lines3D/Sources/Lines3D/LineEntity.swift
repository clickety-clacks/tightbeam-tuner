import Foundation
import OSLog
import RealityKit
import simd

/// A line in a RealityKit scene. Set `curve` or `style` as often as every frame.
@MainActor
public final class LineEntity: Entity {
    public var curve: LineCurve {
        didSet { if curve != oldValue { rebuildMesh() } }
    }
    public var style: LineStyle {
        didSet {
            if style != oldValue {
                updateBounds()
                applyStyle()
            }
        }
    }

    private var canvas = CanvasMesh()
    private let core = Entity()
    private let edge = Entity()
    private var materials: (core: ShaderGraphMaterial, edge: ShaderGraphMaterial)?
    private static let logger = Logger(subsystem: "Lines3D", category: "Renderer")

    public init(curve: LineCurve, style: LineStyle = LineStyle()) {
        self.curve = curve
        self.style = style
        super.init()
        addChild(core)
        addChild(edge)
        // This puts the edge in RealityKit's transparent pass. The shader supplies per-pixel opacity.
        edge.components.set(OpacityComponent(opacity: 0.999))
        rebuildMesh()
        Task { [weak self] in
            do {
                let materials = try await LineShader.materials.value
                self?.materials = materials
                self?.applyStyle()
            } catch {
                Self.logger.error("Could not load line materials: \(error, privacy: .public)")
            }
        }
    }

    public required convenience init() {
        self.init(curve: .segments([]))
    }

    private var radii: (meters: Float, angle: Float) {
        switch style.thickness {
        case .meters(let width): (max(width, 0) / 2, 0)
        case .angle(let radians): (0, tan(max(radians, 0) / 2))
        }
    }

    private func rebuildMesh() {
        let oldMesh = canvas.resource
        let radius = radii
        do {
            try canvas.update(curve.runs(), radius: radius.meters, angleRadius: radius.angle, hasGlow: style.glow > 0)
            if oldMesh !== canvas.resource { applyStyle() }
        } catch {
            Self.logger.error("Could not update line mesh: \(error, privacy: .public)")
        }
    }

    private func updateBounds() {
        let radius = radii
        canvas.updateBounds(radius: radius.meters, angleRadius: radius.angle, hasGlow: style.glow > 0)
    }

    private func applyStyle() {
        guard let mesh = canvas.resource, var materials else { return }
        let radius = radii
        let opacity = min(max(style.opacity, 0), 1)
        let parameters: [(String, MaterialParameters.Value)] = [
            ("lineColor", .simd3Float(style.color)),
            ("lineRadius", .float(radius.meters)),
            ("lineAngleRadius", .float(radius.angle)),
            ("lineSoftness", .float(min(max(style.softness, 0), 1))),
            ("lineOpacity", .float(opacity)),
        ]
        do {
            for (name, value) in parameters {
                try materials.core.setParameter(name: name, value: value)
                try materials.edge.setParameter(name: name, value: value)
            }
            try materials.edge.setParameter(name: "lineGlow", value: .float(max(style.glow, 0)))
            self.materials = materials
            core.components.set(ModelComponent(mesh: mesh, materials: [materials.core]))
            edge.components.set(ModelComponent(mesh: mesh, materials: [materials.edge]))
            core.isEnabled = opacity == 1
            edge.isEnabled = opacity > 0
        } catch {
            Self.logger.error("Could not apply line style: \(error, privacy: .public)")
        }
    }
}
