import CoreMedia
import CoreVideo
import SwiftUI
import UIKit
import WebKit

/// Where a shared window's pixels come from: its own view and nothing round it. A chat window's
/// conversation and a browser window's page come from `WKWebView.takeSnapshot`; a chat window's
/// input bar is drawn from its own draft.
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
    /// Where Tuner's composer is in the window, in points from its top-left corner, while it shows.
    var composerFrame: CGRect?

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

/// A chat window's conversation, its own web view, from `WKWebView.takeSnapshot`, where it is in the
/// window, over the backdrop, with the window's input bar. While Tuner's composer is the chat's, the
/// frame draws a read-only bar where it is, showing the window's own unsent draft as it is typed, or
/// the placeholder when there is none; the composer itself is not drawn. While Chat keeps its own
/// composer in the page, as before it is ready or when it declines Tuner's, the page's composer is
/// in the snapshot, its draft with it, and no bar is drawn over it.
@MainActor
final class ChatAttachmentCapture: SharedWindowCaptureSource {
    let probe: SharedWindowViewProbe
    private let chat: @MainActor () -> ChatHostBridge?
    private let draft: @MainActor () -> String
    private let queue = DispatchQueue(label: "Shared chat frames", qos: .userInitiated)

    /// `chat` gives the chat's bridge, whose web view is its conversation; `draft`, this window's draft.
    init(probe: SharedWindowViewProbe, chat: @escaping @MainActor () -> ChatHostBridge?, draft: @escaping @MainActor () -> String) {
        self.probe = probe
        self.chat = chat
        self.draft = draft
    }

    func capture(into pool: SharedWindowPixelPool, scale: CGFloat) async -> SharedWindowFrame? {
        guard let root = probe.windowView, let bridge = chat(), let webView = bridge.webView,
              webView.isDescendant(of: root), !webView.bounds.isEmpty else { return nil }
        let hosted = bridge.hostComposerActive
        // With Tuner's composer, no frame until it has its place in the window.
        guard !hosted || probe.composerFrame != nil else { return nil }
        let page = bridge.phase
        let size = root.bounds.size
        guard size.width >= 1, size.height >= 1 else { return nil }
        let start = CACurrentMediaTime()
        let pixels = (width: Int(size.width * scale), height: Int(size.height * scale))
        let rect = webView.convert(webView.bounds, to: root)
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = false
        configuration.snapshotWidth = NSNumber(value: Double(webView.bounds.width * scale))
        var mainSeconds = CACurrentMediaTime() - start
        let image: UIImage? = await withCheckedContinuation { continuation in
            webView.takeSnapshot(with: configuration) { image, _ in continuation.resume(returning: image) }
        }
        // The composer may have changed hands, or another page or chat taken its place, while the
        // snapshot was made; then it is not used, so a frame never has both composers or neither.
        guard bridge.hostComposerActive == hosted, bridge.phase == page, bridge.webView === webView, chat() === bridge,
              let cgImage = image?.cgImage else { return nil }
        let resumed = CACurrentMediaTime()
        let bar = hosted ? probe.composerFrame.map { SharedChatInputBar(rect: $0, draft: draft(), placeholder: bridge.composerPlaceholder) } : nil
        guard !hosted || bar != nil else { return nil }
        mainSeconds += CACurrentMediaTime() - resumed
        nonisolated(unsafe) let picture = cgImage
        nonisolated(unsafe) let pool = pool
        let buffer = await withCheckedContinuation { (continuation: CheckedContinuation<UncheckedPixelBuffer, Never>) in
            queue.async {
                guard let buffer = pool.makeBuffer(width: pixels.width, height: pixels.height) else {
                    continuation.resume(returning: UncheckedPixelBuffer(buffer: nil))
                    return
                }
                SharedWindowPixelPool.draw(into: buffer) { context, made in
                    context.scaleBy(x: CGFloat(made.width) / size.width, y: CGFloat(made.height) / size.height)
                    context.saveGState()
                    // Core Graphics draws images from the bottom; the frame's rows go from the top.
                    context.translateBy(x: rect.minX, y: rect.maxY)
                    context.scaleBy(x: 1, y: -1)
                    context.draw(picture, in: CGRect(origin: .zero, size: rect.size))
                    context.restoreGState()
                    bar?.draw(in: context)
                }
                continuation.resume(returning: UncheckedPixelBuffer(buffer: buffer))
            }
        }
        guard let buffer = buffer.buffer else { return nil }
        return SharedWindowFrame(
            pixelBuffer: buffer, contentRect: CGRect(origin: .zero, size: size), windowSize: size, mainActorSeconds: mainSeconds
        )
    }
}

