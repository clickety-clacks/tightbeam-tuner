import SwiftUI
import XCTest
@testable import TightbeamTunerVision

/// Renders the chat window flame from the app's own shader at chosen moments, the way the
/// Immersive Space draws it around a window, so its look and motion can be seen as a frame
/// sequence. The images are attached to the test result.
@MainActor
final class VisionFlameRenderTests: XCTestCase {
    /// As in the Immersive Space: a window's flame band and corner radius, in points.
    private static let haloWidth = CGFloat(FlameSetting.distance.defaultValue)
    private static let cornerRadius: CGFloat = 28
    private static let contentSize = CGSize(width: 520, height: 380)
    private static let start: Float = 1234.5

    private struct Frame {
        let title: String
        let time: Float
        var mode: Float = 0
        var ignition: Float = 1
    }

    /// How the flames are set, other than how far they reach.
    private struct Look {
        var size = 1.0, flicker = 1.0, brightness = 1.0
    }

    private static func flame(
        size: CGSize, reach: CGFloat, time: Float, mode: Float = 0, ignition: Float = 1, look: Look = Look()
    ) -> Shader {
        ShaderLibrary.flameHaloRect(
            .float2(Float(size.width), Float(size.height)),
            .float(Float(cornerRadius)),
            .float(Float(reach)),
            .float4(time, time, Float(look.flicker), Float(look.size)),
            .float(Float(look.brightness)),
            .float(1),
            .float(mode),
            .float(ignition)
        )
    }

