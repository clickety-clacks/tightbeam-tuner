import Observation
import RealityKit
import SwiftUI

/// Window sharing in the Immersive Space during SharePlay. A person can share one of their own chat
/// or browser windows: its pixels, and where it is and how big, go to the others through the
/// SharePlay window streaming transport, and each of them sees it as a read-only window in the same
/// place in the shared space. Nothing else of the window goes: no chat, address, title or key; the
/// transport knows each shared window by a random id.
///
/// Sharing stops when the person stops it, closes the window, leaves the Immersive Space, or the
/// SharePlay session ends. A window someone else shares is shown from when the transport says it is
/// shared until it says it ended, and kept meanwhile even while this person is outside the space.
@MainActor @Observable
final class WindowSharing {
    /// The shared space's own origin, in the Immersive Space while it is open. Placements are relative to it.
    let spaceRoot = Entity()
    /// What windows others share are under: the space's origin, but for UI tests on one device,
    /// which can set it aside from the windows it mirrors (`TUNER_UITEST_SHARED_VIEWER_OFFSET`).
    let viewerRoot = Entity()
    private(set) var sharedKeys: Set<String> = []
    /// Where this person's windows are shared, and where windows others share come from: the same
    /// transport, but for UI tests on one device, which view through a second peer.
    @ObservationIgnored private weak var sharingTransport: WindowStreamTransport?
    @ObservationIgnored private weak var viewingTransport: WindowStreamTransport?
    private var isSessionActive = false
    @ObservationIgnored private var producers: [String: SharedWindowProducer] = [:]
    @ObservationIgnored private var viewers: [SharedWindowID: SharedWindowViewer] = [:]
    /// The widest a frame is, in pixels; narrower windows go at one pixel a point.
    static let maximumFrameWidth: CGFloat = 1280
    static let framesPerSecond: Double = 12

    init() {
        spaceRoot.name = "shared-space-root"
        viewerRoot.name = "shared-window-viewers"
        spaceRoot.addChild(viewerRoot)
        #if DEBUG
        if let offset = ProcessInfo.processInfo.environment["TUNER_UITEST_SHARED_VIEWER_OFFSET"]?
            .split(separator: ",").compactMap({ Float($0) }), offset.count == 3 {
            viewerRoot.position = SIMD3(offset[0], offset[1], offset[2])
        }
        UITestControls.windowSharing = self
        #endif
    }

    /// Share is offered for this person's own chat and browser windows while a session can take it.
    var canShare: Bool { isSessionActive }

    func isShared(_ key: String) -> Bool { sharedKeys.contains(key) }

    /// Follows SharePlay's window streaming transport for as long as the app runs.
    func follow(_ sharePlay: SpatialPersonaSharePlay) {
        withObservationTracking {
            #if DEBUG
            // On one device in UI tests, what a second peer receives is what is shown.
            attach(sharing: sharePlay.streams, viewing: sharePlay.uiTestPeerStreams ?? sharePlay.streams)
            #else
            attach(sharing: sharePlay.streams, viewing: sharePlay.streams)
            #endif
        } onChange: { [weak self, weak sharePlay] in
            Task { @MainActor in
                guard let self, let sharePlay else { return }
                self.follow(sharePlay)
            }
        }
    }

    /// Follows the session's transport: a new one, or none, ends what the last one carried.
    func attach(sharing: WindowStreamTransport?, viewing: WindowStreamTransport?) {
        if sharing !== sharingTransport {
            stopAll()
            sharingTransport = sharing
        }
        isSessionActive = sharing != nil
        guard viewing !== viewingTransport else { return }
        viewingTransport?.onEvent = nil
        for id in Array(viewers.keys) { removeViewer(id) }
        viewingTransport = viewing
        viewing?.onEvent = { [weak self] event in self?.handle(event) }
    }

    /// Starts or stops sharing a window. `source` gives its pixels.
    func toggle(_ key: String, kind: SharedWindowKind, source: @autoclosure () -> any SharedWindowCaptureSource) {
        if producers[key] != nil {
            stop(key)
        } else if let transport = sharingTransport {
            producers[key] = SharedWindowProducer(kind: kind, source: source(), transport: transport)
            sharedKeys.insert(key)
        }
    }

    func stop(_ key: String) {
        producers.removeValue(forKey: key)?.stop()
        sharedKeys.remove(key)
    }

    func stopAll() {
        for key in Array(producers.keys) { stop(key) }
    }

