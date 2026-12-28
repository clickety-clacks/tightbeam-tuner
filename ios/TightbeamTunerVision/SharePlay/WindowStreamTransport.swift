@preconcurrency import LiveKitWebRTC
import CoreMedia
import CoreVideo
import Foundation
import Observation
import os

/// Streams shared windows between the participants of a SharePlay session.
///
/// Each shared window goes to each other participant over its own peer-to-peer WebRTC
/// connection carrying one video track, sent one way: H.264 first, through VideoToolbox, with
/// public STUN to find a direct path. The SharePlay messenger (any `WindowStreamSignaling`) carries
/// only each sharer's list of shared windows, with their kind and placement, and the SDP and ICE
/// meant for one connection, sent to just its other end. Pixels never go through the messenger.
///
/// Every window and connection has a generation, counted up by its sharer, so a message or a
/// callback that belongs to an ended window or a replaced connection is dropped instead of
/// bringing it back.
@MainActor @Observable
final class WindowStreamTransport: WindowShareTransport {
    /// Other participants in the session.
    private var participants: Set<UUID> = []
    private(set) var isEnded = false
    private var remotes: [RemoteWindow] = []

    var canShare: Bool { !isEnded && !participants.isEmpty }
    var remoteWindows: [any RemoteSharedWindow] { remotes }

    @ObservationIgnored private let signaling: any WindowStreamSignaling
    @ObservationIgnored private let local: UUID
    /// Participants who left, whose late messages are ignored until they come back.
    @ObservationIgnored private var departed: Set<UUID> = []
    @ObservationIgnored private var shares: [UUID: LocalShare] = [:]
    /// The newest generation of each remote window that ended, so nothing older brings it back.
    @ObservationIgnored private var retired: [WindowKey: Int] = [:]
    /// The newest window list taken from each sharer.
    @ObservationIgnored private var listSeq: [UUID: Int] = [:]
    @ObservationIgnored private var links: [LinkKey: Link] = [:]
    /// Candidates that came before their connection's offer.
    @ObservationIgnored private var earlyCandidates: [LinkKey: [LKRTCIceCandidate]] = [:]
    @ObservationIgnored private var counter: Int

    init(signaling: any WindowStreamSignaling) {
        self.signaling = signaling
        local = signaling.localParticipant
        // Counted from the time, so generations still go up if Tuner restarts during the session.
        counter = Int(Date().timeIntervalSince1970 * 1000)
        signaling.start(
            participants: { [weak self] in self?.participantsChanged($0) },
            received: { [weak self] message, from in self?.received(message, from: from) })
    }

    // MARK: Sharing

    /// Starts sending a local window to every other participant. Sharing a window again
    /// replaces its earlier share.
    func startSharing(id: UUID, kind: SharedWindowKind, placement: SharedWindowPlacement) -> any SharedWindowFrameSink {
        let share = LocalShare(id: id, kind: kind, generation: next(), placement: placement)
        guard !isEnded else {
            share.end()
            return share
        }
        if let old = shares[id] { close(old) }
        shares[id] = share
        announce(to: participants)
        for viewer in participants { open(share, to: viewer) }
        return share
    }

    func updatePlacement(id: UUID, _ placement: SharedWindowPlacement) {
        guard let share = shares[id], share.placement != placement else { return }
        share.placement = placement
        announce(to: participants)
    }

    func stopSharing(id: UUID) {
        guard let share = shares.removeValue(forKey: id) else { return }
        close(share)
        announce(to: participants)
    }

    private func close(_ share: LocalShare) {
        share.end()
        for key in share.links.values { links.removeValue(forKey: key)?.close() }
        share.links = [:]
    }

    private func announce(to viewers: Set<UUID>) {
        guard !viewers.isEmpty else { return }
        let windows = shares.values.map {
            Announce(window: $0.id, kind: $0.kind, generation: $0.generation, placement: $0.placement)
        }
        send(.windows(seq: next(), generation: counter, windows: windows), to: viewers)
    }

