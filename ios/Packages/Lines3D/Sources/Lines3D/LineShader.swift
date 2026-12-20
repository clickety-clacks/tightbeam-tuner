import Foundation
import RealityKit
import simd

@MainActor
enum LineShader {
    static let materials = Task {
        let core = try await material(solid: true)
        let edge = try await material(solid: false)
        return (core, edge)
    }

    private static func material(solid: Bool) async throws -> ShaderGraphMaterial {
        let name = solid ? "LineCore" : "LineEdge"
        let graph = ShaderGraph(materialName: name)
        let tint = graph.input("lineColor", .vector3, default: "(1, 1, 1)")
        let radius = graph.input("lineRadius", .float, default: "0.001")
        let angleRadius = graph.input("lineAngleRadius", .float, default: "0")
        let softness = graph.input("lineSoftness", .float, default: "0")
        let opacity = graph.input("lineOpacity", .float, default: "1")
        let glow = graph.input("lineGlow", .float, default: "0")

        vertex(in: graph, radius: radius, angleRadius: angleRadius, glow: glow)

        let start = graph.texcoord4(2).xyz
        let end = graph.texcoord4(3).xyz
        let previous = graph.texcoord4(4)
        let next = graph.texcoord4(5)
        let eye = graph.cameraPosition()
        let ray = safeNormalize(graph.position(space: "world") - eye)
        // A vector crossed with the unit eye ray gives its perpendicular coordinates.
        // Use the same subtraction order for each piece and its neighbors.
        let a = start - eye
        let b = end - eye
        let pa = cross(a, ray)
        let pb = cross(b, ray)
        let prior = closest(from: cross(previous.xyz - eye, ray), to: pa)
        let here = closest(from: pa, to: pb)
        let after = closest(from: pb, to: cross(next.xyz - eye, ray))
        let atStart = select(here.t, greaterThan: SG(0), SG(0), SG(1))
        let atEnd = select(here.t, atLeast: SG(1), SG(1), SG(0))
        let sharesStart = atStart * select(prior.t, atLeast: SG(1), SG(1), SG(0))
        let sharesEnd = atEnd * select(after.t, greaterThan: SG(0), SG(0), SG(1))
        let beatsPrevious = select(prior.squared, greaterThan: here.squared, SG(1), SG(0)) * (1 - sharesStart)
        let beatsNext = max(sharesEnd, select(after.squared, atLeast: here.squared, SG(1), SG(0)))
        let owns = (1 - previous.w * (1 - beatsPrevious)) * (1 - next.w * (1 - beatsNext))

        let depth = max(dot(ray, a + (b - a) * here.t), 0)
        let halfWidth = radius + angleRadius * depth
        let distance = sqrt(here.squared)
        let pixel = max(length(ddx(ray)), length(ddy(ray))) * depth
        let width = max(pixel + softness * halfWidth, 1e-8)
        let h = halfWidth * (1 - softness * 0.5)
        let coverage = saturate((h - distance) / width + 0.5)
                     - saturate((-h - distance) / width + 0.5)
        let body = coverage * owns * opacity
        let opaque = select(body, atLeast: SG(Tuning.solidCoverage), SG(1), SG(0)) *
                     select(opacity, atLeast: SG(1), SG(1), SG(0))

        if solid {
            graph.setUnlitSurface(color: color(tint), opacity: opaque, opacityThreshold: 0.5, premultiplied: false)
        } else {
            // Angle mode uses one glow reach per piece, measured at its midpoint.
            let glowRadius = (radius + angleRadius * max(dot(ray, (a + b) * 0.5), 0)) * Tuning.glowReach
            let halo = glowAlpha(from: pa, to: pb, pieceLength: length(end - start), reach: glowRadius,
                                 strength: glow * opacity)
            let edge = body * (1 - opaque)
            graph.setUnlitSurface(color: color(tint), opacity: 1 - (1 - edge) * (1 - halo), premultiplied: false)
        }

        var material = try await ShaderGraphMaterial(named: "/Root/\(name)", from: Data(graph.usda().utf8))
        material.faceCulling = .none
        material.writesDepth = solid
        return material
    }

