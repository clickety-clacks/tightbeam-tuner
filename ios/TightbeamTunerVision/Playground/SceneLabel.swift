import Lines3D
import RealityKit
import UIKit
import simd

/// A Text, TextAlongCurve, or Icon in the scene's drawing.
@MainActor
final class SceneLabel {
    let entity = Entity()

    private let part: SceneScript.Part
    private let size: Float
    private let color: UIColor
    private let opacity: Float
    private var letters: [(entity: Entity, glyph: SceneGlyphs.Glyph)] = []
    private var path: LinePath?
    private var width: Float = 0
    private var runsBackward = false

    init(_ part: SceneScript.Part, color: UIColor) {
        self.part = part
        self.color = color
        size = part.size ?? 0.1
        opacity = part.opacity ?? 1
        switch part.kind {
        case "icon":
            if let name = part.icon, let icon = SceneGlyphs.icon(name) {
                let picture = ModelEntity(mesh: SceneGlyphs.quad,
                                          materials: [SceneGlyphs.material(icon.texture, color: color, opacity: opacity)])
                picture.scale = size * SIMD3(icon.size, 1)
                entity.addChild(picture)
                entity.components.set(BillboardComponent())
            }
        case "curveText":
            let points = (part.points ?? []).map { SIMD3($0[0], $0[1], $0[2]) }
            path = LineCurve.segments(points).path()
            let text = (part.text ?? "").replacingOccurrences(of: "\n", with: " ")
            guard let words = SceneGlyphs.layOut(text).first else { return }
            width = words.width
            for glyph in words.glyphs {
                guard let letter = makeLetter(glyph) else { continue }
                letter.position.x -= glyph.advance / 2
                let holder = Entity()
                holder.addChild(letter)
                entity.addChild(holder)
                letters.append((holder, glyph))
            }
        default:
            let lines = SceneGlyphs.layOut(part.text ?? "")
            let box = Entity()
            box.scale = SIMD3(repeating: size)
            entity.addChild(box)
            let defaultY = Float(lines.count - 1) / 2 * SceneGlyphs.lineHeight - SceneGlyphs.halfCapHeight
            let firstBaseline: Float
            switch part.anchorY {
            case "top": firstBaseline = -2 * SceneGlyphs.halfCapHeight
            case "top-baseline": firstBaseline = 0
            case "bottom-baseline": firstBaseline = Float(lines.count - 1) * SceneGlyphs.lineHeight
            case "bottom": firstBaseline = Float(lines.count - 1) * SceneGlyphs.lineHeight + 0.2
            default: firstBaseline = part.anchorYOffset.map { -$0 / size } ?? defaultY
            }
            for (index, line) in lines.enumerated() {
                let dx: Float
                switch part.anchorX {
                case "left": dx = 0
                case "right": dx = -line.width
                default: dx = part.anchorXOffset.map { -$0 / size } ?? -line.width / 2
                }
                let y = firstBaseline - Float(index) * SceneGlyphs.lineHeight
                for glyph in line.glyphs {
                    guard let letter = makeLetter(glyph) else { continue }
                    letter.position += SIMD3(glyph.x + dx, y, 0)
                    box.addChild(letter)
                }
            }
        }
    }

    private func makeLetter(_ glyph: SceneGlyphs.Glyph) -> ModelEntity? {
        switch glyph.face {
        case nil:
            return nil
        case .outline(let mesh):
            return ModelEntity(mesh: mesh, materials: [SceneGlyphs.material(color, opacity: opacity)])
        case .picture(let texture, let center, let size):
            let letter = ModelEntity(mesh: SceneGlyphs.quad,
                                     materials: [SceneGlyphs.material(texture, color: nil, opacity: opacity)])
            letter.position = SIMD3(center, 0)
            letter.scale = SIMD3(size, 1)
            return letter
        }
    }

    func faceViewer(_ headInRoom: SIMD3<Float>) {
        guard let path, path.length > 0 else { return }
        let head = entity.convert(position: headInRoom, from: nil)
        let textLength = width * size
        let start = (path.length - textLength) / 2 + (part.offset ?? 0)
        let middle = path.at(start + textLength / 2).position
        let side = simd_cross(SIMD3<Float>(0, 1, 0), head - middle)
        let direction = path.at(start + textLength).position - path.at(start).position
        if simd_length_squared(side) > 1e-8, simd_length_squared(direction) > 1e-8 {
            let along = simd_dot(simd_normalize(side), simd_normalize(direction))
            runsBackward = along < (runsBackward ? 0.1 : -0.1)
        }
        for (letter, glyph) in letters {
            let distance = start + (glyph.x + glyph.advance / 2) * size
            let midpoint = runsBackward ? path.length - distance : distance
            let halfWidth = glyph.advance * size / 2
            let point = path.at(midpoint).position
            // Sample both glyph edges so direction changes continuously at segment joins.
            let a = path.at(midpoint - halfWidth).position
            let b = path.at(midpoint + halfWidth).position
            let chord = runsBackward ? a - b : b - a
            guard simd_length_squared(chord) > 1e-12 else { continue }
            let right = simd_normalize(chord)
            var toward = head - point
            toward -= right * simd_dot(toward, right)
            guard simd_length_squared(toward) > 1e-8 else { continue }
            toward = simd_normalize(toward)
            let up = simd_cross(toward, right)
            letter.orientation = simd_quatf(simd_float3x3(right, up, toward))
            letter.position = point + up * size * 0.25
            letter.scale = SIMD3(repeating: size)
        }
    }
}
