import simd

/// Writes a RealityKit shader graph as USD text.
///
/// visionOS has no custom Metal materials, so the line shader is a `ShaderGraphMaterial`.
/// Building the graph from Swift expressions keeps the shader readable as ordinary math:
/// each operator below adds one node and returns its output.
final class ShaderGraph {
    enum Kind: String {
        case float, vector2, vector3, vector4, color3, integer, matrix44

        var usd: String {
            switch self {
            case .float: "float"
            case .vector2: "float2"
            case .vector3: "float3"
            case .vector4: "float4"
            case .color3: "color3f"
            case .integer: "int"
            case .matrix44: "matrix4d"
            }
        }
    }

    /// An output of a node, a material input, or a constant.
    struct Value {
        fileprivate let graph: ShaderGraph?
        fileprivate let text: String
        let kind: Kind
        fileprivate let connected: Bool

        fileprivate static func constant(_ text: String, _ kind: Kind) -> Value {
            Value(graph: nil, text: text, kind: kind, connected: false)
        }
    }

    let materialName: String
    private var body: [String] = []
    private var inputs: [String] = []
    private var count = 0
    private var surfaceOutput: String?
    private var vertexOutput: String?

    init(materialName: String) {
        self.materialName = materialName
    }

    private var root: String { "/Root/\(materialName)" }

    /// A value the app can set on the material at run time.
    func input(_ name: String, _ kind: Kind, default text: String) -> Value {
        inputs.append("        \(kind.usd) inputs:\(name) = \(text)")
        return Value(graph: self, text: "<\(root).inputs:\(name)>", kind: kind, connected: true)
    }

    /// Adds a node and returns its output.
    func node(_ id: String, _ kind: Kind, _ arguments: [(String, Value)] = [],
              strings: [(String, String)] = [], integers: [(String, Int)] = [],
              output: String = "out") -> Value {
        nodeOutputs(id, arguments, strings: strings, integers: integers, outputs: [(output, kind)])[0]
    }

    func nodeOutputs(_ id: String, _ arguments: [(String, Value)] = [],
                     strings: [(String, String)] = [], integers: [(String, Int)] = [],
                     outputs: [(String, Kind)]) -> [Value] {
        count += 1
        let name = "n\(count)"
        var lines = ["        def Shader \"\(name)\"", "        {",
                     "            uniform token info:id = \"\(id)\""]
        for (label, value) in arguments { lines.append(assign(label, value)) }
        for (label, value) in strings {
            lines.append("            string inputs:\(label) = \"\(value)\"")
        }
        for (label, value) in integers {
            lines.append("            int inputs:\(label) = \(value)")
        }
        for (label, kind) in outputs {
            lines.append("            \(kind.usd) outputs:\(label)")
        }
        lines.append("        }")
        body.append(lines.joined(separator: "\n"))
        return outputs.map { Value(graph: self, text: "<\(root)/\(name).outputs:\($0.0)>", kind: $0.1, connected: true) }
    }

    private func assign(_ label: String, _ value: Value, as kind: Kind? = nil) -> String {
        "            \((kind ?? value.kind).usd) inputs:\(label)\(value.connected ? ".connect" : "") = \(value.text)"
    }

    /// Ends the surface stage with an unlit color and coverage.
    func setUnlitSurface(color: Value, opacity: Value, opacityThreshold: Float = 0, premultiplied: Bool) {
        count += 1
        let name = "surface\(count)"
        var lines = [
            "        def Shader \"\(name)\"", "        {",
            "            uniform token info:id = \"ND_realitykit_unlit_surfaceshader\"",
            "            bool inputs:applyPostProcessToneMap = 0",
            "            bool inputs:hasPremultipliedAlpha = \(premultiplied ? 1 : 0)",
            assign("color", color, as: .color3), assign("opacity", opacity),
        ]
        if opacityThreshold > 0 { lines.append("            float inputs:opacityThreshold = \(opacityThreshold)") }
        lines += ["            token outputs:out", "        }"]
        body.append(lines.joined(separator: "\n"))
        surfaceOutput = "<\(root)/\(name).outputs:out>"
    }

    /// Ends the vertex stage. `values` are passed on to the surface stage as `uv2`...`uv7`.
    func setGeometryModifier(offset: Value, uv0: Value? = nil, uv1: Value? = nil, values: [Value?]) {
        count += 1
        let name = "vertex\(count)"
        var lines = ["        def Shader \"\(name)\"", "        {",
                     "            uniform token info:id = \"ND_realitykit_geometrymodifier_2_0_vertexshader\"",
                     assign("modelPositionOffset", offset)]
        if let uv0 { lines.append(assign("uv0", uv0)) }
        if let uv1 { lines.append(assign("uv1", uv1)) }
        for (i, value) in values.enumerated() {
            if let value { lines.append(assign("uv\(i + 2)", value)) }
        }
        lines.append("            token outputs:out")
        lines.append("        }")
        body.append(lines.joined(separator: "\n"))
        vertexOutput = "<\(root)/\(name).outputs:out>"
    }