    private static func vertex(in graph: ShaderGraph, radius: SG, angleRadius: SG, glow: SG) {
        let modelToWorld = graph.vertexModelToWorld()
        let worldToModel = graph.vertexWorldToModel()
        let a = transformPoint(modelToWorld, graph.texcoord4(2).xyz)
        let b = transformPoint(modelToWorld, graph.texcoord4(3).xyz)
        let previous = graph.texcoord4(4)
        let next = graph.texcoord4(5)
        let eye = graph.cameraPosition()
        let view = safeNormalize((a + b) * 0.5 - eye)
        let segment = b - a
        let projected = segment - view * dot(view, segment)
        let up = select(abs(view.y), greaterThan: SG(0.9), SG(SIMD3<Float>(1, 0, 0)), SG(SIMD3<Float>(0, 1, 0)))
        let across = safeNormalize(cross(view, up))
        let along = safeNormalize(select(dot(projected, projected), greaterThan: SG(1e-16), projected, across))
        let side = cross(view, along)
        let corner = graph.texcoord2(0)
        let end = select(corner.x, greaterThan: SG(0), b, a)
        let endDistance = max(length(end - eye), 1e-8)
        let nearDistance = max(min(length(a - eye), length(b - eye)), 1e-8)
        let halo = select(glow, greaterThan: SG(0), SG(Tuning.glowReach), SG(1))
        // Both ends must cover the nearer cap's apparent width when viewed along the piece.
        let apparentReach = (radius / nearDistance + angleRadius) * halo + Tuning.canvasMargin
        let world = end + (along * corner.x + side * corner.y) * (endDistance * apparentReach)
        // Project the canvas onto the front of the stroke while preserving its footprint.
        let depthScale = max(1 - (radius / endDistance + angleRadius), 1e-3)
        let front = eye + (world - eye) * depthScale
        let offset = transformPoint(worldToModel, front) - graph.position(space: "object")
        graph.setGeometryModifier(offset: offset, values: [
            vec4(a, SG(0)), vec4(b, SG(0)),
            vec4(transformPoint(modelToWorld, previous.xyz), previous.w),
            vec4(transformPoint(modelToWorld, next.xyz), next.w),
        ])
    }

    private static func closest(from a: SG, to b: SG) -> (t: SG, squared: SG) {
        let delta = b - a
        let t = saturate(-dot(a, delta) / max(dot(delta, delta), 1e-20))
        let point = a + delta * t
        // Use the shared endpoint directly when clamped, including for exact ties.
        let squared = select(t, greaterThan: SG(0),
                             select(t, atLeast: SG(1), dot(b, b), dot(point, point)), dot(a, a))
        return (t, squared)
    }

    private static func glowAlpha(from a: SG, to b: SG, pieceLength: SG, reach: SG, strength: SG) -> SG {
        let radius = max(reach, 1e-8)
        let start = a / radius
        let delta = (b - a) / radius
        let slope = dot(delta, delta)
        let safeSlope = max(slope, 1e-12)
        let center = -dot(start, delta) / safeSlope
        let perpendicular = start + delta * center
        let support = sqrt(max(1 - dot(perpendicular, perpendicular), 0) / safeSlope)
        let lo = select(slope, greaterThan: SG(1e-12), saturate(center - support), SG(0))
        let hi = select(slope, greaterThan: SG(1e-12), saturate(center + support), SG(1))
        let mid = (hi + lo) * 0.5
        let spread = (hi - lo) * 0.387298335
        func falloff(_ t: SG) -> SG {
            let p = start + delta * t
            let u = saturate(1 - dot(p, p))
            return u * u
        }
        // Three-point Gauss–Legendre integrates the quartic exactly over its support.
        let integral = (hi - lo) * (falloff(mid) * (4.0 / 9.0) +
                                   (falloff(mid - spread) + falloff(mid + spread)) * (5.0 / 18.0))
        return 1 - exp(-integral * (pieceLength / radius) * strength)
    }
}
