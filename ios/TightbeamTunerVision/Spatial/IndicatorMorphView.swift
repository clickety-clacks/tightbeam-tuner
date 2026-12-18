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
struct IndicatorMorphFrame<Outline: Shape, Look: View, Content: View>: View {
    let progress: Float
    let flagSize: CGSize
    let windowSize: CGSize
    /// Off once the window is simply a window: the flag is gone and nothing else changes.
    let isMorphing: Bool
    /// The morphing outline, given the window's points for each of the flag's at the start.
    let outline: (CGFloat) -> Outline
    /// What the flag shows inside that outline, at the same scale.
    let look: (Outline, CGFloat) -> Look
    let content: Content

    init(
        progress: Float,
        flagSize: CGSize,
        windowSize: CGSize,
        isMorphing: Bool = true,
        outline: @escaping (CGFloat) -> Outline,
        @ViewBuilder look: @escaping (Outline, CGFloat) -> Look,
        @ViewBuilder content: () -> Content
    ) {
        self.progress = progress
        self.flagSize = flagSize
        self.windowSize = windowSize
        self.isMorphing = isMorphing
        self.outline = outline
        self.look = look
        self.content = content()
    }

    /// Flag points per window point at the start of the morph.
    private var flagScale: CGFloat {
        flagSize.width > 0 ? windowSize.width / flagSize.width : 1
    }

    var body: some View {
        let size = IndicatorWindowMorph.outlineSize(progress, flag: flagSize, window: windowSize)
        let shape = outline(flagScale)
        // The content stays the same view throughout, so a chat or page is never reloaded by a carry.
        ZStack {
            content
                .frame(width: windowSize.width, height: windowSize.height)
                .opacity(Double(IndicatorWindowMorph.contentOpacity(progress)))
                .clipShape(isMorphing
                    ? AnyShape(shape.size(size).offset(
                        x: (windowSize.width - size.width) / 2,
                        y: (windowSize.height - size.height) / 2
                    ))
                    : AnyShape(Rectangle()))
            if isMorphing {
                ZStack { look(shape, flagScale) }
                    .frame(width: size.width, height: size.height)
                    .opacity(Double(IndicatorWindowMorph.flagOpacity(progress)))
                    .allowsHitTesting(false)
            }
        }
        .frame(width: windowSize.width, height: windowSize.height)
    }
}

extension IndicatorMorphFrame where Outline == IndicatorMorphShape, Look == PointerFlagMorphLook {
    /// A chat window growing out of its pointer flag.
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
        self.init(
            progress: progress,
            flagSize: flagSize,
            windowSize: windowSize,
            isMorphing: isMorphing,
            outline: { scale in
                IndicatorMorphShape(
                    progress: CGFloat(progress),
                    pointsLeft: pointsLeft,
                    pointLength: PeripheralIndicatorBubble.pointLength * scale,
                    cornerRadius: cornerRadius
                )
            },
            look: { shape, scale in
                PointerFlagMorphLook(shape: shape, scale: scale, name: name, accent: accent)
            },
            content: content
        )
    }
}

/// A pointer flag's fill, edge and name, drawn `scale` times its size.
struct PointerFlagMorphLook: View {
    let shape: IndicatorMorphShape
    let scale: CGFloat
    let name: String
    let accent: Color

    var body: some View {
        ZStack {
            shape.fill(Color.black.opacity(0.62))
            shape.stroke(accent.opacity(0.75), lineWidth: 1.25 * scale)
            // Where the indicator's name sits on its flag: the point side leaves room for the
            // point, the rounded side follows its curve.
            Text(name)
                .font(.system(size: 17 * scale, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .offset(x: (shape.pointsLeft ? 1 : -1) * (PeripheralIndicatorBubble.pointLength + 4 - 14) / 2 * scale)
        }
    }
}