    /// Each frame in the Immersive Space: stops sharing windows that have closed and keeps each
    /// shared window's place up to date. `face` gives an open window's face entity by key.
    func step(face: (String) -> Entity?) {
        for (key, producer) in producers {
            guard let face = face(key) else {
                stop(key)
                continue
            }
            producer.updatePlacement(face: face, in: spaceRoot)
        }
    }

    /// Leaving the Immersive Space: this person's windows are no longer shared. Windows others
    /// share stay listed, to be shown again when the space opens.
    func leaveSpace() {
        stopAll()
        spaceRoot.removeFromParent()
    }

    private func handle(_ event: RemoteWindowEvent) {
        switch event {
        case .shared(let id, let placement):
            removeViewer(id)
            guard let transport = viewingTransport else { return }
            let viewer = SharedWindowViewer(id: id, placement: placement, transport: transport)
            viewers[id] = viewer
            viewerRoot.addChild(viewer.entity)
        case .moved(let id, let placement):
            viewers[id]?.apply(placement)
        case .ended(let id, _):
            removeViewer(id)
        }
    }

    private func removeViewer(_ id: SharedWindowID) {
        viewers.removeValue(forKey: id)?.detach(from: viewingTransport)
    }

    #if DEBUG
    var testReport: SharedWindowsTestReport {
        SharedWindowsTestReport(
            canShare: canShare,
            shared: producers.mapValues { $0.testReport },
            viewers: viewers.values.map { viewer in
                SharedWindowsTestReport.Viewer(
                    id: viewer.id.window, owner: viewer.id.owner.uuidString,
                    frames: viewer.presentedFrames, frameSize: [viewer.lastFrameSize.width, viewer.lastFrameSize.height],
                    placement: viewer.shownPlacement, isInSpace: viewer.entity.scene != nil,
                    showsTexture: viewer.showsTexture, signature: viewer.shownSignature()
                )
            }.sorted { $0.id < $1.id }
        )
    }
    #endif
}

/// Which kind of window is shared, for this device's own reports; it is not sent.
enum SharedWindowKind: String, Sendable { case chat, browser }

/// One window being shared: its frames, about twelve a second with one at a time on its way, and
/// its place in the shared space whenever that changes. It is shared once its first frame is drawn,
/// so the others never see it without its size.
@MainActor
private final class SharedWindowProducer {
    /// Random, and all the transport knows of the window.
    let window = UUID().uuidString
    let kind: SharedWindowKind
    private weak var transport: WindowStreamTransport?
    private let source: any SharedWindowCaptureSource
    private var publisher: (any WindowStreamPublisher)?
    private let pool = SharedWindowPixelPool()
    private let sender = FrameSender()
    private var task: Task<Void, Never>?
    private weak var face: Entity?
    private weak var spaceRoot: Entity?
    private var content: (rect: CGRect, window: CGSize)?
    private var placement: SharedWindowPlacement?
    private var mainActorSeconds: [Double] = []
    private var isStopped = false

    init(kind: SharedWindowKind, source: any SharedWindowCaptureSource, transport: WindowStreamTransport) {
        self.kind = kind
        self.source = source
        self.transport = transport
        task = Task { [weak self] in await self?.run() }
    }

    func stop() {
        isStopped = true
        task?.cancel()
        task = nil
        sender.stop()
        publisher?.stop()
        publisher = nil
    }

    private func run() async {
        let interval = 1 / WindowSharing.framesPerSecond
        while !Task.isCancelled {
            let started = CACurrentMediaTime()
            let width = content?.rect.width ?? 0
            let scale = width > 0 ? min(1, WindowSharing.maximumFrameWidth / width) : 1
            if let frame = await source.capture(into: pool, scale: scale), !Task.isCancelled, !isStopped {
                content = (frame.contentRect, frame.windowSize)
                mainActorSeconds.append(frame.mainActorSeconds)
                if mainActorSeconds.count > 30 { mainActorSeconds.removeFirst() }
                if publisher == nil, let placement = currentPlacement(), let transport {
                    self.placement = placement
                    publisher = transport.share(window: window, placement: placement)
                }
                if let publisher { sender.send(frame.pixelBuffer, to: publisher) }
            }
            let rest = interval - (CACurrentMediaTime() - started)
            try? await Task.sleep(for: .seconds(max(0.005, rest)))
        }
    }

    /// Where the shared part of the window is in the shared space, and how big.
    func updatePlacement(face: Entity, in spaceRoot: Entity) {
        self.face = face
        self.spaceRoot = spaceRoot
        guard let publisher, let next = currentPlacement(),
              placement.map({ !$0.isClose(to: next) }) ?? true else { return }
        placement = next
        publisher.move(to: next)
    }