    private func open(_ share: LocalShare, to viewer: UUID) {
        let key = LinkKey(sharer: local, connection: next())
        let link = Link(key: key, peer: viewer, window: share.id, generation: share.generation, isSharer: true, transport: self)
        guard let peerConnection = WebRTC.peerConnection(delegate: link) else { return }
        link.peerConnection = peerConnection
        let options = LKRTCRtpTransceiverInit()
        options.direction = .sendOnly
        options.streamIds = [share.id.uuidString]
        guard let transceiver = peerConnection.addTransceiver(with: share.track, init: options) else {
            peerConnection.close()
            return
        }
        WebRTC.preferH264(transceiver)
        // Text stays sharp: when the link is short of bandwidth the frame rate gives way, not the size.
        let parameters = transceiver.sender.parameters
        parameters.degradationPreference = NSNumber(value: LKRTCDegradationPreference.maintainResolution.rawValue)
        transceiver.sender.parameters = parameters
        links[key] = link
        share.links[viewer] = key
        peerConnection.offer(for: WebRTC.constraints) { [weak self] description, error in
            let sdp = description?.sdp
            let failure = error?.localizedDescription
            Task { @MainActor in self?.offerCreated(key, link: link, sdp: sdp, error: failure) }
        }
    }

    private func offerCreated(_ key: LinkKey, link: Link, sdp: String?, error: String?) {
        guard links[key] === link, let peerConnection = link.peerConnection else { return }
        guard let sdp else { return log("offer for \(link.window) failed: \(error ?? "no SDP")") }
        peerConnection.setLocalDescription(LKRTCSessionDescription(type: .offer, sdp: sdp)) { [weak self] error in
            let failure = error?.localizedDescription
            Task { @MainActor in
                guard let self, self.links[key] === link, let share = self.shares[link.window],
                      share.generation == link.generation else { return }
                if let failure { return self.log("setting the offer for \(link.window) failed: \(failure)") }
                self.send(.offer(window: share.id, kind: share.kind, generation: link.generation, connection: key.connection,
                                 placement: share.placement, sdp: sdp), to: [link.peer])
            }
        }
    }

    // MARK: Viewing

    private func received(_ message: WindowStreamMessage, from sender: UUID) {
        guard !isEnded, sender != local, !departed.contains(sender),
              let wire = try? JSONDecoder().decode(Wire.self, from: message.payload) else { return }
        switch wire {
        case let .windows(seq, generation, windows):
            receivedList(windows, seq: seq, generation: generation, from: sender)
        case let .offer(window, kind, generation, connection, placement, sdp):
            receivedOffer(WindowKey(owner: sender, window: window), kind: kind, generation: generation,
                          connection: connection, placement: placement, sdp: sdp)
        case let .answer(connection, sdp):
            receivedAnswer(LinkKey(sharer: local, connection: connection), sdp: sdp, from: sender)
        case let .candidate(connection, toSharer, sdp, mid, index):
            let key = LinkKey(sharer: toSharer ? local : sender, connection: connection)
            let candidate = LKRTCIceCandidate(sdp: sdp, sdpMLineIndex: index, sdpMid: mid)
            if let link = links[key] {
                guard link.peer == sender else { return }
                link.add(candidate)
            } else if !toSharer {
                earlyCandidates[key, default: []].append(candidate)
            }
        }
    }

    private func receivedList(_ windows: [Announce], seq: Int, generation: Int, from owner: UUID) {
        guard seq > listSeq[owner, default: 0] else { return }
        listSeq[owner] = seq
        let listed = Set(windows.map(\.window))
        for remote in remotes where remote.ownerParticipantID == owner && !listed.contains(remote.id)
            && remote.generation <= generation {
            endRemote(remote.key, why: "unshared")
        }
        for announce in windows {
            remoteSeen(WindowKey(owner: owner, window: announce.window), kind: announce.kind,
                       generation: announce.generation, placement: announce.placement)
        }
    }

