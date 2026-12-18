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
}
