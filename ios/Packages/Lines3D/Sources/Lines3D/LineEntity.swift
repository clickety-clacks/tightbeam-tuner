import RealityKit

/// A line in a RealityKit scene. Set `curve` or `style` at any time, as often as every frame.
@MainActor
public final class LineEntity: Entity {
    public var curve: LineCurve
    public var style: LineStyle

    public init(curve: LineCurve, style: LineStyle = LineStyle()) {
        self.curve = curve
        self.style = style
        super.init()
    }

    public required convenience init() {
        self.init(curve: .segments([]))
    }
}