    /// Takes a remote window's newest generation and placement. Nil when it is older than what is known.
    @discardableResult
    private func remoteSeen(_ key: WindowKey, kind: SharedWindowKind, generation: Int,
                            placement: SharedWindowPlacement) -> RemoteWindow? {
        if let retired = retired[key], generation <= retired { return nil }
        guard let remote = remotes.first(where: { $0.key == key }) else {
            let remote = RemoteWindow(key: key, kind: kind, generation: generation, placement: placement)
            remotes.append(remote)
            return remote
        }
        guard generation >= remote.generation else { return nil }
        if generation > remote.generation {
            // The window was shared again: its old connection is done.
            if let link = remote.link { links.removeValue(forKey: link)?.close() }
            remote.link = nil
            remote.generation = generation
        }
        if remote.placement != placement { remote.placement = placement }
        return remote
    }

    private func receivedOffer(_ key: WindowKey, kind: SharedWindowKind, generation: Int, connection: Int,
                               placement: SharedWindowPlacement, sdp: String) {
        guard let remote = remoteSeen(key, kind: kind, generation: generation, placement: placement) else { return }
        let linkKey = LinkKey(sharer: key.owner, connection: connection)
        if let old = remote.link {
            guard connection > old.connection else { return }
            links.removeValue(forKey: old)?.close()
        }
        let link = Link(key: linkKey, peer: key.owner, window: key.window, generation: generation, isSharer: false, transport: self)
        link.relay = FrameRelay(slot: remote.slot)
        guard let peerConnection = WebRTC.peerConnection(delegate: link) else { return }
        link.peerConnection = peerConnection
        links[linkKey] = link
        remote.link = linkKey
        // Held by the link until the offer is taken.
        earlyCandidates.removeValue(forKey: linkKey)?.forEach(link.add)
        peerConnection.setRemoteDescription(LKRTCSessionDescription(type: .offer, sdp: sdp)) { [weak self] error in
            let failure = error?.localizedDescription
            Task { @MainActor in
                guard let self, self.links[linkKey] === link else { return }
                if let failure { return self.log("taking the offer for \(key.window) failed: \(failure)") }
                link.remoteDescriptionSet()
                self.answer(link)
            }
        }
    }

    private func answer(_ link: Link) {
        guard let peerConnection = link.peerConnection else { return }
        let key = link.key
        peerConnection.answer(for: WebRTC.constraints) { [weak self] description, error in
            let sdp = description?.sdp
            let failure = error?.localizedDescription
            Task { @MainActor in
                guard let self, self.links[key] === link, let sdp else {
                    if let failure { self?.log("answer for \(link.window) failed: \(failure)") }
                    return
                }
                peerConnection.setLocalDescription(LKRTCSessionDescription(type: .answer, sdp: sdp)) { [weak self] error in
                    let failure = error?.localizedDescription
                    Task { @MainActor in
                        guard let self, self.links[key] === link else { return }
                        if let failure { return self.log("setting the answer for \(link.window) failed: \(failure)") }
                        self.send(.answer(connection: key.connection, sdp: sdp), to: [link.peer])
                    }
                }
            }
        }
    }

    private func receivedAnswer(_ key: LinkKey, sdp: String, from viewer: UUID) {
        guard let link = links[key], link.isSharer, link.peer == viewer, let peerConnection = link.peerConnection else { return }
        peerConnection.setRemoteDescription(LKRTCSessionDescription(type: .answer, sdp: sdp)) { [weak self] error in
            let failure = error?.localizedDescription
            Task { @MainActor in
                guard let self, self.links[key] === link else { return }
                if let failure { return self.log("taking the answer for \(link.window) failed: \(failure)") }
                link.remoteDescriptionSet()
            }
        }
    }

    private func endRemote(_ key: WindowKey, why: String) {
        guard let index = remotes.firstIndex(where: { $0.key == key }) else { return }
        let remote = remotes.remove(at: index)
        retired[key] = max(retired[key] ?? 0, remote.generation)
        if let link = remote.link { links.removeValue(forKey: link)?.close() }
        remote.setRenderer(nil)
        WebRTC.log.info("remote window \(key.window.uuidString, privacy: .public) ended: \(why, privacy: .public)")
    }

    // MARK: Connections

