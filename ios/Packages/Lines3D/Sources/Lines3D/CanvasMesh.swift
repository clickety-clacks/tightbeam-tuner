import RealityKit
import simd

/// Four vertices per piece. The shader moves them out to the corners of its canvas.
@MainActor
struct CanvasMesh {
    private struct Vertex {
        var position: SIMD3<Float>
        var corner: SIMD2<Float>
        var start: SIMD4<Float>
        var end: SIMD4<Float>
        var previous: SIMD4<Float>
        var next: SIMD4<Float>
    }

    private(set) var resource: MeshResource?
    private var mesh: LowLevelMesh?
    private var capacity = 0
    private var pieceCount = 0
    private var curveBounds = BoundingBox()

    mutating func update(_ runs: [Run], radius: Float, angleRadius: Float, hasGlow: Bool) throws {
        let count = runs.reduce(0) { $0 + $1.points.count - ($1.closed ? 0 : 1) }
        if count > capacity {
            let capacity = max(count * 2, 128)
            var descriptor = LowLevelMesh.Descriptor()
            descriptor.vertexAttributes = [
                .init(semantic: .position, format: .float3, offset: MemoryLayout<Vertex>.offset(of: \.position)!),
                .init(semantic: .uv0, format: .float2, offset: MemoryLayout<Vertex>.offset(of: \.corner)!),
                .init(semantic: .uv2, format: .float4, offset: MemoryLayout<Vertex>.offset(of: \.start)!),
                .init(semantic: .uv3, format: .float4, offset: MemoryLayout<Vertex>.offset(of: \.end)!),
                .init(semantic: .uv4, format: .float4, offset: MemoryLayout<Vertex>.offset(of: \.previous)!),
                .init(semantic: .uv5, format: .float4, offset: MemoryLayout<Vertex>.offset(of: \.next)!),
            ]
            descriptor.vertexLayouts = [.init(bufferIndex: 0, bufferStride: MemoryLayout<Vertex>.stride)]
            descriptor.vertexCapacity = capacity * 4
            descriptor.indexCapacity = capacity * 6
            descriptor.indexType = .uint32
            let mesh = try LowLevelMesh(descriptor: descriptor)
            mesh.withUnsafeMutableIndices { raw in
                let indices = raw.bindMemory(to: UInt32.self)
                for piece in 0..<capacity {
                    let v = UInt32(piece * 4)
                    let i = piece * 6
                    indices[i] = v
                    indices[i + 1] = v + 1
                    indices[i + 2] = v + 2
                    indices[i + 3] = v + 2
                    indices[i + 4] = v + 1
                    indices[i + 5] = v + 3
                }
            }
            self.mesh = mesh
            self.capacity = capacity
            resource = nil
        }

        pieceCount = count
        guard count > 0, let mesh else {
            mesh?.parts.replaceAll([])
            return
        }
        var low = SIMD3<Float>(repeating: .infinity)
        var high = SIMD3<Float>(repeating: -.infinity)
        mesh.withUnsafeMutableBytes(bufferIndex: 0) { raw in
            let vertices = raw.bindMemory(to: Vertex.self)
            var index = 0
            for run in runs {
                let points = run.points
                let n = points.count
                for i in 0..<(run.closed ? n : n - 1) {
                    let a = points[i]
                    let b = points[(i + 1) % n]
                    let previous = i > 0 || run.closed ? SIMD4(points[(i + n - 1) % n], 1) : SIMD4(a, 0)
                    let next = i + 2 < n || run.closed ? SIMD4(points[(i + 2) % n], 1) : SIMD4(b, 0)
                    low = simd_min(low, simd_min(a, b))
                    high = simd_max(high, simd_max(a, b))
                    for corner in [SIMD2<Float>(-1, -1), [1, -1], [-1, 1], [1, 1]] {
                        vertices[index] = Vertex(position: corner.x < 0 ? a : b, corner: corner,
                                                 start: SIMD4(a, 0), end: SIMD4(b, 0),
                                                 previous: previous, next: next)
                        index += 1
                    }
                }
            }
        }
        curveBounds = BoundingBox(min: low, max: high)
        updateBounds(radius: radius, angleRadius: angleRadius, hasGlow: hasGlow)
        // Publish a new resource only after it has vertices, indices, and a bounded part.
        if resource == nil { resource = try MeshResource(from: mesh) }
    }

    mutating func updateBounds(radius: Float, angleRadius: Float, hasGlow: Bool) {
        guard let mesh, pieceCount > 0 else {
            mesh?.parts.replaceAll([])
            return
        }
        let reach = (radius + angleRadius * Tuning.angleBoundsDistance) * (hasGlow ? Tuning.glowReach : 1)
        let padding = SIMD3<Float>(repeating: sqrt(2) * (reach + Tuning.canvasMargin * Tuning.angleBoundsDistance))
        let bounds = BoundingBox(min: curveBounds.min - padding, max: curveBounds.max + padding)
        mesh.parts.replaceAll([.init(indexOffset: 0, indexCount: pieceCount * 6, topology: .triangle,
                                     materialIndex: 0, bounds: bounds)])
    }
}
