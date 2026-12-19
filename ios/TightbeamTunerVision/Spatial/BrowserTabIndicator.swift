import SwiftUI

/// How a browser window's off-screen indicator looks, in one place so it is easy to change.
enum BrowserTabLook {
    static let edge = Color(red: 0.70, green: 0.80, blue: 0.92)
    static let edgeWidth: CGFloat = 1.5
    static let tint = Color(red: 0.36, green: 0.46, blue: 0.60).opacity(0.35)
    static let topRadius: CGFloat = 12
    /// How far the tab's feet flare out at its bottom edge.
    static let flare: CGFloat = 8
    static let iconSize: CGFloat = 20
    static let progressHeight: CGFloat = 2.5
}

/// A browser tab: rounded at the top, its sides flaring out into its bottom edge, with a point toward
/// the window at any angle. As `progress` goes to 1 the point draws in, and the feet draw in and round
/// under, until it is a window's rounded rectangle.
struct BrowserTabShape: PointedOutline {
    var direction: SIMD2<Float>
    var progress: CGFloat = 0
    /// The shape's points for each of the tab's own.
    var scale: CGFloat = 1
    /// The window's corner radius at `progress` 1.
    var cornerRadius: CGFloat = 0

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in bounds: CGRect) -> Path {
        let rect = bounds.insetBy(dx: pointLength, dy: pointLength)
        guard rect.width > 0, rect.height > 0 else { return Path() }
        let p = min(max(progress, 0), 1)
        let half = min(rect.width, rect.height) / 2
        func between(_ tab: CGFloat, _ window: CGFloat) -> CGFloat { tab * scale * (1 - p) + window * p }
        let top = min(between(BrowserTabLook.topRadius, cornerRadius), half)
        // Outward at first, then inward: the window's bottom corners.
        let foot = min(max(between(BrowserTabLook.flare, -cornerRadius), -half), half)
        let left = rect.minX + max(foot, 0)
        let right = rect.maxX - max(foot, 0)
        let rise = rect.maxY - abs(foot)

        var path = Path()
        path.move(to: CGPoint(x: left - foot, y: rect.maxY))
        if foot >= 0 {
            path.addQuadCurve(to: CGPoint(x: left, y: rise), control: CGPoint(x: left, y: rect.maxY))
        } else {
            path.addArc(tangent1End: CGPoint(x: left, y: rect.maxY), tangent2End: CGPoint(x: left, y: rise), radius: -foot)
        }
        path.addArc(tangent1End: CGPoint(x: left, y: rect.minY), tangent2End: CGPoint(x: right, y: rect.minY), radius: top)
        path.addArc(tangent1End: CGPoint(x: right, y: rect.minY), tangent2End: CGPoint(x: right, y: rise), radius: top)
        path.addLine(to: CGPoint(x: right, y: rise))
        if foot >= 0 {
            path.addQuadCurve(to: CGPoint(x: right + foot, y: rect.maxY), control: CGPoint(x: right, y: rect.maxY))
        } else {
            path.addArc(tangent1End: CGPoint(x: right, y: rect.maxY), tangent2End: CGPoint(x: right + foot, y: rect.maxY), radius: -foot)
        }
        path.closeSubpath()
        return pointed(path, filling: rect, like: RoundedBox(
            half: SIMD2(Float(right - left), Float(rect.height)) / 2, radius: Float(top)
        ))
    }
}

/// The tab's frosted blue-grey face and its outline, with a thin line along its bottom edge while
/// the page loads.
struct BrowserTabBackground: View {
    let page: BrowserPage
    let shape: BrowserTabShape

    var body: some View {
        ZStack {
            shape.fill(.ultraThinMaterial)
            shape.fill(BrowserTabLook.tint)
            GeometryReader { geometry in
                Rectangle()
                    .fill(.white)
                    .frame(
                        width: geometry.size.width * page.loadProgress,
                        height: BrowserTabLook.progressHeight * shape.scale
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .animation(.smooth, value: page.loadProgress)
            }
            .padding(shape.pointLength)
            .clipShape(shape)
            .opacity(page.isLoading ? 1 : 0)
            .animation(.smooth, value: page.isLoading)
            shape.stroke(BrowserTabLook.edge.opacity(0.9), lineWidth: BrowserTabLook.edgeWidth * shape.scale)
        }
    }
}

/// The site's icon and name, as they sit on a tab drawn `scale` times its size.
struct BrowserTabLabel: View {
    let page: BrowserPage
    var scale: CGFloat = 1

    var body: some View {
        HStack(spacing: 8 * scale) {
            BrowserSiteIcon(page: page, size: BrowserTabLook.iconSize * scale)
            Text(page.siteName)
                .font(.system(size: 17 * scale, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 190 * scale)
                .fixedSize(horizontal: true, vertical: false)
        }
    }
}

/// A browser tab at the edge of view naming an off-screen browser window's site. It is placed and
/// pinched exactly as a chat window's `PeripheralIndicatorBubble` is.
struct BrowserTabIndicator: View {
    let page: BrowserPage
    let indicator: PeripheralIndicatorModel
    let onTap: () -> Void
    let onPinch: (IndicatorPinchEvent) -> Void

    var body: some View {
        let shape = BrowserTabShape(direction: indicator.direction)
        BrowserTabLabel(page: page)
            .padding(.vertical, 9)
            .padding(.horizontal, 12 + BrowserTabLook.flare)
            .padding(IndicatorPoint.length)
            .background { BrowserTabBackground(page: page, shape: shape) }
            .indicatorPinch(on: shape, indicator: indicator, onPinch: onPinch)
            // Room for the outline's outer half, which the view would otherwise cut off.
            .padding(BrowserTabLook.edgeWidth)
            .indicatorAccessibility(
                name: page.siteName,
                direction: indicator.direction,
                hint: "Rotates workspace to center this browser window",
                onTap: onTap
            )
    }
}
