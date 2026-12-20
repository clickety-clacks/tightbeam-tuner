import RealityKit
import simd

/// A simple tube around each polyline. A stand-in until the real line renderer lands.
@MainActor
struct TubeMesh {
    private(set) var resource: MeshResource?
    private var mesh: LowLevelMesh?
    private var vertexCapacity = 0
    private var indexCapacity = 0
    private let sides = 8

    /// Returns true when `resource` was replaced and must be assigned again.
    mutating func update(lines: [Polyline], radius: Float) -> Bool {
        var vertices: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)

        for line in lines {
            var points: [SIMD3<Float>] = []
            for p in line.points where points.last != p { points.append(p) }
            if line.closed, points.count > 2, points.first != points.last { points.append(points[0]) }
            guard points.count >= 2 else { continue }
            let base = UInt32(vertices.count)
            var normal = SIMD3<Float>(0, 0, 0)
            for i in points.indices {
                let before = points[max(i - 1, 0)], after = points[min(i + 1, points.count - 1)]
                let tangent = simd_normalize(after - before)
                if i == 0 {
                    let side: SIMD3<Float> = abs(tangent.y) < 0.9 ? [0, 1, 0] : [1, 0, 0]
                    normal = simd_normalize(simd_cross(tangent, side))
                } else {
                    let carried = normal - tangent * simd_dot(normal, tangent)
                    if simd_length_squared(carried) > 1e-12 { normal = simd_normalize(carried) }
                }
                let binormal = simd_cross(tangent, normal)
                for s in 0..<sides {
                    let a = Float(s) / Float(sides) * 2 * .pi
                    let p = points[i] + (normal * cos(a) + binormal * sin(a)) * radius
                    vertices.append(p)
                    low = simd_min(low, p)
                    high = simd_max(high, p)
                }
                if i > 0 {
                    let ring = base + UInt32((i - 1) * sides)
                    for s in 0..<UInt32(sides) {
                        let t = (s + 1) % UInt32(sides)
                        let a = ring + s, b = ring + t
                        let c = a + UInt32(sides), d = b + UInt32(sides)
                        indices += [a, c, b, b, c, d]
                    }
                }
            }
        }

        guard !indices.isEmpty else {
            let had = resource != nil
            resource = nil
            mesh = nil
            vertexCapacity = 0
            indexCapacity = 0
            return had
        }

        var replaced = false
        if mesh == nil || vertices.count > vertexCapacity || indices.count > indexCapacity {
            vertexCapacity = max(vertices.count * 2, 256)
            indexCapacity = max(indices.count * 2, 1024)
            var descriptor = LowLevelMesh.Descriptor()
            descriptor.vertexAttributes = [.init(semantic: .position, format: .float3, offset: 0)]
            descriptor.vertexLayouts = [.init(bufferIndex: 0, bufferStride: MemoryLayout<SIMD3<Float>>.stride)]
            descriptor.vertexCapacity = vertexCapacity
            descriptor.indexCapacity = indexCapacity
            descriptor.indexType = .uint32
            guard let made = try? LowLevelMesh(descriptor: descriptor),
                  let made2 = try? MeshResource(from: made) else { return false }
            mesh = made
            resource = made2
            replaced = true
        }
        guard let mesh else { return replaced }
        mesh.withUnsafeMutableBytes(bufferIndex: 0) { raw in
            vertices.withUnsafeBytes { raw.copyMemory(from: $0) }
        }
        mesh.withUnsafeMutableIndices { raw in
            indices.withUnsafeBytes { raw.copyMemory(from: $0) }
        }
        mesh.parts.replaceAll([
            LowLevelMesh.Part(indexOffset: 0, indexCount: indices.count, topology: .triangle,
                              materialIndex: 0, bounds: BoundingBox(min: low, max: high))
        ])
        return replaced
    }
}
