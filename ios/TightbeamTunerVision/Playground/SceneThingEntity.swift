import Lines3D
import RealityKit
import simd

/// Draws one thing of a scene. Its position is the thing's `at`, in the scene's own space.
@MainActor
final class SceneThingEntity {
    let entity = Entity()
    private(set) var thing: SceneThing
    private let onGrab: (RoomGrab.Phase) -> Void

    private var line: LineEntity?
    /// What faces the viewer: a shape, an icon or text.
    private var face: Entity?
    private var letters: [(entity: ModelEntity, glyph: SceneGlyphs.Glyph)] = []
    /// The letters' whole length, for text along a line.
    private var textWidth: Float = 0
    /// The text runs against its line, so that it reads the right way for the viewer.
    private var runsBackward = false
    private var placedFor: (path: LineCurve, head: SIMD3<Float>, offset: SIMD3<Float>)?
    private var path: (curve: LineCurve, points: ScenePath)?

    init(id: String, thing: SceneThing, onGrab: @escaping (RoomGrab.Phase) -> Void) {
        self.thing = thing
        self.onGrab = onGrab
        entity.name = "scene-thing-\(id)"
        draw(replacing: nil)
    }

    func update(_ new: SceneThing) {
        let old = thing
        thing = new
        draw(replacing: old)
    }

    private func draw(replacing old: SceneThing?) {
        entity.position = SIMD3<Float>(thing.at)
        switch thing.kind {
        case .line(let curve, let style):
            if let line {
                line.curve = curve
                line.style = style
            } else {
                clear()
                let made = LineEntity(curve: curve, style: style)
                entity.addChild(made)
                line = made
            }
        case .shape(let shape):
            guard old?.kind != thing.kind || old?.color != thing.color || old?.opacity != thing.opacity else { break }
            let face = makeFace()
            face.components.set(ModelComponent(
                mesh: SceneGlyphs.shape(shape), materials: [SceneGlyphs.material(thing.color, opacity: thing.opacity)]
            ))
        case .icon(let name):
            guard old?.kind != thing.kind || old?.color != thing.color || old?.opacity != thing.opacity,
                  let icon = SceneGlyphs.icon(name) else { break }
            let picture = ModelEntity(
                mesh: SceneGlyphs.quad, materials: [SceneGlyphs.material(icon.texture, color: thing.color, opacity: thing.opacity)]
            )
            picture.scale = SIMD3(icon.size, 1)
            makeFace().addChild(picture)
        case .text(let text):
            guard old?.kind != thing.kind || old?.color != thing.color || old?.opacity != thing.opacity else { break }
            let face = makeFace()
            let lines = SceneGlyphs.layOut(text)
            let top = Float(lines.count - 1) / 2 * SceneGlyphs.lineHeight - SceneGlyphs.halfCapHeight
            for (index, line) in lines.enumerated() {
                let baseline = top - Float(index) * SceneGlyphs.lineHeight
                for glyph in line.glyphs {
                    guard let letter = makeLetter(glyph) else { continue }
                    letter.position += SIMD3(glyph.x - line.width / 2, baseline, 0)
                    face.addChild(letter)
                }
            }
        case .textAlong(let text, _):
            guard old?.kind != thing.kind || old?.color != thing.color || old?.opacity != thing.opacity || old?.size != thing.size else { break }
            clear()
            let lines = SceneGlyphs.layOut(text.replacingOccurrences(of: "\n", with: " "))
            textWidth = lines[0].width
            for glyph in lines[0].glyphs {
                guard let letter = makeLetter(glyph) else { continue }
                // The letter's own middle is what sits on the line.
                letter.position += SIMD3(-glyph.advance / 2, 0, 0)
                let holder = ModelEntity()
                holder.addChild(letter)
                entity.addChild(holder)
                letters.append((holder, glyph))
            }
            placedFor = nil
        }
        face?.scale = SIMD3(repeating: thing.size)
        updateGrab(replacing: old)
    }

    private func clear() {
        for child in Array(entity.children) { child.removeFromParent() }
        line = nil
        face = nil
        letters = []
    }

    private func makeFace() -> Entity {
        clear()
        let made = Entity()
        made.components.set(BillboardComponent())
        entity.addChild(made)
        face = made
        return made
    }