    /// The finished material as USD text.
    func usda() -> String {
        var text = """
        #usda 1.0
        (
            defaultPrim = "Root"
            metersPerUnit = 1
            upAxis = "Y"
        )

        def Xform "Root"
        {
            def Material "\(materialName)"
            {

        """
        text += inputs.joined(separator: "\n") + "\n"
        if let surfaceOutput { text += "        token outputs:mtlx:surface.connect = \(surfaceOutput)\n" }
        if let vertexOutput { text += "        token outputs:realitykit:vertex.connect = \(vertexOutput)\n" }
        text += "\n" + body.joined(separator: "\n\n") + "\n    }\n}\n"
        return text
    }

    // MARK: Inputs from the scene

    func cameraPosition() -> Value {
        node("ND_realitykit_cameraposition_vector3", .vector3, strings: [("space", "world")])
    }
    func position(space: String) -> Value {
        node("ND_position_vector3", .vector3, strings: [("space", space)])
    }
    func texcoord2(_ index: Int) -> Value {
        node("ND_texcoord_vector2", .vector2, integers: [("index", index)])
    }
    func texcoord4(_ index: Int) -> Value {
        node("ND_texcoord_vector4", .vector4, integers: [("index", index)])
    }
    func vertexModelToWorld() -> Value {
        node("ND_realitykit_geometry_modifier_model_to_world", .matrix44, output: "modelToWorld")
    }
    func vertexWorldToModel() -> Value {
        node("ND_realitykit_geometry_modifier_world_to_model", .matrix44, output: "worldToModel")
    }
    func surfaceModelToWorld() -> Value {
        node("ND_realitykit_surface_model_to_world", .matrix44, output: "modelToWorld")
    }
}

typealias SG = ShaderGraph.Value

extension ShaderGraph.Value {
    init(_ x: Float) { self = .constant("\(x)", .float) }
    init(_ v: SIMD3<Float>) { self = .constant("(\(v.x), \(v.y), \(v.z))", .vector3) }
    init(_ v: SIMD4<Float>) { self = .constant("(\(v.x), \(v.y), \(v.z), \(v.w))", .vector4) }

    var x: SG { parts()[0] }
    var y: SG { parts()[1] }
    var z: SG { parts()[2] }
    var w: SG { parts()[3] }

    func parts() -> [SG] {
        switch kind {
        case .vector2: g.nodeOutputs("ND_separate2_vector2", [("in", self)], outputs: [("outx", .float), ("outy", .float)])
        case .vector3: g.nodeOutputs("ND_separate3_vector3", [("in", self)],
                                     outputs: [("outx", .float), ("outy", .float), ("outz", .float)])
        case .vector4: g.nodeOutputs("ND_separate4_vector4", [("in", self)],
                                     outputs: [("outx", .float), ("outy", .float), ("outz", .float), ("outw", .float)])
        default: fatalError("no parts")
        }
    }

    /// The first three parts of a four-part value.
    var xyz: SG {
        let p = parts()
        return vec3(p[0], p[1], p[2])
    }

    fileprivate var g: ShaderGraph {
        guard let graph else { fatalError("a constant cannot start a shader expression") }
        return graph
    }
}

private func graph(_ a: SG, _ b: SG) -> ShaderGraph { a.graph ?? b.g }

private func binary(_ op: String, _ a: SG, _ b: SG) -> SG {
    let g = graph(a, b)
    if a.kind == b.kind { return g.node("ND_\(op)_\(a.kind.rawValue)", a.kind, [("in1", a), ("in2", b)]) }
    if b.kind == .float { return g.node("ND_\(op)_\(a.kind.rawValue)FA", a.kind, [("in1", a), ("in2", b)]) }
    fatalError("mismatched kinds in \(op)")
}

func + (a: SG, b: SG) -> SG { binary("add", a, b) }
func - (a: SG, b: SG) -> SG { binary("subtract", a, b) }
func * (a: SG, b: SG) -> SG { a.kind == .float && b.kind != .float ? binary("multiply", b, a) : binary("multiply", a, b) }
func / (a: SG, b: SG) -> SG { binary("divide", a, b) }
func + (a: SG, b: Float) -> SG { a + SG(b) }
func - (a: SG, b: Float) -> SG { a - SG(b) }
func * (a: SG, b: Float) -> SG { a * SG(b) }
func / (a: SG, b: Float) -> SG { a / SG(b) }
func - (a: Float, b: SG) -> SG { SG(a) - b }
func / (a: Float, b: SG) -> SG { SG(a) / b }
prefix func - (a: SG) -> SG { a * -1 }

