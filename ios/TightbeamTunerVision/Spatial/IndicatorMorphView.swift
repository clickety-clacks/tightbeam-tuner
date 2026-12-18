import SwiftUI

/// An outline between an indicator's pointer flag (`progress` 0) and a window's rounded rectangle
/// (`progress` 1). The flag's point shortens to nothing and its sharp corners round, while its
/// rounded end opens out into the window's two corners on that side.
struct IndicatorMorphShape: Shape {
    var progress: CGFloat
    var pointsLeft: Bool
    /// The flag's point length at `progress` 0, in the shape's own points.
    var pointLength: CGFloat
    /// The window's corner radius at `progress` 1.
    var cornerRadius: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let p = min(max(progress, 0), 1)
        let half = min(rect.height, rect.width) / 2
        let roundRadius = min(half + (cornerRadius - half) * p, half)
        let pointRadius = min(cornerRadius * p, half)
        let point = min(pointLength * (1 - p), max(rect.width - roundRadius, 0))
        // Drawn pointing left; mirrored for a flag pointing right.
        let tip = CGPoint(x: rect.minX, y: rect.midY)
        let pointTop = CGPoint(x: rect.minX + point, y: rect.minY)
        let pointBottom = CGPoint(x: rect.minX + point, y: rect.maxY)
        let roundTop = CGPoint(x: rect.maxX, y: rect.minY)
        let roundBottom = CGPoint(x: rect.maxX, y: rect.maxY)
        var path = Path()
        path.move(to: tip)
        path.addArc(tangent1End: pointTop, tangent2End: roundTop, radius: pointRadius)
        path.addArc(tangent1End: roundTop, tangent2End: roundBottom, radius: roundRadius)
        path.addArc(tangent1End: roundBottom, tangent2End: pointBottom, radius: roundRadius)
        path.addArc(tangent1End: pointBottom, tangent2End: tip, radius: pointRadius)
        path.closeSubpath()
        guard !pointsLeft else { return path }
        return path.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: rect.minX + rect.maxX, ty: 0))
    }
}

/// What a window looks like while it comes out of its indicator, drawn at the window's own size
/// (the window entity is scaled down to the flag's width at the start): the window's content
/// inside the morphing outline, under the flag's dark fill, edge and name, which fade out as
/// the window grows.
struct IndicatorMorphFrame<Content: View>: View {
    let progress: Float
    let flagSize: CGSize
    let windowSize: CGSize
    let pointsLeft: Bool
    let name: String
    let accent: Color
    let cornerRadius: CGFloat
    /// Off once the window is simply a window: the flag is gone and nothing else changes.
    let isMorphing: Bool
    let content: Content

    init(
        progress: Float,
        flagSize: CGSize,
        windowSize: CGSize,
        pointsLeft: Bool,
        name: String,
        accent: Color,
        cornerRadius: CGFloat,
        isMorphing: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.progress = progress
        self.flagSize = flagSize
        self.windowSize = windowSize
        self.pointsLeft = pointsLeft
        self.name = name
        self.accent = accent
        self.cornerRadius = cornerRadius
        self.isMorphing = isMorphing
        self.content = content()
    }

    /// Flag points per window point at the start of the morph.
    private var flagScale: CGFloat {
        flagSize.width > 0 ? windowSize.width / flagSize.width : 1
    }

    var body: some View {
        let outline = IndicatorWindowMorph.outlineSize(progress, flag: flagSize, window: windowSize)
        let shape = IndicatorMorphShape(
            progress: CGFloat(progress),
            pointsLeft: pointsLeft,
            pointLength: PeripheralIndicatorBubble.pointLength * flagScale,
            cornerRadius: cornerRadius
        )
        let flagOpacity = Double(IndicatorWindowMorph.flagOpacity(progress))
        // The content stays the same view throughout, so a chat is never reloaded by a carry.
        ZStack {
            content
                .frame(width: windowSize.width, height: windowSize.height)
                .opacity(Double(IndicatorWindowMorph.contentOpacity(progress)))
                .clipShape(isMorphing
                    ? AnyShape(shape.size(outline).offset(
                        x: (windowSize.width - outline.width) / 2,
                        y: (windowSize.height - outline.height) / 2
                    ))
                    : AnyShape(Rectangle()))
            if isMorphing {
                flagLayer(shape: shape, outline: outline, opacity: flagOpacity)
            }
        }
        .frame(width: windowSize.width, height: windowSize.height)
    }

    private func flagLayer(shape: IndicatorMorphShape, outline: CGSize, opacity: Double) -> some View {
            ZStack {
                shape.fill(Color.black.opacity(0.62))
                shape.stroke(accent.opacity(0.75), lineWidth: 1.25 * flagScale)
                // Where the indicator's name sits on its flag: the point side leaves room for the
                // point, the rounded side follows its curve.
                Text(name)
                    .font(.system(size: 17 * flagScale, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .offset(x: (pointsLeft ? 1 : -1) * (PeripheralIndicatorBubble.pointLength + 4 - 14) / 2 * flagScale)
            }
            .frame(width: outline.width, height: outline.height)
            .opacity(opacity)
            .allowsHitTesting(false)
    }
}
