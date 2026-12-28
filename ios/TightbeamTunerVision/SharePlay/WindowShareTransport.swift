import CoreMedia
import CoreVideo
import Foundation
import simd

// Proposed contract between window sharing (capture, chrome, viewer) and the SharePlay transport
// (metadata/signaling over GroupSessionMessenger, WebRTC peer connections). Only this file is shared.

/// Which kind of local window is shared. Nothing else describes it on the wire: no title, URL or chat text.
enum SharedWindowKind: String, Codable, Sendable { case chat, browser }

/// Where a shared window is and how big, in the shared Immersive Space's root coordinates.
struct SharedWindowPlacement: Codable, Equatable, Sendable {
    var position: SIMD3<Float>        // meters, window center
    var orientation: simd_quatf       // window faces +z of this rotation
    var size: SIMD2<Float>            // meters, width x height of the window face

    init(position: SIMD3<Float>, orientation: simd_quatf, size: SIMD2<Float>) {
        self.position = position
        self.orientation = orientation
        self.size = size
    }

    private enum CodingKeys: String, CodingKey { case position, orientation, size }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        position = try container.decode(SIMD3<Float>.self, forKey: .position)
        orientation = simd_quatf(vector: try container.decode(SIMD4<Float>.self, forKey: .orientation))
        size = try container.decode(SIMD2<Float>.self, forKey: .size)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(position, forKey: .position)
        try container.encode(orientation.vector, forKey: .orientation)   // x, y, z, w
        try container.encode(size, forKey: .size)
    }
}

/// Frames from one shared window go here, from the capture queue (never the main actor).
/// Pixel buffers are IOSurface-backed 32BGRA; width/height may change between frames.
protocol SharedWindowFrameSink: AnyObject, Sendable {
    func send(_ pixelBuffer: CVPixelBuffer, at time: CMTime)
}

/// Decoded frames of one remote window, delivered on a transport thread (never awaited on the main actor).
/// The transport hands over CVPixelBuffer in 32BGRA or 420YpCbCr8BiPlanar(Full|Video)Range.
protocol SharedWindowFrameRenderer: AnyObject, Sendable {
    func render(_ pixelBuffer: CVPixelBuffer, rotation: Int)
}

/// One window another participant shares with this person.
@MainActor
protocol RemoteSharedWindow: AnyObject {
    var id: UUID { get }
    var ownerParticipantID: UUID { get }   // GroupSession participant id
    var kind: SharedWindowKind { get }
    var placement: SharedWindowPlacement { get }   // observable: follows the sharer's updates
    /// At most one renderer; nil detaches. After detaching, the old renderer gets no further frames.
    func setRenderer(_ renderer: (any SharedWindowFrameRenderer)?)
}

/// The transport, owned by SharePlay. Observable (@Observable class conforming).
@MainActor
protocol WindowShareTransport: AnyObject {
    /// A session is joined and others can receive shared windows.
    var canShare: Bool { get }
    /// Windows others share, in arrival order. A window leaves this list when its sharer unshares,
    /// closes it, or leaves, or when this person leaves or the session ends.
    var remoteWindows: [any RemoteSharedWindow] { get }

    /// Starts sending one local window to every other participant; returns where its frames go.
    func startSharing(id: UUID, kind: SharedWindowKind, placement: SharedWindowPlacement) -> any SharedWindowFrameSink
    func updatePlacement(id: UUID, _ placement: SharedWindowPlacement)
    /// Stops the track and its connections. Frames sent after this are dropped.
    func stopSharing(id: UUID)
}
