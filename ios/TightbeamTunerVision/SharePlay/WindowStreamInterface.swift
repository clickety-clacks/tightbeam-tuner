import CoreVideo
import Foundation

// The window streaming transport's interface to the rest of Tuner. Windows are captured
// and shown elsewhere; this side moves their pixels between SharePlay participants over
// peer-to-peer WebRTC and their placement over the SharePlay messenger. Nothing here
// names WebRTC: its types stay inside the transport.

/// A shared window, named by the participant that owns it.
struct SharedWindowID: Hashable, Codable, Sendable, CustomStringConvertible {
    /// The owner's SharePlay participant.
    var owner: UUID
    /// The window's id in the owner's app, opaque to the transport.
    var window: String

    var description: String { "\(owner.uuidString.prefix(8))/\(window)" }
}

/// Where a shared window is in the shared Immersive Space, and how big it is.
struct SharedWindowPlacement: Codable, Equatable, Sendable {
    /// The window's center in the Immersive Space, in meters.
    var position: SIMD3<Float>
    /// The window's orientation as a quaternion's vector (imaginary x, y, z, real w).
    var orientation: SIMD4<Float>
    /// The window's width and height, in meters.
    var size: SIMD2<Float>
}

/// One decoded frame of a remote window.
struct RemoteWindowFrame: @unchecked Sendable {
    var window: SharedWindowID
    /// The decoded pixels: biplanar 4:2:0 (NV12) or 32BGRA, as the decoder gives them.
    var pixelBuffer: CVPixelBuffer
    /// The sharer's timestamp for the frame, in nanoseconds.
    var timestampNs: Int64
}

/// Why a remote window went away.
enum SharedWindowEnd: Equatable, Sendable {
    /// Its owner stopped sharing it or closed it.
    case unshared
    /// Its owner left the SharePlay session.
    case ownerLeft
    /// This device left or the session ended.
    case sessionEnded
    /// Its connection failed and could not be restored.
    case failed(String)
}

/// What happens to remote windows, in order, on the main actor.
enum RemoteWindowEvent: Equatable, Sendable {
    case shared(SharedWindowID, SharedWindowPlacement)
    case moved(SharedWindowID, SharedWindowPlacement)
    case ended(SharedWindowID, SharedWindowEnd)
}

/// The transport's messages between participants: placements and targeted SDP and ICE.
/// Opaque outside the transport; signaling only carries them.
struct WindowStreamMessage: Codable, Sendable, Equatable {
    var payload: Data
}

/// Carries the transport's messages. In a session this is the GroupSessionMessenger;
/// tests inject their own to connect transports without FaceTime.
@MainActor protocol WindowStreamSignaling: AnyObject {
    /// This device's participant id.
    var localParticipant: UUID { get }
    /// Starts delivering the other participants, whenever they change, and messages
    /// sent to this participant.
    func start(participants: @escaping @MainActor (Set<UUID>) -> Void,
               received: @escaping @MainActor (WindowStreamMessage, _ from: UUID) -> Void)
    /// Sends a message to just these participants.
    func send(_ message: WindowStreamMessage, to participants: Set<UUID>)
    /// Stops delivery; nothing is delivered after it returns.
    func stop()
}

/// A local window being shared. Ends when stopped or when the transport ends.
protocol WindowStreamPublisher: AnyObject, Sendable {
    var id: SharedWindowID { get }
    /// Offers a captured frame. Any thread; a frame is dropped while the previous one is
    /// still being taken, so callers need not pace themselves beyond their capture rate.
    func send(_ pixelBuffer: CVPixelBuffer, timestampNs: Int64)
    /// Tells viewers the window's new place or size.
    @MainActor func move(to placement: SharedWindowPlacement)
    /// Stops sharing: viewers get `.ended(.unshared)`, and later frames are ignored.
    @MainActor func stop()
}