func dot(_ a: SG, _ b: SG) -> SG { graph(a, b).node("ND_dotproduct_\(a.kind.rawValue)", .float, [("in1", a), ("in2", b)]) }
func cross(_ a: SG, _ b: SG) -> SG { graph(a, b).node("ND_crossproduct_vector3", .vector3, [("in1", a), ("in2", b)]) }
func length(_ a: SG) -> SG { a.g.node("ND_magnitude_\(a.kind.rawValue)", .float, [("in", a)]) }
func sqrt(_ a: SG) -> SG { a.g.node("ND_sqrt_float", .float, [("in", a)]) }
func abs(_ a: SG) -> SG { a.g.node("ND_absval_\(a.kind.rawValue)", a.kind, [("in", a)]) }
func floor(_ a: SG) -> SG { a.g.node("ND_floor_\(a.kind.rawValue)", a.kind, [("in", a)]) }
func min(_ a: SG, _ b: SG) -> SG { binary("min", a, b) }
func max(_ a: SG, _ b: SG) -> SG { binary("max", a, b) }
func min(_ a: SG, _ b: Float) -> SG { min(a, SG(b)) }
func max(_ a: SG, _ b: Float) -> SG { max(a, SG(b)) }
func clamp(_ a: SG, _ low: SG, _ high: SG) -> SG {
    a.g.node("ND_clamp_float", .float, [("in", a), ("low", low), ("high", high)])
}
func saturate(_ a: SG) -> SG { clamp(a, SG(0), SG(1)) }
func smoothstep(_ low: SG, _ high: SG, _ a: SG) -> SG {
    a.g.node("ND_smoothstep_float", .float, [("in", a), ("low", low), ("high", high)])
}
/// `a > b ? yes : no`
func select(_ a: SG, greaterThan b: SG, _ yes: SG, _ no: SG) -> SG {
    let g = a.graph ?? b.graph ?? yes.graph ?? no.g
    let kind = yes.kind
    return g.node("ND_ifgreater_\(kind.rawValue)", kind, [("value1", a), ("value2", b), ("in1", yes), ("in2", no)])
}
/// `a >= b ? yes : no`
func select(_ a: SG, atLeast b: SG, _ yes: SG, _ no: SG) -> SG {
    let g = a.graph ?? b.graph ?? yes.graph ?? no.g
    let kind = yes.kind
    return g.node("ND_ifgreatereq_\(kind.rawValue)", kind, [("value1", a), ("value2", b), ("in1", yes), ("in2", no)])
}
func vec2(_ x: SG, _ y: SG) -> SG {
    (x.graph ?? y.g).node("ND_combine2_vector2", .vector2, [("in1", x), ("in2", y)])
}
func vec3(_ x: SG, _ y: SG, _ z: SG) -> SG {
    (x.graph ?? y.graph ?? z.g).node("ND_combine3_vector3", .vector3, [("in1", x), ("in2", y), ("in3", z)])
}
func vec4(_ x: SG, _ y: SG, _ z: SG, _ w: SG) -> SG {
    (x.graph ?? y.graph ?? z.graph ?? w.g).node("ND_combine4_vector4", .vector4,
                                                 [("in1", x), ("in2", y), ("in3", z), ("in4", w)])
}
func vec4(_ v: SG, _ w: SG) -> SG {
    let p = v.parts()
    return vec4(p[0], p[1], p[2], w)
}
func color(_ v: SG) -> SG { v.g.node("ND_convert_vector3_color3", .color3, [("in", v)]) }
/// Moves a point through a 4x4 transform.
func transformPoint(_ matrix: SG, _ point: SG) -> SG {
    point.g.node("ND_transformmatrix_vector3M4", .vector3, [("in", point), ("mat", matrix)])
}
func ddx(_ a: SG) -> SG { a.g.node("ND_MTL_dfdx_\(a.kind.rawValue)", a.kind, [("p", a)]) }
func ddy(_ a: SG) -> SG { a.g.node("ND_MTL_dfdy_\(a.kind.rawValue)", a.kind, [("p", a)]) }
/// A unit vector, or zero when the input is too short to have a direction.
func safeNormalize(_ a: SG, floor: Float = 1e-20) -> SG {
    a / sqrt(max(dot(a, a), floor))
}

func exp(_ a: SG) -> SG { a.g.node("ND_exp_float", .float, [("in", a)]) }
