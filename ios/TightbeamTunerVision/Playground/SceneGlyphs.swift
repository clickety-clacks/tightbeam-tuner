import CoreText
import RealityKit
import SwiftUI
import UIKit

/// Flat meshes and pictures for scenes, each made once. All are one unit high, so a thing's size is
/// its entity's scale.
@MainActor
enum SceneGlyphs {
    /// One letter or sign, in units of the text's size.
    struct Glyph {
        /// Nil for a letter with nothing to draw, such as a space.
        let face: Face?
        /// Its left edge on the line, and how far on the next one starts.
        let x: Float
        let advance: Float
    }

    enum Face {
        /// Drawn in the thing's color, with its origin on the baseline.
        case outline(MeshResource)
        /// An emoji, which has colors of its own.
        case picture(TextureResource, center: SIMD2<Float>, size: SIMD2<Float>)
    }

    struct TextLine {
        var glyphs: [Glyph]
        var width: Float
    }

    static let lineHeight: Float = 1.2
    /// Half the height of a capital letter, which is what text is centered by.
    static let halfCapHeight: Float = 0.35

    private static let fontSize: CGFloat = 100
    private static let font = UIFont.systemFont(ofSize: fontSize, weight: .medium)
    private static var faces: [String: Face?] = [:]
    private static var shapes: [SceneShape: MeshResource] = [:]
    private static var icons: [String: (TextureResource, SIMD2<Float>)] = [:]
    static let quad = MeshResource.generatePlane(width: 1, height: 1)

    // MARK: Text

    static func layOut(_ text: String) -> [TextLine] {
        text.components(separatedBy: "\n").map { words in
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: words, attributes: [.font: font]))
            var glyphs: [Glyph] = []
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                let runFont = attributes[kCTFontAttributeName as String] as! CTFont
                let count = CTRunGetGlyphCount(run)
                var ids = [CGGlyph](repeating: 0, count: count)
                var places = [CGPoint](repeating: .zero, count: count)
                var advances = [CGSize](repeating: .zero, count: count)
                CTRunGetGlyphs(run, CFRange(), &ids)
                CTRunGetPositions(run, CFRange(), &places)
                CTRunGetAdvances(run, CFRange(), &advances)
                for index in 0..<count {
                    glyphs.append(Glyph(face: face(ids[index], of: runFont), x: Float(places[index].x / fontSize),
                                        advance: Float(advances[index].width / fontSize)))
                }
            }
            return TextLine(glyphs: glyphs, width: Float(CTLineGetTypographicBounds(line, nil, nil, nil) / fontSize))
        }
    }

    private static func face(_ glyph: CGGlyph, of font: CTFont) -> Face? {
        let key = "\(CTFontCopyPostScriptName(font)) \(glyph)"
        if let known = faces[key] { return known }
        let made = makeFace(glyph, of: font)
        faces[key] = .some(made)
        return made
    }

    private static func makeFace(_ glyph: CGGlyph, of font: CTFont) -> Face? {
        if CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs) {
            var glyph = glyph
            let box = CTFontGetBoundingRectsForGlyphs(font, .default, &glyph, nil, 1)
            guard !box.isEmpty else { return nil }
            let picture = image(box.size, scale: 2) { context in
                context.translateBy(x: -box.minX, y: box.height + box.minY)
                context.scaleBy(x: 1, y: -1)
                var origin = CGPoint.zero
                CTFontDrawGlyphs(font, &glyph, &origin, 1, context)
            }
            guard let texture = texture(picture, semantic: .color) else { return nil }
            let unit = 1 / Float(fontSize)
            return .picture(texture, center: SIMD2(Float(box.midX), Float(box.midY)) * unit,
                            size: SIMD2(Float(box.width), Float(box.height)) * unit)
        }
        var toUnits = CGAffineTransform(scaleX: 1 / fontSize, y: 1 / fontSize)
        guard let path = CTFontCreatePathForGlyph(font, glyph, &toUnits), !path.isEmpty else { return nil }
        var options = MeshResource.ShapeExtrusionOptions()
        options.extrusionMethod = .linear(depth: 0.001)
        // Letters are drawn with strokes that overlap; as one outline they keep no holes there.
        return (try? MeshResource(extruding: Path(path.normalized(using: .winding)), extrusionOptions: options)).map(Face.outline)
    }

    // MARK: Shapes and icons

    static func shape(_ shape: SceneShape) -> MeshResource {
        if let made = shapes[shape] { return made }
        let outline = shape.outline
        let count = UInt32(outline.count)
        var corners = outline
        var triangles: [UInt32] = []
        if shape == .ring {
            corners += outline.map { $0 * 0.72 }
            for i in 0..<count {
                let next = (i + 1) % count
                triangles += [i, next, count + next, i, count + next, count + i]
            }
        } else {
            corners.append(.zero)
            for i in 0..<count { triangles += [i, (i + 1) % count, count] }
        }
        var descriptor = MeshDescriptor(name: shape.rawValue)
        descriptor.positions = MeshBuffers.Positions(corners.map { SIMD3($0, 0) })
        descriptor.normals = MeshBuffers.Normals(corners.map { _ in SIMD3<Float>(0, 0, 1) })
        descriptor.primitives = .triangles(triangles)
        let mesh = (try? MeshResource.generate(from: [descriptor])) ?? quad
        shapes[shape] = mesh
        return mesh
    }

    /// An SF Symbol as a mask, and its size in a box one unit high and wide.
    static func icon(_ name: String) -> (texture: TextureResource, size: SIMD2<Float>)? {
        if let made = icons[name] { return made }
        guard let symbol = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 400, weight: .medium))?
            .withTintColor(.white, renderingMode: .alwaysOriginal) else { return nil }
        // A clear edge all round, so the picture's border never shows.
        let edge: CGFloat = 8
        let size = CGSize(width: symbol.size.width + 2 * edge, height: symbol.size.height + 2 * edge)
        let picture = image(size, scale: 1) { context in
            UIGraphicsPushContext(context)
            symbol.draw(at: CGPoint(x: edge, y: edge))
            UIGraphicsPopContext()
        }
        guard let texture = texture(picture, semantic: .color) else { return nil }
        let longest = Float(max(symbol.size.width, symbol.size.height))
        let made = (texture, SIMD2(Float(size.width), Float(size.height)) / longest)
        icons[name] = made
        return made
    }

    private static func image(_ size: CGSize, scale: CGFloat, draw: (CGContext) -> Void) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { draw($0.cgContext) }.cgImage
    }

    private static func texture(_ image: CGImage?, semantic: TextureResource.Semantic) -> TextureResource? {
        guard let image else { return nil }
        return try? TextureResource(image: image, options: .init(semantic: semantic, mipmapsMode: .allocateAndGenerateAll))
    }

    // MARK: Materials

    static func material(_ color: SceneColor, opacity: Float) -> UnlitMaterial {
        var material = UnlitMaterial(applyPostProcessToneMap: false)
        material.color = .init(tint: color.uiColor)
        if opacity < 1 { material.blending = .transparent(opacity: .init(scale: opacity)) }
        return material
    }

    /// A picture's own colors times `color`, and its own transparency times `opacity`.
    static func material(_ picture: TextureResource, color: SceneColor?, opacity: Float) -> UnlitMaterial {
        var material = UnlitMaterial(applyPostProcessToneMap: false)
        material.color = .init(tint: color?.uiColor ?? .white, texture: .init(picture))
        material.blending = .transparent(opacity: .init(scale: opacity, texture: .init(picture)))
        return material
    }
}