    fileprivate func generated(_ candidate: LKRTCIceCandidate, on link: Link) {
        guard links[link.key] === link else { return }
        send(.candidate(connection: link.key.connection, toSharer: !link.isSharer, sdp: candidate.sdp,
                        mid: candidate.sdpMid, index: candidate.sdpMLineIndex), to: [link.peer])
    }

    fileprivate func changed(_ state: LKRTCPeerConnectionState, on link: Link) {
        guard links[link.key] === link else { return }
        link.state = state
        if state == .connected { link.readCodec() }
        guard link.isSharer, let share = shares[link.window], share.generation == link.generation else { return }
        switch state {
        case .connected:
            // A viewer that joins sees the window at once, also when it is not changing.
            share.resend()
        case .failed:
            // Try again with a new connection while the window is shared and the viewer is here.
            links.removeValue(forKey: link.key)?.close()
            share.links[link.peer] = nil
            let viewer = link.peer
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.shares[share.id] === share, self.participants.contains(viewer),
                      share.links[viewer] == nil else { return }
                self.open(share, to: viewer)
            }
        default:
            break
        }
    }

    /// Each connection's direction, window, state and negotiated codec, for checks.
    var connectionReport: String {
        links.values.sorted { ($0.isSharer ? 0 : 1, $0.key.connection) < ($1.isSharer ? 0 : 1, $1.key.connection) }
            .map { link in
                var line = "\(link.isSharer ? "send" : "recv") \(link.window.uuidString.prefix(8)) \(link.stateName) \(link.codec ?? "-")"
                if !link.isSharer, let relay = link.relay {
                    let (delivered, converted) = relay.counts
                    line += " frames \(delivered)" + (converted == 0 ? " VideoToolbox" : " \(converted) converted from I420")
                }
                return line
            }
            .joined(separator: "; ")
    }

    /// The negotiated codec and state of the connection for a window, for checks: a remote
    /// window's own, or a local window's first viewer's.
    func connection(for window: UUID) -> (state: String, codec: String?)? {
        let key = shares[window]?.links.values.first ?? remotes.first { $0.id == window }?.link
        return key.flatMap { links[$0] }.map { ($0.stateName, $0.codec) }
    }

    // MARK: Participants and the session

    private func participantsChanged(_ now: Set<UUID>) {
        guard !isEnded else { return }
        let current = now.subtracting([local])
        let added = current.subtracting(participants)
        let gone = participants.subtracting(current)
        if current != participants { participants = current }
        departed.subtract(added)
        for viewer in gone {
            departed.insert(viewer)
            listSeq[viewer] = nil
            for (key, link) in links where link.peer == viewer {
                links[key] = nil
                link.close()
            }
            for share in shares.values { share.links[viewer] = nil }
            for remote in remotes where remote.ownerParticipantID == viewer { endRemote(remote.key, why: "owner left") }
            earlyCandidates = earlyCandidates.filter { $0.key.sharer != viewer }
        }
        announce(to: added)
        for viewer in added {
            for share in shares.values { open(share, to: viewer) }
        }
    }

    /// Ends everything: this device left or the session ended. Remote windows leave the list;
    /// local shares stop.
    func end() {
        guard !isEnded else { return }
        isEnded = true
        signaling.stop()
        for share in shares.values { share.end() }
        shares = [:]
        for link in links.values { link.close() }
        links = [:]
        earlyCandidates = [:]
        for remote in remotes { endRemote(remote.key, why: "session ended") }
    }

    // MARK: Helpers

    private func next() -> Int {
        counter = max(counter + 1, Int(Date().timeIntervalSince1970 * 1000))
        return counter
    }

    private func send(_ wire: Wire, to participants: Set<UUID>) {
        guard !isEnded, let payload = try? JSONEncoder().encode(wire) else { return }
        signaling.send(WindowStreamMessage(payload: payload), to: participants)
    }

    private func log(_ text: String) { WebRTC.log.error("\(text, privacy: .public)") }
}

// MARK: - Messages

/// The transport's messages between participants. Opaque outside the transport.
struct WindowStreamMessage: Codable, Sendable, Equatable {
    var payload: Data
}