    private func currentPlacement() -> SharedWindowPlacement? {
        guard let content, let face, let spaceRoot else { return nil }
        let matrix = face.transformMatrix(relativeTo: spaceRoot)
        let ppm = ImmersiveSpotlightHUD.pointsPerMeter
        let axes = [matrix.columns.0, matrix.columns.1, matrix.columns.2].map { SIMD3($0.x, $0.y, $0.z) }
        let scale = simd_length(axes[0])
        guard scale > 0 else { return nil }
        let offset = SIMD4(Float(content.rect.midX - content.window.width / 2) / ppm,
                           Float(content.window.height / 2 - content.rect.midY) / ppm, 0, 1)
        let center = matrix * offset
        let rotation = simd_quatf(simd_float3x3(axes[0] / scale, axes[1] / scale, axes[2] / scale)).normalized
        return SharedWindowPlacement(
            position: SIMD3(center.x, center.y, center.z), orientation: rotation.vector,
            size: SIMD2(Float(content.rect.width), Float(content.rect.height)) / ppm * scale
        )
    }

    #if DEBUG
    var testReport: SharedWindowsTestReport.Shared {
        SharedWindowsTestReport.Shared(
            id: window, kind: kind.rawValue, isPublished: publisher != nil, frames: sender.sentFrames,
            placement: placement.map(\.testArray) ?? [],
            mainActorMilliseconds: mainActorSeconds.isEmpty ? 0 : mainActorSeconds.reduce(0, +) / Double(mainActorSeconds.count) * 1000,
            signature: sender.lastSignature
        )
    }
    #endif
}

/// Hands frames to the transport off the main actor, one at a time: a frame that finds the last one
/// still on its way is dropped.
private final class FrameSender: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Shared window frames", qos: .userInitiated)
    private let lock = NSLock()
    private var isSending = false
    private var isStopped = false
    private var sent = 0
    private var signature: SharedWindowSignature?

    var sentFrames: Int { lock.withLock { sent } }
    var lastSignature: SharedWindowSignature? { lock.withLock { signature } }

    func stop() { lock.withLock { isStopped = true } }

    func send(_ buffer: CVPixelBuffer, to publisher: any WindowStreamPublisher) {
        let proceed = lock.withLock {
            guard !isSending, !isStopped else { return false }
            isSending = true
            return true
        }
        guard proceed else { return }
        nonisolated(unsafe) let buffer = buffer
        queue.async { [self] in
            let stopped = lock.withLock { isStopped }
            if !stopped {
                publisher.send(buffer, timestampNs: Int64(CACurrentMediaTime() * 1_000_000_000))
            }
            #if DEBUG
            let made = stopped ? nil : SharedWindowSignature.of(buffer)
            #else
            let made: SharedWindowSignature? = nil
            #endif
            lock.withLock {
                isSending = false
                if !stopped {
                    sent += 1
                    signature = made
                }
            }
        }
    }
}

extension SharedWindowPlacement {
    func isClose(to other: SharedWindowPlacement) -> Bool {
        simd_distance(position, other.position) < 0.0005
            && abs(simd_dot(orientation, other.orientation)) > 0.99999
            && simd_distance(size, other.size) < 0.0005
    }

    /// Position, orientation (x, y, z, w) and size in meters.
    var testArray: [Float] {
        [position.x, position.y, position.z, orientation.x, orientation.y, orientation.z, orientation.w, size.x, size.y]
    }
}

#if DEBUG
struct SharedWindowsTestReport: Codable, Equatable {
    struct Shared: Codable, Equatable {
        /// The window's random id, as the transport has it.
        var id: String
        var kind: String
        var isPublished: Bool
        var frames: Int
        /// Position, orientation (x, y, z, w) and size in meters, in the shared space.
        var placement: [Float]
        var mainActorMilliseconds: Double
        var signature: SharedWindowSignature?
    }

    struct Viewer: Codable, Equatable {
        var id: String
        var owner: String
        var frames: Int
        var frameSize: [Int]
        /// Position, orientation (x, y, z, w) and the picture's size in meters, under the viewers' root.
        var placement: [Float]
        var isInSpace: Bool
        var showsTexture: Bool
        /// Read back from the picture's texture.
        var signature: SharedWindowSignature?
    }

    var canShare = false
    var shared: [String: Shared] = [:]
    var viewers: [Viewer] = []
}
#endif
