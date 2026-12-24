import CoreMedia
import CoreVideo
import Foundation
import os
import simd
import XCTest
@testable import TightbeamTunerVision

/// Two and three real transports in the simulator, connected by loopback signaling in place of
/// the SharePlay messenger: real WebRTC peer connections, real encoding and decoding, and the
/// decoded frames compared by their pixels.
@MainActor
final class WindowStreamTransportTests: XCTestCase {
    struct Color: Equatable, CustomStringConvertible {
        var r: Int, g: Int, b: Int
        static let red = Color(r: 230, g: 30, b: 30)
        static let green = Color(r: 30, g: 200, b: 60)
        static let blue = Color(r: 30, g: 60, b: 230)
        static let white = Color(r: 255, g: 255, b: 255)
        func near(_ other: Color, within tolerance: Int = 45) -> Bool {
            abs(r - other.r) <= tolerance && abs(g - other.g) <= tolerance && abs(b - other.b) <= tolerance
        }
        var description: String { "(\(r), \(g), \(b))" }
    }

    /// A viewer's renderer for one window: the latest decoded frame's colors and size.
    final class Renderer: SharedWindowFrameRenderer, @unchecked Sendable {
        struct Frame { var left: Color, right: Color, width: Int, height: Int, format: OSType, rotation: Int }
        private let state = OSAllocatedUnfairLock<(latest: Frame?, count: Int)>(uncheckedState: (nil, 0))
        func render(_ pixelBuffer: CVPixelBuffer, rotation: Int) {
            let sample = WindowStreamTransportTests.sample(pixelBuffer)
            let frame = Frame(left: sample.left, right: sample.right, width: sample.width, height: sample.height,
                              format: CVPixelBufferGetPixelFormatType(pixelBuffer), rotation: rotation)
            state.withLockUnchecked { $0 = (frame, $0.count + 1) }
        }
        var latest: Frame? { state.withLockUnchecked { $0.latest } }
        var count: Int { state.withLockUnchecked { $0.count } }
    }

    /// A shared window's picture: its left half one color, its right half white.
    private struct Feed {
        var sink: any SharedWindowFrameSink
        var color: Color
        var width: Int
        var height: Int
    }

    private var feeds: [UUID: Feed] = [:]
    private var feeding: Task<Void, Never>?
    private var paused = false

    override func tearDown() async throws {
        feeding?.cancel()
        feeds = [:]
    }

    func testTwoAndThreePeersStreamWindowsAndTearDown() async throws {
        let hub = LoopbackSignalingHub()
        let sharerSignaling = hub.join()
        let sharer = WindowStreamTransport(signaling: sharerSignaling)
        let viewer = WindowStreamTransport(signaling: hub.join())
        try await waitUntil("both can share") { sharer.canShare && viewer.canShare }
        startFeeding()

        // A chat window is shared: the viewer lists it, and its frames come through decoded.
        let chat = UUID(), web = UUID()
        let chatPlacement = SharedWindowPlacement(position: [0, 1.4, -1.2], orientation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), size: [0.8, 0.5])
        let started = ContinuousClock.now
        feeds[chat] = Feed(sink: sharer.startSharing(id: chat, kind: .chat, placement: chatPlacement), color: .red, width: 640, height: 360)
        try await waitUntil("the viewer lists the chat window") { self.remote(chat, in: viewer) != nil }
        let remoteChat = try XCTUnwrap(remote(chat, in: viewer))
        XCTAssertEqual(remoteChat.kind, .chat)
        XCTAssertEqual(remoteChat.ownerParticipantID, sharerSignaling.localParticipant)
        XCTAssertEqual(remoteChat.placement, chatPlacement)
        let chatRenderer = Renderer()
        remoteChat.setRenderer(chatRenderer)
        try await waitUntil("a decoded red chat frame") { chatRenderer.latest?.left.near(.red) == true }
        let firstFrame = ContinuousClock.now - started
        let frame = try XCTUnwrap(chatRenderer.latest)
        XCTAssertTrue(frame.right.near(.white), "right half \(frame.right)")
        XCTAssertEqual(frame.width, 640)
        XCTAssertEqual(frame.height, 360)
        try await waitUntil("both ends report the codec") {
            viewer.connection(for: chat)?.codec != nil && sharer.connection(for: chat)?.codec != nil
        }
        print("WINDOWSTREAM first decoded frame after \(firstFrame); pixel format \(Self.fourCC(frame.format)), rotation \(frame.rotation)")
        print("WINDOWSTREAM sharer: \(sharer.connectionReport)")
        print("WINDOWSTREAM viewer: \(viewer.connectionReport)")
        XCTAssertEqual(viewer.connection(for: chat)?.codec, "video/H264")
        XCTAssertEqual(sharer.connection(for: chat)?.codec, "video/H264")
        XCTAssertEqual(viewer.connection(for: chat)?.state, "connected")
        XCTAssertTrue(viewer.connectionReport.hasSuffix("VideoToolbox"), "decoded by VideoToolbox: \(viewer.connectionReport)")