/// Carries the transport's messages. In a session this is the GroupSessionMessenger; checks
/// connect transports in one process instead.
@MainActor protocol WindowStreamSignaling: AnyObject {
    /// This device's participant id.
    var localParticipant: UUID { get }
    /// Starts delivering the participants, whenever they change, and messages sent to this one.
    func start(participants: @escaping @MainActor (Set<UUID>) -> Void,
               received: @escaping @MainActor (WindowStreamMessage, _ from: UUID) -> Void)
    /// Sends a message to just these participants.
    func send(_ message: WindowStreamMessage, to participants: Set<UUID>)
    /// Stops delivery; nothing is delivered after it returns.
    func stop()
}

/// What travels over the messenger: window lists, and SDP and ICE for one connection.
private enum Wire: Codable {
    /// The sender's shared windows. `generation` is the sender's newest generation when sent:
    /// a window shared later and missing from the list is not ended by it.
    case windows(seq: Int, generation: Int, windows: [Announce])
    case offer(window: UUID, kind: SharedWindowKind, generation: Int, connection: Int, placement: SharedWindowPlacement, sdp: String)
    case answer(connection: Int, sdp: String)
    case candidate(connection: Int, toSharer: Bool, sdp: String, mid: String?, index: Int32)
}

private struct Announce: Codable {
    var window: UUID
    var kind: SharedWindowKind
    var generation: Int
    var placement: SharedWindowPlacement
}

/// A window, named by the participant that shares it.
private struct WindowKey: Hashable {
    var owner: UUID
    var window: UUID
}

/// A connection, named by its sharer and the sharer's count.
private struct LinkKey: Hashable {
    var sharer: UUID
    var connection: Int
}

/// A window another participant shares, as this device receives it.
@MainActor @Observable
private final class RemoteWindow: RemoteSharedWindow {
    let key: WindowKey
    let kind: SharedWindowKind
    var placement: SharedWindowPlacement
    @ObservationIgnored var generation: Int
    @ObservationIgnored var link: LinkKey?
    @ObservationIgnored let slot = RendererSlot()

    var id: UUID { key.window }
    var ownerParticipantID: UUID { key.owner }

    init(key: WindowKey, kind: SharedWindowKind, generation: Int, placement: SharedWindowPlacement) {
        self.key = key
        self.kind = kind
        self.generation = generation
        self.placement = placement
    }

    func setRenderer(_ renderer: (any SharedWindowFrameRenderer)?) { slot.set(renderer) }
}

// MARK: - WebRTC

private enum WebRTC {
    static let log = Logger(subsystem: "co.clicketyclacks.tightbeam-tuner", category: "WindowStream")

    /// Public STUN servers, to find a direct path between the two devices.
    static let iceServers = ["stun:stun.l.google.com:19302", "stun:stun1.l.google.com:19302"]

    nonisolated(unsafe) static let factory: LKRTCPeerConnectionFactory = {
        _ = LKRTCInitializeSSL()
        // Video only: the platform audio module is never started, so the audio session is left alone.
        return LKRTCPeerConnectionFactory(audioDeviceModuleType: .platformDefault, bypassVoiceProcessing: true,
                                          encoderFactory: LKRTCDefaultVideoEncoderFactory(),
                                          decoderFactory: LKRTCDefaultVideoDecoderFactory(),
                                          audioProcessingModule: nil)
    }()

