import simd

/// How wide a line is drawn.
public enum LineThickness: Sendable, Equatable {
    /// A real width: the line looks thinner farther away.
    case meters(Float)
    /// A width in radians of view: the line looks equally thin near and far.
    case angle(Float)
}

/// How a line looks.
public struct LineStyle: Sendable, Equatable {
    /// Linear RGB.
    public var color: SIMD3<Float>
    public var thickness: LineThickness
    /// 0 is invisible, 1 is solid.
    public var opacity: Float
    /// 0 is a crisp edge, 1 fades all the way from the center line to the edge.
    public var softness: Float
    /// Strength of the light around the line. 0 is none.
    public var glow: Float

    public init(color: SIMD3<Float> = [1, 1, 1], thickness: LineThickness = .meters(0.002),
                opacity: Float = 1, softness: Float = 0, glow: Float = 0) {
        self.color = color
        self.thickness = thickness
        self.opacity = opacity
        self.softness = softness
        self.glow = glow
    }
}
