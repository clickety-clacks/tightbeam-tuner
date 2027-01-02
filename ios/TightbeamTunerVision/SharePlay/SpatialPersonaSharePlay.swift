@preconcurrency import GroupActivities
import Foundation
import Observation

/// SharePlay in Tuner: people on a FaceTime call see one another's spatial Personas in the
/// Immersive Space. Each person keeps their own chats, windows, pages, layout and settings; a
/// window someone chooses to share is streamed to the others by `WindowStreamTransport`.
struct TunerSpatialSessionActivity: GroupActivity {
    static let activityIdentifier = "co.clicketyclacks.tightbeam-tuner.spatial-personas"

    var metadata: GroupActivityMetadata {
        var metadata = GroupActivityMetadata()
        metadata.title = "Tightbeam Tuner"
        metadata.type = .generic
        // Tuner opens its one Immersive Space for the activity itself. The system is not to pick or
        // open a window for it: Tuner has one window, which closes while the space is open.
        metadata.sceneAssociationBehavior = .none
        return metadata
    }
}

/// What Tuner asks of a SharePlay session. A real one wraps a `GroupSession`; UI tests use a
/// stand-in, since the simulator has no FaceTime.
@MainActor
protocol SpatialPersonaSession: AnyObject {
    /// Gives the system how Personas join Tuner. False when the session has no system coordinator.
    func configure(_ configuration: SystemCoordinator.Configuration) async -> Bool
    func join()
    /// Ends once the session is invalidated: this person left, the call ended, or it was replaced.
    func waitUntilInvalidated() async
    /// Window streaming for this session, made once it is joined. Called before joining, so what
    /// carries its messages is there from the start.
    func streamsMaker() -> (@MainActor () -> SessionStreams)?
}

/// Window streaming for one joined session: the transport Tuner shares and views windows
/// through, how to end it, and how its connections are, for UI tests.
struct SessionStreams {
    let transport: any WindowShareTransport
    let end: @MainActor () -> Void
    let report: @MainActor () -> String
}

/// The one listener for Tuner's SharePlay sessions, for the life of the app, and what the window and
/// the Agent Bar Menu offer: SharePlay while a FaceTime call can take it and no session is joined.
///
/// Each session is configured before it is joined, so Personas stand side by side and the Immersive
/// Space is shared. Joining leaves a request to be in the Immersive Space (`wantsImmersive`), which
/// is taken once: by the window outside, which opens the space, or by the space if it is open
/// already. A session can arrive at launch before either is there, so the request waits for them.
/// When the session ends, Tuner stays where it is. When the system ends the space, as the Digital
/// Crown does, the session stays joined and the request is gone, so the window that comes back
/// stays; the Immersive button takes the person back into the shared space.
@MainActor @Observable
final class SpatialPersonaSharePlay {
    enum Phase: Equatable {
        case none
        /// Configuring the system coordinator, then joining.
        case joining
        case joined
    }

    private(set) var phase: Phase = .none
    /// A FaceTime call can take a SharePlay activity now.
    private(set) var isEligible = false
    /// A session was joined and nothing has opened the Immersive Space for it yet.
    private(set) var wantsImmersive = false
    /// How the last session was configured before it was joined, for UI tests.
    private(set) var report = "none"
    /// Window streaming for the joined session, from when it is joined until it ends.
    var streams: (any WindowShareTransport)? { sessionStreams?.transport }
    private var sessionStreams: SessionStreams?
    /// The streaming connections, for UI tests.
    var streamsReport: String { sessionStreams?.report() ?? "" }

    /// SharePlay can be started from the window or the Agent Bar Menu.
    var canOffer: Bool { isEligible && phase == .none }

    /// Side by side, facing the content, with the Immersive Space shared.
    nonisolated static var configuration: SystemCoordinator.Configuration {
        var configuration = SystemCoordinator.Configuration()
        configuration.supportsGroupImmersiveSpace = true
        configuration.spatialTemplatePreference = .sideBySide
        return configuration
    }

    @ObservationIgnored private var listening = false
    @ObservationIgnored private var current: (any SpatialPersonaSession)?
    @ObservationIgnored private var groupState: GroupStateObserver?
    @ObservationIgnored private var activateSession: () async -> Void = {
        _ = try? await TunerSpatialSessionActivity().activate()
    }

    /// Starts the one listener for incoming sessions and the watch on whether a call can take one.
    func startListening() {
        guard !listening else { return }
        listening = true
        #if DEBUG
        UITestControls.sharePlay = self
        if let standIn = SharePlayStandIn.fromEnvironment {
            isEligible = standIn.isEligible
            activateSession = { [weak self] in self?.received(standIn.makeSession()) }
            // A session already waiting as Tuner launches, as when Join is accepted in FaceTime
            // with Tuner not running. It is joined here, before any window is there: the run loop
            // turns until then, which no real session waits for.
            if standIn.isIncoming {
                received(standIn.makeSession())
                let end = Date().addingTimeInterval(5)
                while phase != .joined, Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
            }
            return
        }
        #endif
        let observer = GroupStateObserver()
        groupState = observer
        Task { [weak self] in
            for await eligible in observer.$isEligibleForGroupSession.values {
                self?.isEligible = eligible
            }
        }
        Task { [weak self] in
            for await session in TunerSpatialSessionActivity.sessions() {
                self?.received(GroupSessionHandle(session))
            }
        }
    }