    nonisolated(unsafe) static let constraints = LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)

    static func peerConnection(delegate: Link) -> LKRTCPeerConnection? {
        let configuration = LKRTCConfiguration()
        configuration.iceServers = [LKRTCIceServer(urlStrings: iceServers)]
        configuration.sdpSemantics = .unifiedPlan
        configuration.bundlePolicy = .maxBundle
        configuration.rtcpMuxPolicy = .require
        configuration.continualGatheringPolicy = .gatherContinually
        return factory.peerConnection(with: configuration, constraints: constraints, delegate: delegate)
    }

    /// Puts H.264, which VideoToolbox encodes and decodes, ahead of the other video codecs.
    static func preferH264(_ transceiver: LKRTCRtpTransceiver) {
        let codecs = factory.rtpSenderCapabilities(forKind: kLKRTCMediaStreamTrackKindVideo).codecs
        let h264 = codecs.filter { $0.name == "H264" }
        guard !h264.isEmpty else { return }
        do {
            // `error: ()` picks the throwing form over the deprecated one of the same name.
            try transceiver.setCodecPreferences(h264 + codecs.filter { $0.name != "H264" }, error: ())
        } catch {
            log.error("preferring H.264 failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func makeSource() -> (LKRTCVideoSource, LKRTCVideoTrack, LKRTCVideoCapturer) {
        let source = factory.videoSource(forScreenCast: true)
        let track = factory.videoTrack(with: source, trackId: UUID().uuidString)
        return (source, track, LKRTCVideoCapturer(delegate: source))
    }
}

/// One peer connection: a window's video from its sharer to one viewer.
private final class Link: NSObject, LKRTCPeerConnectionDelegate, @unchecked Sendable {
    let key: LinkKey
    /// The participant at the other end.
    let peer: UUID
    let window: UUID
    let generation: Int
    let isSharer: Bool
    weak var transport: WindowStreamTransport?
    var peerConnection: LKRTCPeerConnection?
    /// Takes the decoded frames, on a viewer's link.
    var relay: FrameRelay?
    /// Main actor only, for checks.
    var state: LKRTCPeerConnectionState = .new
    var codec: String?
    private var hasRemoteDescription = false
    private var pending: [LKRTCIceCandidate] = []
    private let track = OSAllocatedUnfairLock<LKRTCVideoTrack?>(uncheckedState: nil)

    init(key: LinkKey, peer: UUID, window: UUID, generation: Int, isSharer: Bool, transport: WindowStreamTransport) {
        self.key = key
        self.peer = peer
        self.window = window
        self.generation = generation
        self.isSharer = isSharer
        self.transport = transport
    }

    var stateName: String {
        switch state {
        case .new: "new"
        case .connecting: "connecting"
        case .connected: "connected"
        case .disconnected: "disconnected"
        case .failed: "failed"
        case .closed: "closed"
        @unknown default: "unknown"
        }
    }

    @MainActor func add(_ candidate: LKRTCIceCandidate) {
        guard hasRemoteDescription else { return pending.append(candidate) }
        peerConnection?.add(candidate) { _ in }
    }

    @MainActor func remoteDescriptionSet() {
        hasRemoteDescription = true
        let candidates = pending
        pending = []
        candidates.forEach(add)
    }

    /// Reads the negotiated video codec from the connection's statistics.
    @MainActor func readCodec() {
        let inbound = !isSharer
        peerConnection?.statistics { [weak self] report in
            let stats = report.statistics
            let rtp = stats.values.first {
                $0.type == (inbound ? "inbound-rtp" : "outbound-rtp") && ($0.values["kind"] as? String) == "video"
            }
            let codec = (rtp?.values["codecId"] as? String).flatMap { stats[$0]?.values["mimeType"] as? String }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let codec { self.codec = codec } else if self.peerConnection != nil {
                    // Not sending or receiving yet: look again shortly.
                    try? await Task.sleep(for: .milliseconds(500))
                    self.readCodec()
                }
            }
        }
    }

    /// Ends the connection. Called on the main actor, after which no frame or callback of it counts.
    @MainActor func close() {
        relay?.stop()
        if let relay, let track = track.withLockUnchecked({ $0 }) { track.remove(relay) }
        peerConnection?.delegate = nil
        peerConnection?.close()
        peerConnection = nil
    }

    func peerConnection(_ peerConnection: LKRTCPeerConnection, didGenerate candidate: LKRTCIceCandidate) {
        let sdp = candidate.sdp, index = candidate.sdpMLineIndex, mid = candidate.sdpMid
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.transport?.generated(LKRTCIceCandidate(sdp: sdp, sdpMLineIndex: index, sdpMid: mid), on: self)
        }
    }

    func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCPeerConnectionState) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.transport?.changed(newState, on: self)
        }
    }

    func peerConnection(_ peerConnection: LKRTCPeerConnection, didAdd rtpReceiver: LKRTCRtpReceiver, streams mediaStreams: [LKRTCMediaStream]) {
        guard let relay, let video = rtpReceiver.track as? LKRTCVideoTrack else { return }
        track.withLockUnchecked { $0 = video }
        video.add(relay)
    }

    func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange stateChanged: LKRTCSignalingState) {}
    func peerConnection(_ peerConnection: LKRTCPeerConnection, didAdd stream: LKRTCMediaStream) {}
    func peerConnection(_ peerConnection: LKRTCPeerConnection, didRemove stream: LKRTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: LKRTCPeerConnection) {}
    func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCIceConnectionState) {}
    func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCIceGatheringState) {}
    func peerConnection(_ peerConnection: LKRTCPeerConnection, didRemove candidates: [LKRTCIceCandidate]) {}
    func peerConnection(_ peerConnection: LKRTCPeerConnection, didOpen dataChannel: LKRTCDataChannel) {}
}

