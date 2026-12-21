import RealityKit
import simd

/// A drawing on the turntable, using the same coordinates as Depth and row markers.
@MainActor
final class HeadRayCrosshair {
    static let preference = "immersiveHeadRayCrosshair"
    private static let surfaceOffset: Float = 0.003

    let root = Entity()

    #if DEBUG
    private var report: [String: [Double]] = [:]
    var testReport: [String: [Double]] { root.isEnabled ? report : [:] }
    #endif

    init() {
        root.name = "head-ray-crosshair"
        root.isEnabled = false
        // Two unlit strokes, each outlined for contrast on both glass and empty space.
        for horizontal in [true, false] {
            for outline in [true, false] {
                let length: Float = outline ? 0.017 : 0.014
                let width: Float = outline ? 0.0032 : 0.0015
                let mesh = MeshResource.generatePlane(width: horizontal ? length : width,
                                                      height: horizontal ? width : length)
                let material = UnlitMaterial(color: outline ? .black : .white)
                let stroke = ModelEntity(mesh: mesh, materials: [material])
                if !outline { stroke.position.z = 0.0002 }
                root.addChild(stroke)
            }
        }
    }

    func update(enabled: Bool, turntable: SpatialTurntableController, marker: SpatialTurntableController.RowMarker?) {
        guard enabled else {
            root.isEnabled = false
            return
        }
        let (eye, ray) = turntable.headRay
        let nearest = turntable.crosshairSurface(from: eye, along: ray, marker: marker)
        let distance = nearest?.distance ?? SpatialTurntableController.defaultArcRadius
        let point = eye + ray * distance
        let towardEye = -simd_normalize(ray)
        let surface = nearest?.normal ?? towardEye
        let facing = simd_dot(surface, towardEye) < 0 ? -surface : surface
        let up = SIMD3<Float>(0, 1, 0)
        let reference = abs(simd_dot(facing, up)) < 0.99 ? up : SIMD3<Float>(0, 0, 1)
        let right = simd_normalize(simd_cross(reference, facing))
        root.orientation = simd_quatf(simd_float3x3(columns: (right, simd_cross(facing, right), facing)))
        root.position = point + towardEye * min(Self.surfaceOffset, simd_distance(eye, point) / 2)
        root.scale = SIMD3(repeating: simd_distance(eye, point) / SpatialTurntableController.defaultArcRadius)
        root.isEnabled = true

        #if DEBUG
        if UITestWindowReport.address != nil {
            func values(_ v: SIMD3<Float>) -> [Double] { [Double(v.x), Double(v.y), Double(v.z)] }
            let interactive = ([root] + Array(root.children)).contains {
                $0.components.has(CollisionComponent.self) || $0.components.has(InputTargetComponent.self)
            }
            report = ["eye": values(eye), "ray": values(ray), "position": values(root.position),
                      "input": [interactive ? 1 : 0], nearest?.kind ?? "empty": values(point)]
        }
        #endif
    }
}