    /// Takes the request to be in the Immersive Space, once. True when there was one.
    func takeImmersiveRequest() -> Bool {
        defer { wantsImmersive = false }
        return wantsImmersive
    }

    /// Starts SharePlay in the FaceTime call. The session comes back through the listener.
    func activate() {
        guard canOffer else { return }
        Task { await activateSession() }
    }

    private func received(_ session: any SpatialPersonaSession) {
        // One session at a time: a newer one, as when another participant starts SharePlay again,
        // replaces the last, which the system invalidates.
        current = session
        phase = .joining
        sessionStreams?.end()
        sessionStreams = nil
        let makeStreams = session.streamsMaker()
        Task {
            let configuration = Self.configuration
            let configured = await session.configure(configuration)
            guard current === session else { return }
            // In the order it happens: the system coordinator first, then joining.
            report = "configured: \(configured), group immersive space: \(configuration.supportsGroupImmersiveSpace), "
                + "template: \(configuration.spatialTemplatePreference); "
            session.join()
            report += "joined"
            phase = .joined
            wantsImmersive = true
            let joinedStreams = makeStreams?()
            sessionStreams = joinedStreams
            await session.waitUntilInvalidated()
            joinedStreams?.end()
            guard current === session else { return }
            sessionStreams = nil
            current = nil
            phase = .none
            wantsImmersive = false
            report = "none"
        }
    }
}

/// A real SharePlay session.
@MainActor
private final class GroupSessionHandle: SpatialPersonaSession {
    private let session: GroupSession<TunerSpatialSessionActivity>

    init(_ session: GroupSession<TunerSpatialSessionActivity>) { self.session = session }

    func configure(_ configuration: SystemCoordinator.Configuration) async -> Bool {
        guard let coordinator = await session.systemCoordinator else { return false }
        coordinator.configuration = configuration
        return true
    }

    func join() { session.join() }

    func waitUntilInvalidated() async {
        for await state in session.$state.values {
            if case .invalidated = state { return }
        }
    }

    func streamsMaker() -> (@MainActor () -> SessionStreams)? {
        let signaling = GroupSessionSignaling(session: session)
        return {
            let transport = WindowStreamTransport(signaling: signaling)
            return SessionStreams(transport: transport, end: transport.end, report: { transport.connectionReport })
        }
    }
}

#if DEBUG
/// With `TUNER_UITEST_SHAREPLAY` set, a stand-in for FaceTime: `eligible` says a call can take
/// SharePlay, and starting it gives a session at once; `incoming` also gives one as Tuner launches;
/// `streaming` is `incoming` with window streaming to a simulated participant in the app
/// (`StandInWindowStreams`); `eligible-streaming` is `eligible`, and the session SharePlay starts
/// while Tuner is running streams as `streaming` does. A UI test ends that session by pressing "End SharePlay Session"
/// (`UITestControls`), as when the call ends or the person leaves.
@MainActor
private struct SharePlayStandIn {
    let isEligible: Bool
    let isIncoming: Bool
    let isStreaming: Bool

    static var fromEnvironment: SharePlayStandIn? {
        ProcessInfo.processInfo.environment["TUNER_UITEST_SHAREPLAY"].map {
            SharePlayStandIn(isEligible: ["eligible", "incoming", "streaming", "eligible-streaming"].contains($0),
                             isIncoming: $0 == "incoming" || $0 == "streaming",
                             isStreaming: $0 == "streaming" || $0 == "eligible-streaming")
        }
    }

    func makeSession() -> any SpatialPersonaSession { StandInSession(isStreaming: isStreaming) }

    private final class StandInSession: SpatialPersonaSession {
        private let isStreaming: Bool
        private var ended: CheckedContinuation<Void, Never>?

        init(isStreaming: Bool) { self.isStreaming = isStreaming }

        func configure(_ configuration: SystemCoordinator.Configuration) async -> Bool { true }

        func streamsMaker() -> (@MainActor () -> SessionStreams)? {
            guard isStreaming else { return nil }
            return {
                let streams = StandInWindowStreams()
                return SessionStreams(transport: streams, end: streams.end, report: { streams.report })
            }
        }

        func join() {
            UITestControls.actions["End SharePlay Session"] = { [weak self] in self?.end() }
        }

        func waitUntilInvalidated() async {
            await withCheckedContinuation { ended = $0 }
        }

        private func end() {
            UITestControls.actions["End SharePlay Session"] = nil
            ended?.resume()
            ended = nil
        }
    }
}
#endif
