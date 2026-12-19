import UIKit

/// Fills itself with a web page or chat at its zoom, as Safari does: the page is laid out in a window
/// as much smaller as it is shown larger, so its lines wrap to fit. A web view's own `pageZoom` does
/// not do that on visionOS: a page made for phones, as Chat is, runs off the right edge, and any
/// other is scaled back to the size it was.
final class ZoomedPageHolder: UIView {
    var zoom = 1.0 {
        didSet { if zoom != oldValue { setNeedsLayout() } }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for view in subviews {
            view.transform = CGAffineTransform(scaleX: zoom, y: zoom)
            view.bounds.size = CGSize(width: bounds.width / zoom, height: bounds.height / zoom)
            view.center = CGPoint(x: bounds.midX, y: bounds.midY)
        }
    }
}