        // Frames keep coming at the capture rate.
        let before = chatRenderer.count
        try await Task.sleep(for: .seconds(3))
        let rate = Double(chatRenderer.count - before) / 3
        print("WINDOWSTREAM decoded \(rate) frames a second from a 15 fps capture")
        XCTAssertGreaterThan(rate, 8)

        // Its content changes, it moves and turns, and it grows.
        feeds[chat]?.color = .green
        try await waitUntil("the chat's new content") { chatRenderer.latest?.left.near(.green) == true }
        let movedPlacement = SharedWindowPlacement(position: [0.5, 1.5, -1.0], orientation: simd_quatf(angle: .pi / 6, axis: [0, 1, 0]), size: [1.0, 0.625])
        sharer.updatePlacement(id: chat, movedPlacement)
        try await waitUntil("the chat's new place and size") { remoteChat.placement == movedPlacement }
        feeds[chat]?.width = 800
        feeds[chat]?.height = 500
        try await waitUntil("the chat's frames at the new size") {
            chatRenderer.latest.map { $0.width == 800 && $0.height == 500 && $0.left.near(.green) } == true
        }

        // A browser window shared at the same time is its own window, with its own pixels.
        let webPlacement = SharedWindowPlacement(position: [-0.9, 1.4, -1.1], orientation: simd_quatf(angle: -.pi / 6, axis: [0, 1, 0]), size: [0.9, 0.6])
        feeds[web] = Feed(sink: sharer.startSharing(id: web, kind: .browser, placement: webPlacement), color: .blue, width: 720, height: 480)
        try await waitUntil("the viewer lists the browser window") { self.remote(web, in: viewer) != nil }
        let remoteWeb = try XCTUnwrap(remote(web, in: viewer))
        XCTAssertEqual(remoteWeb.kind, .browser)
        XCTAssertEqual(viewer.remoteWindows.map(\.id), [chat, web])
        let webRenderer = Renderer()
        remoteWeb.setRenderer(webRenderer)
        try await waitUntil("decoded blue browser frames beside green chat frames") {
            webRenderer.latest?.left.near(.blue) == true && chatRenderer.latest?.left.near(.green) == true
        }
        XCTAssertEqual(webRenderer.latest?.width, 720)

        // A third participant joining while nothing changes still sees both windows at once.
        paused = true
        try await Task.sleep(for: .milliseconds(300))
        let lateSignaling = hub.join()
        let late = WindowStreamTransport(signaling: lateSignaling)
        try await waitUntil("the late participant lists both windows") { late.remoteWindows.count == 2 }
        let lateChat = Renderer(), lateWeb = Renderer()
        remote(chat, in: late)?.setRenderer(lateChat)
        remote(web, in: late)?.setRenderer(lateWeb)
        try await waitUntil("the late participant sees both windows unchanging") {
            lateChat.latest?.left.near(.green) == true && lateWeb.latest?.left.near(.blue) == true
        }
        XCTAssertEqual(remote(chat, in: late)?.placement, movedPlacement)
        paused = false

        // The late participant leaves: its windows go, and the others carry on.
        hub.leave(lateSignaling)
        late.end()
        XCTAssertTrue(late.remoteWindows.isEmpty)
        let lateFrames = lateChat.count
        let viewerFrames = webRenderer.count
        try await waitUntil("the browser window still streams to the viewer") { webRenderer.count > viewerFrames + 5 }
        XCTAssertEqual(lateChat.count, lateFrames, "no frame after leaving")