    private func window(_ frame: Frame) -> some View {
        let size = CGSize(
            width: Self.contentSize.width + Self.haloWidth * 2,
            height: Self.contentSize.height + Self.haloWidth * 2
        )
        return ZStack {
            Rectangle()
                .fill(.white)
                .colorEffect(Self.flame(size: size, reach: Self.haloWidth, time: frame.time, mode: frame.mode, ignition: frame.ignition))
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
    private func flameOnly(
        content: CGSize, time: Float, reach: CGFloat = haloWidth, ignition: Float = 1, look: Look = Look()
    ) -> some View {
        let size = CGSize(width: content.width + reach * 2, height: content.height + reach * 2)
        return Rectangle()
            .fill(.white)
            .colorEffect(Self.flame(size: size, reach: reach, time: time, ignition: ignition, look: look))
            .frame(width: size.width, height: size.height)
            .background(Color.black)
    }

    /// What the shader draws, as premultiplied RGBA bytes.
    private func pixels(_ view: some View, scale: CGFloat) throws -> (bytes: [UInt8], width: Int, height: Int) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        let image = try XCTUnwrap(renderer.cgImage)
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (pixels, width, height)
    }

    /// The share of the flame band's pixels that are visibly alight.
    private func litFraction(content: CGSize, time: Float) throws -> Double {
        let scale: CGFloat = 0.5
        let (pixels, width, height) = try pixels(flameOnly(content: content, time: time), scale: scale)
        let band = Int(Self.haloWidth * scale)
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

    // MARK: - Settings

    private static let sizes = [CGSize(width: 360, height: 420), CGSize(width: 680, height: 760), CGSize(width: 1300, height: 1000)]

    /// How far from the window's edge the flame is seen over `times`, in points, at its furthest:
    /// off the left, right, top and bottom edges. Fails if the flame can be seen in the outermost
    /// point of its picture, where it would be cut off in a straight line.
    private func reaches(
        content: CGSize, reach: CGFloat, times: [Float], ignition: Float = 1, look: Look = Look()
    ) throws -> [Double] {
        var furthest = [0.0, 0.0, 0.0, 0.0]
        let band = Int(reach)
        for time in times {
            let (bytes, width, height) = try pixels(
                flameOnly(content: content, time: time, reach: reach, ignition: ignition, look: look), scale: 1
            )
            var cut = 0
            for y in 0..<height {
                for x in 0..<width {
                    let o = (y * width + x) * 4
                    let light = max(bytes[o], bytes[o + 1], bytes[o + 2])
                    if min(x, y, width - 1 - x, height - 1 - y) < 1 { cut = max(cut, Int(light)) }
                    guard light > 40 else { continue }
                    if x < band { furthest[0] = max(furthest[0], Double(band - x)) }
                    if x >= width - band { furthest[1] = max(furthest[1], Double(x - (width - band) + 1)) }
                    if y < band { furthest[2] = max(furthest[2], Double(band - y)) }
                    if y >= height - band { furthest[3] = max(furthest[3], Double(y - (height - band) + 1)) }
                }
            }
            XCTAssertLessThanOrEqual(cut, 8, "\(content) reaching \(reach) at \(time), \(look): the flame is cut off at its edge")
        }
        return furthest
    }

    /// The further they are set to reach, the further flames go on every side, at every window size,
    /// and at every distance they are gone before the edge of their picture: also at either end of
    /// the other sliders, and as the window catches fire.
    func testFlamesReachAsFarAsTheyAreSetAndFadeOutBeforeTheirEdge() throws {
        let distances = [FlameSetting.distance.range.lowerBound, 76, FlameSetting.distance.defaultValue, FlameSetting.distance.range.upperBound]
        let times = (0..<30).map { Self.start + Float($0) * 1.7 }
        func ends(_ setting: FlameSetting) -> [Double] { [setting.range.lowerBound, setting.range.upperBound] }
        for content in Self.sizes {
            var nearer: [Double]?
            for distance in distances {
                let furthest = try reaches(content: content, reach: distance, times: times)
                print("FLAME \(content) set to \(distance): left, right, top, bottom \(furthest)")
                if let nearer {
                    for (side, reach) in zip(["left", "right", "top", "bottom"], zip(nearer, furthest)) {
                        XCTAssertGreaterThan(reach.1, reach.0 * 1.25, "\(content) set to \(distance): \(side)")
                    }
                }
                nearer = furthest
                _ = try reaches(content: content, reach: distance, times: Array(times.prefix(3)), ignition: 0.55)
                for size in ends(.size) {
                    for brightness in ends(.brightness) {
                        let look = Look(size: size, flicker: FlameSetting.flicker.range.upperBound, brightness: brightness)
                        _ = try reaches(content: content, reach: distance, times: Array(times.prefix(3)), look: look)
                    }
                }
            }
        }
        // The same window and moment at each distance, and at either end of each other slider.
        try attach(HStack(spacing: 0) {
            ForEach(distances, id: \.self) { self.flameOnly(content: Self.contentSize, time: Self.start, reach: $0) }
        }.background(.black), "flame-distances")
        try attach(VStack(spacing: 0) {
            ForEach(0..<2, id: \.self) { end in
                HStack(spacing: 0) {
                    self.flameOnly(content: Self.contentSize, time: Self.start, look: Look(size: ends(.size)[end]))
                    self.flameOnly(content: Self.contentSize, time: Self.start, look: Look(flicker: ends(.flicker)[end]))
                    self.flameOnly(content: Self.contentSize, time: Self.start, look: Look(brightness: ends(.brightness)[end]))
                }
            }
        }, "flame-size-flicker-brightness")
    }

    /// Speeding the flames up or slowing them down, as often as a slider moves, carries them on from
    /// where they are.
    func testTheFlamesClockNeverJumpsAsItsRateChanges() {
        var clock = FlameClock()
        // Long after the clock's start, where multiplying the time would jump by days.
        let start = Date()
        var last = clock.time(at: start, rate: 1)
        XCTAssertEqual(last, start.timeIntervalSinceReferenceDate, accuracy: 1e-3, "Left alone, it is the time")
        for frame in 1...600 {
            let rate = 1.5 + 1.4 * sin(Double(frame) / 20)
            let time = clock.time(at: start + Double(frame) / 90, rate: rate)
            XCTAssertGreaterThanOrEqual(time, last)
            XCTAssertLessThan(time - last, 3.0 / 90 + 1e-3)
            last = time
        }
    }
}
