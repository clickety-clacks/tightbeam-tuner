@preconcurrency import GroupActivities
import Foundation

/// The window streaming transport's messages over a SharePlay session's messenger, sent only
/// to the participants each is for.
@MainActor
final class GroupSessionSignaling: WindowStreamSignaling {
    let localParticipant: UUID
    private let messenger: GroupSessionMessenger
    private let activeParticipants: Published<Set<Participant>>.Publisher
    private var recipients = SignalingRecipients<Participant>()
    private var tasks: [Task<Void, Never>] = []
    private var stopped = false

    /// Made before the session is joined, so no message sent once it is joined is missed.
    init<Activity: GroupActivity>(session: GroupSession<Activity>) {
        messenger = GroupSessionMessenger(session: session, deliveryMode: .reliable)
        localParticipant = session.localParticipant.id
        activeParticipants = session.$activeParticipants
    }

    func start(participants: @escaping @MainActor (Set<UUID>) -> Void,
               received: @escaping @MainActor (WindowStreamMessage, UUID) -> Void) {
        guard tasks.isEmpty, !stopped else { return }
        let messenger = messenger
        tasks.append(Task { [weak self, activeParticipants] in
            for await active in activeParticipants.values {
                guard let self, !self.stopped else { return }
                let roster = Dictionary(active.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
                self.recipients.roster = roster
                participants(Set(roster.keys))
            }
        })
        tasks.append(Task { [weak self] in
            for await (message, context) in messenger.messages(of: WindowStreamMessage.self) {
                guard let self, !self.stopped else { return }
                self.recipients.heard[context.source.id] = context.source
                received(message, context.source.id)
            }
        })
    }

    func send(_ message: WindowStreamMessage, to participants: Set<UUID>) {
        let targets = Set(recipients.handles(for: participants))
        guard !stopped, !targets.isEmpty else { return }
        messenger.send(message, to: .only(targets)) { @Sendable error in
            if let error { print("WindowStream: sending failed: \(error)") }
        }
    }

    func stop() {
        stopped = true
        tasks.forEach { $0.cancel() }
        tasks = []
    }
}

/// Whom signaling can send to: the session's participants, and anyone a message came from. A
/// participant's message can arrive before the roster shows them, as when they join while a
/// window is shared; a reply to it still reaches them. Who is in the session, and so who is
/// sent shares, is still the roster's alone.
struct SignalingRecipients<Handle> {
    var roster: [UUID: Handle] = [:]
    /// The sender of each message received, by participant id.
    var heard: [UUID: Handle] = [:]

    func handles(for participants: Set<UUID>) -> [Handle] {
        participants.compactMap { roster[$0] ?? heard[$0] }
    }
}