        // Detaching a renderer stops its frames at once.
        remoteWeb.setRenderer(nil)
        let detached = webRenderer.count
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(webRenderer.count, detached, "no frame after setRenderer(nil)")
        remoteWeb.setRenderer(webRenderer)

        // Unsharing the chat takes it off the viewer's list, and nothing of it comes back.
        let chatSink = feeds.removeValue(forKey: chat)!.sink
        sharer.stopSharing(id: chat)
        try await waitUntil("the chat window leaves the viewer's list") { self.remote(chat, in: viewer) == nil }
        let chatFrames = chatRenderer.count
        chatSink.send(Self.picture(.red, width: 640, height: 360), at: .zero)
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(chatRenderer.count, chatFrames, "no chat frame after it was unshared")
        XCTAssertNil(remote(chat, in: viewer))
        XCTAssertTrue(webRenderer.latest?.left.near(.blue) == true)

        // Sharing it again is a new share, which streams again.
        feeds[chat] = Feed(sink: sharer.startSharing(id: chat, kind: .chat, placement: chatPlacement), color: .red, width: 640, height: 360)
        try await waitUntil("the chat window is listed again") { self.remote(chat, in: viewer) != nil }
        let againRenderer = Renderer()
        remote(chat, in: viewer)?.setRenderer(againRenderer)
        try await waitUntil("red chat frames again") { againRenderer.latest?.left.near(.red) == true }
        XCTAssertEqual(remote(chat, in: viewer)?.placement, chatPlacement)

        // The sharer leaves: both its windows leave the viewer's list, and their frames stop.
        hub.leave(sharerSignaling)
        try await waitUntil("both windows go as their owner left") { viewer.remoteWindows.isEmpty }
        XCTAssertFalse(viewer.canShare)
        sharer.end()
        let webFrames = webRenderer.count, chatAgainFrames = againRenderer.count
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(webRenderer.count, webFrames, "no browser frame after its owner left")
        XCTAssertEqual(againRenderer.count, chatAgainFrames, "no chat frame after its owner left")
        XCTAssertEqual(viewer.connectionReport, "")