/// A read-only picture of a chat window's input bar, where Tuner's composer is: a field with the
/// window's draft in it, its last lines when it runs longer, or the placeholder when it is empty.
/// No buttons, since those who see it cannot use them.
struct SharedChatInputBar: Sendable {
    /// Where the composer is, in points from the window's top-left corner.
    let rect: CGRect
    let draft: String
    let placeholder: String

    private static let font = UIFont.systemFont(ofSize: 17)
    private static let field = UIColor(red: 52 / 255, green: 52 / 255, blue: 58 / 255, alpha: 1)
    private static let edge = UIColor(white: 1, alpha: 0.22)
    private static let text = UIColor(white: 1, alpha: 0.95)
    private static let placeholderText = UIColor(white: 1, alpha: 0.45)

    /// Draws into `context`, whose origin is the window's top-left corner, in points.
    func draw(in context: CGContext) {
        // The composer keeps 12 points clear at each side.
        let field = rect.insetBy(dx: 12, dy: 0)
        guard field.width > 40, field.height > 12 else { return }
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        let shape = UIBezierPath(roundedRect: field, cornerRadius: min(22, field.height / 2))
        Self.field.setFill()
        shape.fill()
        Self.edge.setStroke()
        shape.lineWidth = 1
        shape.stroke()
        let inner = field.insetBy(dx: 20, dy: 10)
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: inner)
        let lineHeight = Self.font.lineHeight
        if draft.isEmpty {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let line = CGRect(x: inner.minX, y: inner.midY - lineHeight / 2, width: inner.width, height: lineHeight)
            (placeholder as NSString).draw(with: line, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                           attributes: [.font: Self.font, .foregroundColor: Self.placeholderText, .paragraphStyle: style],
                                           context: nil)
        } else {
            let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: Self.text]
            let measured = (draft as NSString).boundingRect(
                with: CGSize(width: inner.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin],
                attributes: attributes, context: nil
            )
            let height = ceil(measured.height)
            // One line sits in the middle; a longer draft shows its end, as the field does.
            let top = height <= inner.height ? inner.midY - height / 2 : inner.maxY - height
            (draft as NSString).draw(with: CGRect(x: inner.minX, y: top, width: inner.width, height: height),
                                     options: [.usesLineFragmentOrigin], attributes: attributes, context: nil)
        }
    }
}

extension ChatHostBridge {
    /// What the composer shows while it is empty: the agent's name, and its model when known.
    var composerPlaceholder: String {
        let name = agentName.flatMap { $0.isEmpty ? nil : $0 } ?? "Message"
        return agentModel.map { name + " • " + $0 } ?? name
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
    static let bottomCells = 24
    /// Red, green and blue of each cell, 0–255.
    var colors: [[Int]] = []
    /// Red, green and blue across the bottom tenth, where a chat's input bar is, in narrow columns
    /// from the left, 0–255.
    var bottom: [[Int]] = []
    /// How much of each of those columns is near white, as text typed in a chat's input bar is, in
    /// thousandths: not the placeholder, the empty bar or the fixture pages' colors.
    var bottomLight: [Int] = []
    var width = 0
    var height = 0

    /// Reads a 32BGRA or 32RGBA picture from `base`.
    static func of(base: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int, isBGRA: Bool) -> SharedWindowSignature {
        var sums = [[Int]](repeating: [0, 0, 0, 0], count: cells * cells)
        var bottomSums = [[Int]](repeating: [0, 0, 0, 0], count: bottomCells)
        var light = [Int](repeating: 0, count: bottomCells)
        let step = max(1, min(width, height) / 96)
        let bottomTop = height - height / 10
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
        // Every pixel of the bottom tenth, so the strokes of text count.
        for y in bottomTop..<height {
            let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                let pixel = row.advanced(by: x * 4)
                let cell = x * bottomCells / width
                let (r, b) = isBGRA ? (pixel[2], pixel[0]) : (pixel[0], pixel[2])
                bottomSums[cell][0] += Int(r)
                bottomSums[cell][1] += Int(pixel[1])
                bottomSums[cell][2] += Int(b)
                bottomSums[cell][3] += 1
                if r > 180, pixel[1] > 180, b > 180 { light[cell] += 1 }
            }
        }
        let average: ([Int]) -> [Int] = { $0[3] == 0 ? [0, 0, 0] : [$0[0] / $0[3], $0[1] / $0[3], $0[2] / $0[3]] }
        return SharedWindowSignature(
            colors: sums.map(average), bottom: bottomSums.map(average),
            bottomLight: zip(light, bottomSums).map { $1[3] == 0 ? 0 : $0 * 1000 / $1[3] }, width: width, height: height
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