// MARK: - Frames

/// A local window being shared: takes its captured frames into a WebRTC video source.
private final class LocalShare: SharedWindowFrameSink, @unchecked Sendable {
    let id: UUID
    let kind: SharedWindowKind
    let generation: Int
    /// Main actor only.
    var placement: SharedWindowPlacement
    /// Main actor only: each viewer's connection.
    var links: [UUID: LinkKey] = [:]
    let track: LKRTCVideoTrack
    private let source: LKRTCVideoSource
    private let capturer: LKRTCVideoCapturer
    private let queue = DispatchQueue(label: "co.clicketyclacks.tightbeam-tuner.window-stream.capture")
    private var refresh: DispatchSourceTimer?

    private struct State {
        var ended = false
        var busy = false
        var latest: CVPixelBuffer?
        var latestIsSent = true
        var lastTimestamp: Int64 = 0
        var lastSent: UInt64 = 0
    }
    private let state = OSAllocatedUnfairLock<State>(uncheckedState: State())

    init(id: UUID, kind: SharedWindowKind, generation: Int, placement: SharedWindowPlacement) {
        self.id = id
        self.kind = kind
        self.generation = generation
        self.placement = placement
        (source, track, capturer) = WebRTC.makeSource()
        // An unchanging window is sent again once a second, so a viewer that lost a frame recovers.
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.refreshIfIdle() }
        timer.resume()
        refresh = timer
    }

    /// Takes a captured frame, on any thread. A frame that comes while the last is still being
    /// taken waits, and only the newest one waiting is sent. Frames are stamped on this device's
    /// own monotonic clock.
    func send(_ pixelBuffer: CVPixelBuffer, at time: CMTime) {
        let start = state.withLockUnchecked { state -> Bool in
            guard !state.ended else { return false }
            state.latest = pixelBuffer
            state.latestIsSent = false
            guard !state.busy else { return false }
            state.busy = true
            return true
        }
        guard start else { return }
        queue.async { [self] in pushLatest() }
    }

    /// Ignores frames from now on.
    func end() {
        state.withLockUnchecked { $0.ended = true; $0.latest = nil }
        refresh?.cancel()
    }

    /// Sends the latest frame again, as for a viewer that just connected.
    func resend() {
        queue.async { [self] in
            if let frame = state.withLockUnchecked({ $0.ended ? nil : $0.latest }) { push(frame) }
        }
    }

    /// Sends the newest frame, then any that came while it was being taken. On `queue`.
    private func pushLatest() {
        while let frame = state.withLockUnchecked({ state -> CVPixelBuffer? in
            guard !state.ended, !state.latestIsSent, let latest = state.latest else {
                state.busy = false
                return nil
            }
            state.latestIsSent = true
            return latest
        }) {
            push(frame)
        }
    }

    private func refreshIfIdle() {
        let frame = state.withLockUnchecked { state -> CVPixelBuffer? in
            guard !state.ended, DispatchTime.now().uptimeNanoseconds - state.lastSent > 900_000_000 else { return nil }
            return state.latest
        }
        if let frame { push(frame) }
    }

    private func push(_ pixelBuffer: CVPixelBuffer) {
        let now = DispatchTime.now().uptimeNanoseconds
        let timestamp = state.withLockUnchecked { state -> Int64 in
            state.lastTimestamp = max(state.lastTimestamp + 1, Int64(now))
            state.lastSent = now
            return state.lastTimestamp
        }
        let frame = LKRTCVideoFrame(buffer: LKRTCCVPixelBuffer(pixelBuffer: pixelBuffer), rotation: ._0, timeStampNs: timestamp)
        source.capturer(capturer, didCapture: frame)
    }
}

