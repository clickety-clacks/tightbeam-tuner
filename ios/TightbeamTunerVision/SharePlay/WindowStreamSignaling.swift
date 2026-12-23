@preconcurrency import GroupActivities
import Foundation

/// The window streaming transport's messages over a SharePlay session's messenger, sent only
/// to the participants each is for.
@MainActor
final class GroupSessionSignaling: WindowStreamSignaling {
    let localParticipant: UUID
    private let messenger: GroupSessionMessenger
    private let activeParticipants: Published<Set<Participant>>.Publisher
    private var known: [UUID: Participant] = [:]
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
                self.known = Dictionary(active.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
                participants(Set(self.known.keys))
            }
        })
        tasks.append(Task { [weak self] in
            for await (message, context) in messenger.messages(of: WindowStreamMessage.self) {
                guard let self, !self.stopped else { return }
                received(message, context.source.id)
            }
        })
    }

    func send(_ message: WindowStreamMessage, to participants: Set<UUID>) {
        let targets = Set(participants.compactMap { known[$0] })
        guard !stopped, !targets.isEmpty else { return }
        messenger.send(message, to: .only(targets)) { error in
            if let error { print("WindowStream: sending failed: \(error)") }
        }
    }

    func stop() {
        stopped = true
        tasks.forEach { $0.cancel() }
        tasks = []
    }
}
