import SwiftUI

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

extension IndicatorMorphFrame where Outline == PointerFlagShape, Look == PointerFlagMorphLook {
    /// A chat window growing out of its pointer flag.
    init(
        progress: Float,
        flagSize: CGSize,
        windowSize: CGSize,
        direction: SIMD2<Float>,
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
                PointerFlagShape(direction: direction, progress: CGFloat(progress), scale: scale, cornerRadius: cornerRadius)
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
    let shape: PointerFlagShape
    let scale: CGFloat
    let name: String
    let accent: Color

    var body: some View {
        ZStack {
            shape.fill(Color.black.opacity(0.62))
            shape.stroke(accent.opacity(0.75), lineWidth: 1.25 * scale)
            Text(name)
                .font(.system(size: 17 * scale, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
    }
}
