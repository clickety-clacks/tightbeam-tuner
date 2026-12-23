import CoreMedia
import CoreVideo
import SwiftUI
import UIKit
import WebKit

/// Where a shared window's pixels come from: its own view and nothing round it. A chat window is
/// drawn from its attachment's own views; a browser window's page comes from `WKWebView.takeSnapshot`.
/// Each frame says which part of the window it shows, in points from the window's top-left corner.
@MainActor
protocol SharedWindowCaptureSource: AnyObject {
    /// One frame, or nil while there is nothing to draw yet.
    func capture(into pool: SharedWindowPixelPool, scale: CGFloat) async -> SharedWindowFrame?
}

struct SharedWindowFrame: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
    /// The part of the window the frame shows, in points from its top-left corner.
    let contentRect: CGRect
    /// The window's own size in points.
    let windowSize: CGSize
    /// Time spent on the main actor for this frame, in seconds.
    let mainActorSeconds: Double
}

/// Finds the views of the attachment it is put in, so they can be drawn into a frame as they are.
/// It is put behind a chat window's content, the window's size (`sharedWindowCaptureProbe`).
@MainActor
final class SharedWindowViewProbe {
    fileprivate weak var view: UIView?

    /// The outermost view the window's own size: the whole window and nothing round it.
    var windowView: UIView? {
        guard let view, view.window != nil else { return nil }
        let size = view.bounds.size
        var found = view
        var current = view
        while let parent = current.superview, !(parent is UIWindow) {
            if abs(parent.bounds.width - size.width) < 2, abs(parent.bounds.height - size.height) < 2 { found = parent }
            current = parent
        }
        return found
    }
}

extension View {
    /// Lets `probe` find the views this view is drawn in.
    func sharedWindowCaptureProbe(_ probe: SharedWindowViewProbe) -> some View {
        background(SharedWindowProbeView(probe: probe).allowsHitTesting(false).accessibilityHidden(true))
    }
}

private struct SharedWindowProbeView: UIViewRepresentable {
    let probe: SharedWindowViewProbe

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        probe.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { probe.view = view }
}

/// A chat window, drawn from its attachment's own views: the conversation, which is a web view,
/// from `WKWebView.takeSnapshot`, over whatever of the window's other views UIKit can draw. Where
/// UIKit draws none of them, as when SwiftUI's own drawing is not in reach, the frame has the
/// conversation alone over the backdrop; that is found on the first frame and not tried again.
@MainActor
final class ChatAttachmentCapture: SharedWindowCaptureSource {
    let probe: SharedWindowViewProbe
    private let queue = DispatchQueue(label: "Shared chat frames", qos: .userInitiated)
    /// Whether drawing the window's views gives anything, once known.
    private(set) var drawsViews: Bool?

    init(probe: SharedWindowViewProbe) { self.probe = probe }

