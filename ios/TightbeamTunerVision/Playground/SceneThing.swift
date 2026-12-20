import Foundation
import Lines3D
import UIKit
import simd

/// One thing in a scene, as its script describes it now. `docs/scenes.md` is the format.
struct SceneThing: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case line(LineCurve, LineStyle)
        case shape(SceneShape)
        /// An SF Symbols name.
        case icon(String)
        case text(String)
        /// Text that runs along the line with this ID.
        case textAlong(String, line: String)
    }

    var kind: Kind
    var at: SIMD3<Double>
    /// A shape's or icon's height, or the size of text, in meters.
    var size: Float
    var color: SceneColor
    var opacity: Float
    var isGrabbable: Bool

    struct Problem: Error, CustomStringConvertible {
        var description: String
        init(_ description: String) { self.description = description }
    }

    init(_ value: Any) throws {
        guard let fields = value as? [String: Any] else { throw Problem("a thing is an object such as { shape: 'circle', at: [0, 0, 0], size: 0.02 }") }

        func number(_ name: String) throws -> Float? {
            guard let value = fields[name] else { return nil }
            guard let number = value as? NSNumber else { throw Problem("`\(name)` is not a number") }
            return number.floatValue
        }
        func points(_ name: String, of value: Any?) throws -> [SIMD3<Float>] {
            guard let list = value as? [Any] else { throw Problem("needs `\(name)`, a list of [x, y, z] points") }
            return try list.map { item in
                guard let point = Self.point(item) else { throw Problem("a point in `\(name)` is not [x, y, z] in numbers") }
                return SIMD3<Float>(point)
            }
        }
        func point(_ name: String) throws -> SIMD3<Float> {
            guard let point = Self.point(fields[name]) else { throw Problem("needs `\(name)`, [x, y, z] in numbers") }
            return SIMD3<Float>(point)
        }
        func words(_ name: String) throws -> String? {
            guard let value = fields[name] else { return nil }
            if let text = value as? String { return text }
            if let number = value as? NSNumber { return number.stringValue }
            throw Problem("`\(name)` is not text")
        }

        color = try words("color").map { try SceneColor($0) } ?? SceneColor(red: 1, green: 1, blue: 1)
        opacity = try number("opacity") ?? 1
        size = try number("size") ?? 0.02
        isGrabbable = fields["grab"] as? Bool ?? false

        var needsPlace = true
        if let line = try words("line") {
            needsPlace = false
            let curve: LineCurve
            let closed = fields["closed"] as? Bool ?? false
            switch line {
            case "straight": curve = .segments(try points("points", of: fields["points"]), closed: closed)
            case "smooth": curve = .smooth(through: try points("points", of: fields["points"]), closed: closed)
            case "bezier":
                guard let spans = fields["spans"] as? [Any] else { throw Problem("needs `spans`, a list of spans of four points") }
                curve = .bezier(try spans.map { span in
                    let p = try points("spans", of: span)
                    guard p.count == 4 else { throw Problem("a span in `spans` has \(p.count) points, not four") }
                    return CubicBezier(p[0], p[1], p[2], p[3])
                })
            case "arc":
                guard let angle = try number("angle") else { throw Problem("needs `angle`, in degrees") }
                curve = .arc(center: try point("center"), axis: try point("axis"), start: try point("start"), angle: angle * .pi / 180)
            default: throw Problem("`line` is '\(line)'; it can be 'straight', 'smooth', 'bezier' or 'arc'")
            }
            let thickness: LineThickness = if let degrees = try number("widthAngle") {
                .angle(degrees * .pi / 180)
            } else {
                .meters(try number("width") ?? 0.002)
            }
            kind = .line(curve, LineStyle(
                color: color.linear, thickness: thickness, opacity: opacity,
                softness: try number("softness") ?? 0, glow: try number("glow") ?? 0
            ))
        } else if let name = try words("shape") {
            guard let shape = SceneShape(rawValue: name) else {
                throw Problem("`shape` is '\(name)'; it can be " + SceneShape.allCases.map { "'\($0.rawValue)'" }.joined(separator: ", "))
            }
            kind = .shape(shape)
        } else if let name = try words("icon") {
            guard UIImage(systemName: name) != nil else { throw Problem("SF Symbols has no icon named '\(name)'") }
            kind = .icon(name)
        } else if let text = try words("text") {
            if let line = try words("along") {
                needsPlace = false
                kind = .textAlong(text, line: line)
            } else {
                kind = .text(text)
            }
        } else {
            throw Problem("needs one of `line`, `shape`, `icon` or `text`")
        }

        if let place = fields["at"] {
            guard let point = Self.point(place) else { throw Problem("`at` is not [x, y, z] in numbers") }
            at = point
        } else if needsPlace {
            throw Problem("needs `at`, [x, y, z]")
        } else {
            at = .zero
        }
    }

    static func point(_ value: Any?) -> SIMD3<Double>? {
        guard let list = value as? [Any], list.count == 3 else { return nil }
        let numbers = list.compactMap { ($0 as? NSNumber)?.doubleValue }
        return numbers.count == 3 ? SIMD3(numbers[0], numbers[1], numbers[2]) : nil
    }
}

enum SceneShape: String, CaseIterable, Sendable {
    case circle, ring, square, triangle, diamond, pentagon, hexagon, star

    /// The outline around the center, in a box one unit wide and high.
    var outline: [SIMD2<Float>] {
        func polygon(_ corners: Int, radius: (Int) -> Float = { _ in 0.5 }) -> [SIMD2<Float>] {
            (0..<corners).map { index in
                let angle = Float.pi / 2 + 2 * .pi * Float(index) / Float(corners)
                return SIMD2(cos(angle), sin(angle)) * radius(index)
            }
        }
        return switch self {
        case .circle, .ring: polygon(64)
        case .square: [SIMD2(0.5, 0.5), SIMD2(-0.5, 0.5), SIMD2(-0.5, -0.5), SIMD2(0.5, -0.5)]
        case .triangle: polygon(3)
        case .diamond: polygon(4)
        case .pentagon: polygon(5)
        case .hexagon: polygon(6)
        case .star: polygon(10) { $0.isMultiple(of: 2) ? 0.5 : 0.2 }
        }
    }
}

/// A color as a script writes it, '#rgb', '#rrggbb' or a common name, in sRGB.
struct SceneColor: Equatable, Sendable {
    var red: Float
    var green: Float
    var blue: Float

    init(red: Float, green: Float, blue: Float) {
        (self.red, self.green, self.blue) = (red, green, blue)
    }

    init(_ text: String) throws {
        let names = [
            "white": "#ffffff", "black": "#000000", "gray": "#808080", "grey": "#808080", "red": "#ff3b30",
            "orange": "#ff9500", "yellow": "#ffcc00", "green": "#34c759", "cyan": "#32ade6", "blue": "#007aff",
            "purple": "#af52de", "pink": "#ff2d55",
        ]
        let written = text.lowercased()
        var digits = (names[written] ?? written).drop { $0 == "#" }.map(String.init)
        if digits.count == 3 { digits = digits.flatMap { [$0, $0] } }
        guard digits.count == 6, let value = UInt32(digits.joined(), radix: 16) else {
            throw SceneThing.Problem("`color` is '\(text)'; write it as '#ffb347'")
        }
        self.init(red: Float(value >> 16) / 255, green: Float(value >> 8 & 255) / 255, blue: Float(value & 255) / 255)
    }

    var uiColor: UIColor { UIColor(red: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: 1) }

    var linear: SIMD3<Float> {
        func linear(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return SIMD3(linear(red), linear(green), linear(blue))
    }
}