    private func makeLetter(_ glyph: SceneGlyphs.Glyph) -> ModelEntity? {
        switch glyph.face {
        case nil: return nil
        case .outline(let mesh):
            return ModelEntity(mesh: mesh, materials: [SceneGlyphs.material(thing.color, opacity: thing.opacity)])
        case .picture(let texture, let center, let size):
            let letter = ModelEntity(mesh: SceneGlyphs.quad, materials: [SceneGlyphs.material(texture, color: nil, opacity: thing.opacity)])
            letter.position = SIMD3(center, 0)
            letter.scale = SIMD3(size, 1)
            return letter
        }
    }

    // MARK: Grabbing

    private func updateGrab(replacing old: SceneThing?) {
        guard thing.isGrabbable else {
            if old?.isGrabbable == true { RoomGrab.shared.release(entity) }
            return
        }
        let shapes: [ShapeResource]
        switch thing.kind {
        case .line(let curve, let style):
            guard old?.kind != thing.kind || old?.isGrabbable != true else { return }
            let width: Float = if case .meters(let width) = style.thickness { width } else { 0 }
            let path = ScenePath(curve)
            let count = 24
            let step = path.length / Float(count)
            guard step > 0 else { return }
            shapes = (0..<count).compactMap { index in
                guard let (point, direction) = path.at((Float(index) + 0.5) * step) else { return nil }
                let radius = max(width / 2, RoomGrab.smallestReach)
                return .generateCapsule(height: step + 2 * radius, radius: radius)
                    .offsetBy(rotation: simd_quatf(from: SIMD3(0, 1, 0), to: direction), translation: point)
            }
        case .textAlong:
            return
        case .text(let text):
            guard old?.kind != thing.kind || old?.size != thing.size || old?.isGrabbable != true else { return }
            let lines = SceneGlyphs.layOut(text)
            let width = (lines.map(\.width).max() ?? 0) * thing.size
            let height = Float(lines.count) * SceneGlyphs.lineHeight * thing.size
            // Round, as wide as the words: what the hand can take does not turn with the text.
            let radius = max(height / 2, RoomGrab.smallestReach)
            shapes = [.generateCapsule(height: max(width, 2 * radius), radius: radius)
                .offsetBy(rotation: simd_quatf(angle: .pi / 2, axis: SIMD3(0, 0, 1)), translation: .zero)]
        case .shape, .icon:
            guard old?.size != thing.size || old?.isGrabbable != true else { return }
            shapes = [.generateSphere(radius: max(thing.size / 2, RoomGrab.smallestReach))]
        }
        RoomGrab.shared.makeGrabbable(entity, shapes: shapes, onGrab: onGrab)
    }

    // MARK: Text along a line

    /// Puts each letter on the line, reading along it and turned toward the viewer as far as the
    /// line lets it. `head` and the line's place, `offset`, are in the scene's own space.
    func follow(_ target: SceneThing?, head: SIMD3<Float>, offset: SIMD3<Float>) {
        guard case .textAlong = thing.kind else { return }
        guard let target, case .line(let curve, _) = target.kind else {
            entity.isEnabled = false
            return
        }
        entity.isEnabled = true
        if let placedFor, placedFor.path == curve, placedFor.offset == offset, simd_distance(placedFor.head, head) < 0.001 { return }
        placedFor = (curve, head, offset)
        if path?.curve != curve { path = (curve, ScenePath(curve)) }
        guard let path = path?.points else { return }

        // Along the middle of the line.
        let size = thing.size
        let start = (path.length - textWidth * size) / 2
        if let from = path.at(start), let to = path.at(start + textWidth * size), let middle = path.at(path.length / 2) {
            let right = simd_cross(SIMD3(0, 1, 0), head - (middle.point + offset))
            let way = to.point - from.point
            if simd_length(right) > 1e-4, simd_length(way) > 1e-4 {
                // Seen nearly end on, it stays the way it was.
                let along = simd_dot(simd_normalize(right), simd_normalize(way))
                runsBackward = along < (runsBackward ? 0.1 : -0.1)
            }
        }
        for (letter, glyph) in letters {
            let distance = start + (glyph.x + glyph.advance / 2) * size
            guard var (point, across) = path.at(runsBackward ? path.length - distance : distance) else { continue }
            if runsBackward { across = -across }
            point += offset
            var toward = head - point
            toward -= across * simd_dot(toward, across)
            guard simd_length(toward) > 1e-4 else { continue }
            toward = simd_normalize(toward)
            let up = simd_cross(toward, across)
            letter.orientation = simd_quatf(simd_float3x3(across, up, toward))
            // Standing on the line, clear of it.
            letter.position = point + up * size * 0.25
            letter.scale = SIMD3(repeating: size)
        }
    }
}