        // Ending the viewer's session leaves nothing behind.
        viewer.end()
        XCTAssertTrue(viewer.isEnded)
        XCTAssertFalse(viewer.canShare)
    }

    /// A participant joins while a window is shared, and the sharer's messages reach it before its
    /// own roster shows the sharer, as a late joiner's can in a session: its replies still reach the
    /// sharer, so the window shows without being shared again.
    func testALateJoinerWhoseRosterLagsStillGetsTheWindow() async throws {
        let hub = LoopbackSignalingHub()
        let sharer = WindowStreamTransport(signaling: hub.join())
        startFeeding()
        let window = UUID()
        let placement = SharedWindowPlacement(position: [0, 1.5, -1], orientation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), size: [0.6, 0.4])
        feeds[window] = Feed(sink: sharer.startSharing(id: window, kind: .chat, placement: placement), color: .blue, width: 480, height: 320)
        let lateSignaling = hub.join(seesRosterLate: true)
        let late = WindowStreamTransport(signaling: lateSignaling)
        try await waitUntil("the late joiner lists the window") { late.remoteWindows.first?.id == window }
        let renderer = Renderer()
        late.remoteWindows.first?.setRenderer(renderer)
        try await waitUntil("its decoded frames while its roster still lags") { renderer.latest?.left.near(.blue) == true }
        XCTAssertFalse(late.canShare, "the late joiner's roster has not shown the sharer yet")
        print("WINDOWSTREAM roster lagging: sharer \(sharer.connectionReport); late \(late.connectionReport)")
        hub.showRoster(to: lateSignaling)
        try await waitUntil("the late joiner's roster catches up") { late.canShare }
        let frames = renderer.count
        try await waitUntil("frames keep coming") { renderer.count > frames + 5 }
        XCTAssertEqual(late.remoteWindows.count, 1)
        late.end()
        sharer.end()
    }

    /// The app's stand-in session: what the app shares comes back as what the simulated
    /// participant receives, and the participant leaving or the session ending clears it.
    func testTheStandInStreamsToASimulatedParticipant() async throws {
        let streams = StandInWindowStreams()
        try await waitUntil("the stand-in can share") { streams.canShare }
        startFeeding()
        let window = UUID()
        let placement = SharedWindowPlacement(position: [0, 1.5, -1], orientation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), size: [0.6, 0.4])
        feeds[window] = Feed(sink: streams.startSharing(id: window, kind: .browser, placement: placement), color: .blue, width: 480, height: 320)
        try await waitUntil("the simulated participant lists it") { streams.remoteWindows.first?.id == window }
        let renderer = Renderer()
        streams.remoteWindows.first?.setRenderer(renderer)
        try await waitUntil("its decoded frames") { renderer.latest?.left.near(.blue) == true }
        try await waitUntil("the report shows both connections with their codec") {
            streams.report.contains("send ") && streams.report.contains("recv ") && streams.report.contains("video/H264")
        }
        print("WINDOWSTREAM stand-in report: \(streams.report)")
        UITestControls.actions["Simulated Peer Leaves"]?()
        try await waitUntil("the window goes as the participant leaves") { streams.remoteWindows.isEmpty && !streams.canShare }
        streams.end()
        XCTAssertNil(UITestControls.actions["Simulated Peer Leaves"])
        XCTAssertEqual(streams.report, "")
    }

    // MARK: Helpers

    private func remote(_ id: UUID, in transport: WindowStreamTransport) -> (any RemoteSharedWindow)? {
        transport.remoteWindows.first { $0.id == id }
    }

    private func startFeeding() {
        feeding = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if !self.paused {
                    for feed in self.feeds.values {
                        feed.sink.send(Self.picture(feed.color, width: feed.width, height: feed.height),
                                       at: CMClockGetTime(CMClockGetHostTimeClock()))
                    }
                }
                try? await Task.sleep(for: .milliseconds(66))
            }
        }
    }

    private func waitUntil(_ what: String, timeout: Duration = .seconds(20), _ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < end else {
                XCTFail("Waited for \(what)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    nonisolated static func fourCC(_ format: OSType) -> String {
        String(bytes: [24, 16, 8, 0].map { UInt8((format >> $0) & 0xff) }, encoding: .ascii) ?? "\(format)"
    }

    /// A BGRA picture as a window snapshot gives it: the left half one color, the right white.
    nonisolated static func picture(_ color: Color, width: Int, height: Int) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer)
        let pixels = buffer!
        CVPixelBufferLockBaseAddress(pixels, [])
        let base = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        for y in 0..<height {
            let row = base + y * stride
            for x in 0..<width {
                let c = x < width / 2 ? color : .white
                row[4 * x] = UInt8(c.b); row[4 * x + 1] = UInt8(c.g); row[4 * x + 2] = UInt8(c.r); row[4 * x + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        return pixels
    }

    /// The colors at the middle of each half of a decoded frame.
    nonisolated static func sample(_ pixels: CVPixelBuffer) -> (left: Color, right: Color, width: Int, height: Int) {
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let format = CVPixelBufferGetPixelFormatType(pixels)
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        func color(x: Int, y: Int) -> Color {
            if format == kCVPixelFormatType_32BGRA {
                let p = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self) + y * CVPixelBufferGetBytesPerRow(pixels) + 4 * x
                return Color(r: Int(p[2]), g: Int(p[1]), b: Int(p[0]))
            }
            let luma = CVPixelBufferGetBaseAddressOfPlane(pixels, 0)!.assumingMemoryBound(to: UInt8.self)
            let chroma = CVPixelBufferGetBaseAddressOfPlane(pixels, 1)!.assumingMemoryBound(to: UInt8.self)
            let yValue = Double(luma[y * CVPixelBufferGetBytesPerRowOfPlane(pixels, 0) + x])
            let c = chroma + (y / 2) * CVPixelBufferGetBytesPerRowOfPlane(pixels, 1) + (x / 2) * 2
            let cb = Double(c[0]) - 128, cr = Double(c[1]) - 128
            let full = format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            let l = full ? yValue : (yValue - 16) * 255 / 219
            let k = full ? 1.0 : 255.0 / 224
            func clamp(_ v: Double) -> Int { Int(max(0, min(255, v.rounded()))) }
            return Color(r: clamp(l + 1.402 * k * cr), g: clamp(l - 0.344136 * k * cb - 0.714136 * k * cr), b: clamp(l + 1.772 * k * cb))
        }
        return (color(x: width / 4, y: height / 2), color(x: 3 * width / 4, y: height / 2), width, height)
    }
}