    func capture(into pool: SharedWindowPixelPool, scale: CGFloat) async -> SharedWindowFrame? {
        guard let root = probe.windowView else { return nil }
        let size = root.bounds.size
        guard size.width >= 1, size.height >= 1 else { return nil }
        let start = CACurrentMediaTime()
        let pixels = (width: Int(size.width * scale), height: Int(size.height * scale))
        // The window's own views, where UIKit can draw them.
        var drawn: CVPixelBuffer?
        if drawsViews != false, let buffer = pool.makeBuffer(width: pixels.width, height: pixels.height) {
            var didDraw = false
            SharedWindowPixelPool.draw(into: buffer) { context, made in
                context.scaleBy(x: CGFloat(made.width) / size.width, y: CGFloat(made.height) / size.height)
                UIGraphicsPushContext(context)
                didDraw = root.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: false)
                UIGraphicsPopContext()
            }
            if drawsViews == nil {
                let signature = SharedWindowSignature.of(buffer)
                let backdrop = SharedWindowPixelPool.backdrop
                drawsViews = didDraw && (signature?.colors.contains { $0 != [Int(backdrop.r), Int(backdrop.g), Int(backdrop.b)] } ?? false)
            }
            if drawsViews == true { drawn = buffer }
        }
        var mainSeconds = CACurrentMediaTime() - start
        // The conversation, and any other page in the window.
        var pages: [(image: CGImage, rect: CGRect)] = []
        for webView in Self.webViews(in: root) {
            let rect = webView.convert(webView.bounds, to: root)
            let configuration = WKSnapshotConfiguration()
            configuration.afterScreenUpdates = false
            configuration.snapshotWidth = NSNumber(value: Double(webView.bounds.width * scale))
            let image: UIImage? = await withCheckedContinuation { continuation in
                webView.takeSnapshot(with: configuration) { image, _ in continuation.resume(returning: image) }
            }
            if let cgImage = image?.cgImage { pages.append((cgImage, rect)) }
        }
        let started = CACurrentMediaTime()
        guard drawn != nil || !pages.isEmpty else { return nil }
        nonisolated(unsafe) let base = drawn
        nonisolated(unsafe) let shots = pages
        nonisolated(unsafe) let pool = pool
        mainSeconds += CACurrentMediaTime() - started
        let buffer = await withCheckedContinuation { (continuation: CheckedContinuation<UncheckedPixelBuffer, Never>) in
            queue.async {
                guard let buffer = base ?? pool.makeBuffer(width: pixels.width, height: pixels.height) else {
                    continuation.resume(returning: UncheckedPixelBuffer(buffer: nil))
                    return
                }
                SharedWindowPixelPool.draw(into: buffer, clearing: base == nil) { context, made in
                    context.scaleBy(x: CGFloat(made.width) / size.width, y: CGFloat(made.height) / size.height)
                    for shot in shots {
                        context.saveGState()
                        // Core Graphics draws images from the bottom; the frame's rows go from the top.
                        context.translateBy(x: shot.rect.minX, y: shot.rect.maxY)
                        context.scaleBy(x: 1, y: -1)
                        context.draw(shot.image, in: CGRect(origin: .zero, size: shot.rect.size))
                        context.restoreGState()
                    }
                }
                continuation.resume(returning: UncheckedPixelBuffer(buffer: buffer))
            }
        }
        guard let buffer = buffer.buffer else { return nil }
        return SharedWindowFrame(
            pixelBuffer: buffer, contentRect: CGRect(origin: .zero, size: size), windowSize: size, mainActorSeconds: mainSeconds
        )
    }

    /// The web views shown in the window.
    private static func webViews(in view: UIView) -> [WKWebView] {
        if let webView = view as? WKWebView {
            return webView.isHidden || webView.alpha < 0.01 || webView.bounds.isEmpty ? [] : [webView]
        }
        guard !view.isHidden else { return [] }
        return view.subviews.flatMap(webViews(in:))
    }
}

/// A browser window's page, from `WKWebView.takeSnapshot`. The toolbar above it is not shared.
@MainActor
final class BrowserPageCapture: SharedWindowCaptureSource {
    private weak var page: BrowserPage?
    private let queue = DispatchQueue(label: "Shared window page frames", qos: .userInitiated)

    init(page: BrowserPage) { self.page = page }

    func capture(into pool: SharedWindowPixelPool, scale: CGFloat) async -> SharedWindowFrame? {
        guard let page else { return nil }
        let webView = page.popup?.webView ?? page.webView
        guard webView.window != nil, webView.bounds.width >= 1, webView.bounds.height >= 1 else { return nil }
        let start = CACurrentMediaTime()
        // The page's place in its window, whose outermost view is the window.
        var outer: UIView = webView
        while let parent = outer.superview, !(parent is UIWindow) { outer = parent }
        let contentRect = webView.convert(webView.bounds, to: outer)
        let windowSize = outer.bounds.size
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = false
        configuration.snapshotWidth = NSNumber(value: Double(webView.bounds.width * scale))
        let mainSeconds = CACurrentMediaTime() - start
        let image: UIImage? = await withCheckedContinuation { continuation in
            webView.takeSnapshot(with: configuration) { image, _ in continuation.resume(returning: image) }
        }
        guard let cgImage = image?.cgImage else { return nil }
        let width = cgImage.width, height = cgImage.height
        nonisolated(unsafe) let picture = cgImage
        nonisolated(unsafe) let pool = pool
        let buffer = await withCheckedContinuation { (continuation: CheckedContinuation<UncheckedPixelBuffer, Never>) in
            queue.async {
                guard let buffer = pool.makeBuffer(width: width, height: height) else {
                    continuation.resume(returning: UncheckedPixelBuffer(buffer: nil))
                    return
                }
                SharedWindowPixelPool.draw(into: buffer) { context, _ in
                    // Core Graphics draws from the bottom; the frame's rows go from the top.
                    context.translateBy(x: 0, y: CGFloat(height))
                    context.scaleBy(x: 1, y: -1)
                    context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
                }
                continuation.resume(returning: UncheckedPixelBuffer(buffer: buffer))
            }
        }
        guard let buffer = buffer.buffer else { return nil }
        return SharedWindowFrame(pixelBuffer: buffer, contentRect: contentRect, windowSize: windowSize, mainActorSeconds: mainSeconds)
    }
}

