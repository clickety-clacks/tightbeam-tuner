import Foundation
import Observation

#if DEBUG
/// Window streaming in a stand-in SharePlay session (`TUNER_UITEST_SHAREPLAY=streaming`): the
/// app's transport shares to a second, simulated participant in the same app, over real WebRTC
/// connections, with loopback signaling in place of the messenger. What that participant receives
/// and decodes is what the app shows as remote windows, so a UI test sees shared windows come back.
/// Pressing "Simulated Peer Leaves" (`UITestControls`) takes the simulated participant out.
@MainActor @Observable
final class StandInWindowStreams: WindowShareTransport {
    @ObservationIgnored private let hub = LoopbackSignalingHub()
    @ObservationIgnored private let peerSignaling: LoopbackSignaling
    private let sharer: WindowStreamTransport
    private let peer: WindowStreamTransport

    init() {
        sharer = WindowStreamTransport(signaling: hub.join())
        peerSignaling = hub.join()
        peer = WindowStreamTransport(signaling: peerSignaling)
        UITestControls.actions["Simulated Peer Leaves"] = { [weak self] in self?.peerLeaves() }
    }

    var canShare: Bool { sharer.canShare }
    var remoteWindows: [any RemoteSharedWindow] { peer.remoteWindows }

    func startSharing(id: UUID, kind: SharedWindowKind, placement: SharedWindowPlacement) -> any SharedWindowFrameSink {
        sharer.startSharing(id: id, kind: kind, placement: placement)
    }

    func updatePlacement(id: UUID, _ placement: SharedWindowPlacement) { sharer.updatePlacement(id: id, placement) }

    func stopSharing(id: UUID) { sharer.stopSharing(id: id) }

    /// Both ends' connections, the app's first.
    var report: String {
        [sharer.connectionReport, peer.connectionReport].filter { !$0.isEmpty }.joined(separator: "; ")
    }

    private func peerLeaves() {
        UITestControls.actions["Simulated Peer Leaves"] = nil
        hub.leave(peerSignaling)
        peer.end()
    }

    func end() {
        UITestControls.actions["Simulated Peer Leaves"] = nil
        sharer.end()
        peer.end()
    }
}

/// Connects transports in one process without FaceTime, for checks: each member is a
/// participant, and messages go only to the participants they are sent to, a turn later, as
/// the messenger delivers them.
@MainActor
final class LoopbackSignalingHub {
    private var members: [UUID: LoopbackSignaling] = [:]

    /// A new participant, seen by everyone once it starts.
    func join() -> LoopbackSignaling {
        let member = LoopbackSignaling(hub: self)
        members[member.localParticipant] = member
        return member
    }

    /// Takes a participant out, as when it leaves the session.
    func leave(_ member: LoopbackSignaling) {
        members[member.localParticipant] = nil
        member.stop()
        changed()
    }

    fileprivate func changed() {
        let started = Set(members.values.filter(\.isStarted).map(\.localParticipant))
        for member in members.values where member.isStarted { member.participants?(started) }
    }

    fileprivate func deliver(_ message: WindowStreamMessage, from sender: UUID, to recipients: Set<UUID>) {
        guard let copy = try? JSONDecoder().decode(WindowStreamMessage.self, from: JSONEncoder().encode(message)) else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.members[sender] != nil else { return }
                for id in recipients { self.members[id]?.receive(copy, from: sender) }
            }
        }
    }
}

@MainActor
final class LoopbackSignaling: WindowStreamSignaling {
    let localParticipant = UUID()
    private weak var hub: LoopbackSignalingHub?
    fileprivate var participants: (@MainActor (Set<UUID>) -> Void)?
    private var received: (@MainActor (WindowStreamMessage, UUID) -> Void)?
    fileprivate private(set) var isStarted = false

    fileprivate init(hub: LoopbackSignalingHub) { self.hub = hub }

    func start(participants: @escaping @MainActor (Set<UUID>) -> Void,
               received: @escaping @MainActor (WindowStreamMessage, UUID) -> Void) {
        self.participants = participants
        self.received = received
        isStarted = true
        hub?.changed()
    }

    func send(_ message: WindowStreamMessage, to participants: Set<UUID>) {
        guard isStarted else { return }
        hub?.deliver(message, from: localParticipant, to: participants)
    }

    fileprivate func receive(_ message: WindowStreamMessage, from sender: UUID) {
        guard isStarted else { return }
        received?(message, sender)
    }

    func stop() {
        isStarted = false
        participants = nil
        received = nil
    }
}
#endif