/// A remote window's renderer. Frames are handed over while it is held, so once `set` returns
/// the renderer it replaced gets no more.
private final class RendererSlot: @unchecked Sendable {
    private let renderer = OSAllocatedUnfairLock<(any SharedWindowFrameRenderer)?>(uncheckedState: nil)

    func set(_ new: (any SharedWindowFrameRenderer)?) { renderer.withLockUnchecked { $0 = new } }

    func deliver(_ pixelBuffer: CVPixelBuffer, rotation: Int) -> Bool {
        renderer.withLockUnchecked { renderer in
            guard let renderer else { return false }
            renderer.render(pixelBuffer, rotation: rotation)
            return true
        }
    }
}

/// Takes one connection's decoded frames to its window's renderer, until stopped.
private final class FrameRelay: NSObject, LKRTCVideoRenderer, @unchecked Sendable {
    private let slot: RendererSlot
    /// Held while a frame is handed over, so once `stop` returns no frame of this relay arrives.
    private let alive = OSAllocatedUnfairLock(initialState: true)
    private let count = OSAllocatedUnfairLock(initialState: (delivered: 0, converted: 0))

    init(slot: RendererSlot) { self.slot = slot }

    /// Frames handed to a renderer, and how many of them a software decoder gave as I420, for checks.
    var counts: (delivered: Int, converted: Int) { count.withLock { $0 } }

    func stop() { alive.withLock { $0 = false } }

    func setSize(_ size: CGSize) {}

    func renderFrame(_ frame: LKRTCVideoFrame?) {
        guard let frame, let pixelBuffer = PixelBuffers.pixelBuffer(from: frame.buffer) else { return }
        let rotation = frame.rotation.rawValue
        let converted = !(frame.buffer is LKRTCCVPixelBuffer)
        alive.withLockUnchecked { alive in
            guard alive, slot.deliver(pixelBuffer, rotation: rotation) else { return }
            count.withLock { $0.delivered += 1; if converted { $0.converted += 1 } }
        }
    }
}

private enum PixelBuffers {
    /// The decoded pixels as a pixel buffer: VideoToolbox's own, or a software decoder's I420
    /// planes copied into a biplanar 4:2:0 full-range buffer.
    static func pixelBuffer(from buffer: any LKRTCVideoFrameBuffer) -> CVPixelBuffer? {
        if let native = buffer as? LKRTCCVPixelBuffer, !native.requiresCropping() { return native.pixelBuffer }
        let i420 = buffer.toI420()
        let width = Int(i420.width), height = Int(i420.height)
        var output: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                                  attributes, &output) == kCVReturnSuccess, let output else { return nil }
        CVPixelBufferLockBaseAddress(output, [])
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(output, 0)?.assumingMemoryBound(to: UInt8.self),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(output, 1)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(output, 0)
        let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(output, 1)
        for row in 0..<height {
            (luma + row * lumaStride).update(from: i420.dataY + row * Int(i420.strideY), count: width)
        }
        let chromaWidth = Int(i420.chromaWidth)
        for row in 0..<Int(i420.chromaHeight) {
            let u = i420.dataU + row * Int(i420.strideU), v = i420.dataV + row * Int(i420.strideV)
            let out = chroma + row * chromaStride
            for column in 0..<chromaWidth {
                out[2 * column] = u[column]
                out[2 * column + 1] = v[column]
            }
        }
        return output
    }
}
