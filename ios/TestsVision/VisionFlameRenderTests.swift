import SwiftUI
import XCTest
@testable import TightbeamTunerVision

/// Renders the chat window flame from the app's own shader at chosen moments, the way the
/// Immersive Space draws it around a window, so its look and motion can be seen as a frame
/// sequence. The images are attached to the test result.
@MainActor
final class VisionFlameRenderTests: XCTestCase {
    /// As in the Immersive Space: a window's flame band and corner radius, in points.
    private static let haloWidth: CGFloat = 76
    private static let cornerRadius: CGFloat = 28
    private static let contentSize = CGSize(width: 520, height: 380)
    private static let start: Float = 1234.5

    private struct Frame {
        let title: String
        let time: Float
        var mode: Float = 0
        var ignition: Float = 1
    }

    private func window(_ frame: Frame) -> some View {
        let size = CGSize(
            width: Self.contentSize.width + Self.haloWidth * 2,
            height: Self.contentSize.height + Self.haloWidth * 2
        )
        return ZStack {
            Rectangle()
                .fill(.white)
                .colorEffect(
                    ShaderLibrary.flameHaloRect(
                        .float2(Float(size.width), Float(size.height)),
                        .float(Float(Self.cornerRadius)),
                        .float(Float(Self.haloWidth)),
                        .float(frame.time),
                        .float(1),
                        .float(frame.mode),
                        .float(frame.ignition)
                    )
                )
            VStack(alignment: .leading, spacing: 14) {
                ForEach(0..<6) { line in
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color(white: 0.32))
                        .frame(width: CGFloat([380, 300, 420, 250, 360, 200][line]), height: 16)
                }
            }
            .frame(width: Self.contentSize.width, height: Self.contentSize.height)
            .background(Color(white: 0.14))
            .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
            .padding(Self.haloWidth)
            Text(frame.title)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(10)
        }
        .frame(width: size.width, height: size.height)
        .background(Color(white: 0.05))
    }

    private func sheet(_ frames: [Frame], columns: Int) -> some View {
        VStack(spacing: 0) {
            ForEach(0..<(frames.count + columns - 1) / columns, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<columns, id: \.self) { column in
                        let index = row * columns + column
                        if index < frames.count { self.window(frames[index]) }
                    }
                }
            }
        }
    }

    private func attach(_ view: some View, _ name: String) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let png = try XCTUnwrap(renderer.uiImage?.pngData(), "\(name) did not render")
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testRenderChatWindowFlameFrames() throws {
        let t = Self.start
        // A tenth of a second apart: tongues licking and breaking off.
        let motion = (0..<4).map { Frame(title: String(format: "+%.1f s", Double($0) * 0.1), time: t + Float($0) * 0.1) }
        // Three seconds apart: where the fire is big drifts around the window.
        let drift = (0..<4).map { Frame(title: "+\($0 * 3) s", time: t + Float($0) * 3) }
        // Catching fire, and the answered colour.
        let other = [
            Frame(title: "Catching fire 25%", time: t, ignition: 0.25),
            Frame(title: "Catching fire 55%", time: t, ignition: 0.55),
            Frame(title: "Catching fire 85%", time: t, ignition: 0.85),
            Frame(title: "Answered (green)", time: t, mode: 1),
        ]
        try attach(sheet(motion, columns: 4), "flame-motion-0.1s")
        try attach(sheet(drift, columns: 4), "flame-drift-3s")
        try attach(sheet(other, columns: 4), "flame-ignition-and-answered")
    }

    // MARK: - Always Alight Somewhere

    /// Just the flame of a window with `content` inside, on black: what the shader draws.
    private func flameOnly(content: CGSize, time: Float) -> some View {
        let size = CGSize(width: content.width + Self.haloWidth * 2, height: content.height + Self.haloWidth * 2)
        return Rectangle()
            .fill(.white)
            .colorEffect(
                ShaderLibrary.flameHaloRect(
                    .float2(Float(size.width), Float(size.height)),
                    .float(Float(Self.cornerRadius)),
                    .float(Float(Self.haloWidth)),
                    .float(time),
                    .float(1),
                    .float(0),
                    .float(1)
                )
            )
            .frame(width: size.width, height: size.height)
            .background(Color.black)
    }

    /// The share of the flame band's pixels that are visibly alight.
    private func litFraction(content: CGSize, time: Float) throws -> Double {
        let renderer = ImageRenderer(content: flameOnly(content: content, time: time))
        renderer.scale = 0.5
        let image = try XCTUnwrap(renderer.cgImage)
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let band = Int(Self.haloWidth * renderer.scale)
        var lit = 0, total = 0
        for y in 0..<height {
            for x in 0..<width where x < band || y < band || x >= width - band || y >= height - band {
                let o = (y * width + x) * 4
                total += 1
                if max(pixels[o], pixels[o + 1], pixels[o + 2]) > 90 { lit += 1 }
            }
        }
        return Double(lit) / Double(max(total, 1))
    }

    /// Uneven, with little or no fire in places, but a burning window always burns somewhere:
    /// fifteen minutes of flame, a frame each second, at the smallest and the default window
    /// size, never has the whole outline out. The quietest moment at each size is attached.
    func testBurningWindowIsAlwaysAlightSomewhereAtEverySize() throws {
        let sizes: [(name: String, content: CGSize)] = [
            ("minimum 360x420", CGSize(width: 360, height: 420)),
            ("default 680x760", CGSize(width: 680, height: 760)),
        ]
        // Less than this share of the band alight reads as no flame at all.
        let outThreshold = 0.005
        var quietest: [Frame] = []
        var quietestContent: [CGSize] = []
        for size in sizes {
            var outSeconds = 0, run = 0, longestRun = 0
            var lowest = (fraction: 1.0, time: Self.start)
            var fractions: [Double] = []
            for second in 0..<900 {
                let time = Self.start + Float(second)
                let fraction = try litFraction(content: size.content, time: time)
                fractions.append(fraction)
                if fraction < lowest.fraction { lowest = (fraction, time) }
                if fraction < outThreshold {
                    outSeconds += 1
                    run += 1
                    longestRun = max(longestRun, run)
                } else {
                    run = 0
                }
            }
            let sorted = fractions.sorted()
            print(String(
                format: "FLAME %@: out %.2f%% of the time, longest out %d s, band alight min %.1f%% p10 %.1f%% median %.1f%% p90 %.1f%% max %.1f%%",
                size.name, Double(outSeconds) / 9, longestRun, sorted[0] * 100, sorted[90] * 100,
                sorted[450] * 100, sorted[810] * 100, sorted[899] * 100
            ))
            XCTAssertEqual(outSeconds, 0, "\(size.name): the whole outline went out for \(outSeconds) s (longest \(longestRun) s)")
            quietest.append(Frame(
                title: String(format: "%@ quietest (%.1f%% alight)", size.name, lowest.fraction * 100),
                time: lowest.time
            ))
            quietestContent.append(size.content)
        }
        for (frame, content) in zip(quietest, quietestContent) {
            try attach(flameOnly(content: content, time: frame.time).overlay(alignment: .topLeading) {
                Text(frame.title).font(.system(size: 22, weight: .semibold)).foregroundStyle(.white).padding(10)
            }, "flame-quietest-\(Int(content.width))x\(Int(content.height))")
        }
        // A few seconds apart at each size, to show the unevenness drifting.
        for (_, content) in sizes {
            let frames = (0..<4).map { index in
                (title: "+\(index * 3) s", time: Self.start + Float(index) * 3)
            }
            let row = HStack(spacing: 0) {
                ForEach(0..<frames.count, id: \.self) { index in
                    self.flameOnly(content: content, time: frames[index].time)
                        .overlay(alignment: .topLeading) {
                            Text(frames[index].title).font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(.white).padding(10)
                        }
                }
            }
            try attach(row, "flame-drift-\(Int(content.width))x\(Int(content.height))")
        }
    }
}