/// IOSurface-backed 32BGRA buffers of one size at a time, made again when the size changes.
final class SharedWindowPixelPool: @unchecked Sendable {
    private let lock = NSLock()
    private var pool: CVPixelBufferPool?
    private var size: (width: Int, height: Int) = (0, 0)
    /// What shows where a window draws nothing, as behind its glass.
    static let backdrop: (r: UInt8, g: UInt8, b: UInt8) = (30, 30, 34)

    func makeBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        // Even sizes, which video encoders need.
        let width = max(2, width & ~1), height = max(2, height & ~1)
        lock.lock()
        defer { lock.unlock() }
        if pool == nil || size != (width, height) {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                kCVPixelBufferCGImageCompatibilityKey: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            ]
            var created: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey: 3] as CFDictionary, attributes as CFDictionary, &created)
            pool = created
            size = (width, height)
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return buffer
    }

    /// Draws into `buffer` over the backdrop, with the context's origin at the top-left.
    static func draw(into buffer: CVPixelBuffer, clearing: Bool = true, _ body: (CGContext, (width: Int, height: Int)) -> Void) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return }
        if clearing {
            context.setFillColor(red: CGFloat(backdrop.r) / 255, green: CGFloat(backdrop.g) / 255, blue: CGFloat(backdrop.b) / 255, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        // UIKit's way up: rows from the top.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        body(context, (width, height))
    }
}

/// A coarse picture of a frame, for UI tests to compare what was sent with what is shown: the
/// average color of each cell of a grid, row by row from the top, and how much of it is not the
/// backdrop or one flat color.
struct SharedWindowSignature: Codable, Equatable, Sendable {
    static let cells = 6
    /// Red, green and blue of each cell, 0–255.
    var colors: [[Int]] = []
    var width = 0
    var height = 0

    /// Reads a 32BGRA or 32RGBA picture from `base`.
    static func of(base: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int, isBGRA: Bool) -> SharedWindowSignature {
        var sums = [[Int]](repeating: [0, 0, 0, 0], count: cells * cells)
        let step = max(1, min(width, height) / 96)
        for y in stride(from: 0, to: height, by: step) {
            let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            let cellY = y * cells / height
            for x in stride(from: 0, to: width, by: step) {
                let pixel = row.advanced(by: x * 4)
                let cell = cellY * cells + x * cells / width
                let (r, b) = isBGRA ? (pixel[2], pixel[0]) : (pixel[0], pixel[2])
                sums[cell][0] += Int(r)
                sums[cell][1] += Int(pixel[1])
                sums[cell][2] += Int(b)
                sums[cell][3] += 1
            }
        }
        return SharedWindowSignature(
            colors: sums.map { $0[3] == 0 ? [0, 0, 0] : [$0[0] / $0[3], $0[1] / $0[3], $0[2] / $0[3]] },
            width: width, height: height
        )
    }

    static func of(_ buffer: CVPixelBuffer) -> SharedWindowSignature? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        return of(base: base, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                  bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), isBGRA: true)
    }
}

/// A pixel buffer handed from the drawing queue back to the main actor, which has let go of it meanwhile.
private struct UncheckedPixelBuffer: @unchecked Sendable {
    let buffer: CVPixelBuffer?
}
