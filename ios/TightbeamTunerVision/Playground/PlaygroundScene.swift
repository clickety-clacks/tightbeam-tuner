import Foundation
import Observation
import RealityKit
import simd

/// One scene an agent sent: its script, its things, and where they stand in the room. It runs
/// wherever Tuner is, so a script's error reaches the chat also outside the Immersive Space.
@MainActor @Observable
final class PlaygroundScene: Identifiable {
    /// What is kept of a scene across launches.
    struct Record: Codable {
        /// The chat block the scene now shows.
        var block: SceneBlock
        var isShown = true
        /// Where the scene stands, once it has been in the room.
        var placement: RoomPlacement?
        /// Everything a hand has moved, and where it is now, by thing ID.
        var moved: [String: SIMD3<Double>] = [:]
        /// What the agent already knows: what its own block put there, or the last state it was sent.
        /// Nil when it has to be told again.
        var reported: SceneState?
    }

    @ObservationIgnored private(set) var record: Record
    private(set) var isShown: Bool
    /// Why the script last failed. It stays until the scene gets a new block, so the agent hears of it.
    private(set) var error: String?

    @ObservationIgnored let root = Entity()
    /// The scene's own `at` shifts this in `root`.
    @ObservationIgnored private let content = Entity()
    @ObservationIgnored private var things: [String: SceneThing] = [:]
    @ObservationIgnored private var entities: [String: SceneThingEntity] = [:]
    @ObservationIgnored private var script: SceneScript?
    /// Things in a hand now, where the hand has them.
    @ObservationIgnored private var held: [String: SIMD3<Double>] = [:]
    /// Held things the script puts somewhere other than the hand, such as on a circle.
    @ObservationIgnored private var steered: Set<String> = []
    /// Moves the script has not been told of yet.
    @ObservationIgnored private var waiting: [String: SceneScript.Hand] = [:]
    @ObservationIgnored private var isRunning = false
    /// Called after the scene's block, look or state changes, when nothing is in a hand.
    @ObservationIgnored var onChange: () -> Void = {}

    var id: String { record.block.sceneID }
    var name: String { record.block.name }

    init(block: SceneBlock) {
        record = Record(block: block)
        isShown = true
        prepare()
        start(honorsReset: true, isNewBlock: true)
    }

    /// A scene left open at the last quit, as it was.
    init(record: Record) {
        self.record = record
        isShown = record.isShown
        prepare()
        if record.isShown { start(honorsReset: false, isNewBlock: false) }
    }

    private func prepare() {
        root.name = "scene-\(name)"
        root.isEnabled = false
        root.addChild(content)
    }

    // MARK: Showing

    /// Shows a later version in the same place. What a hand has moved stays there, matched by ID,
    /// unless the block says `reset: true`.
    func replace(with block: SceneBlock) {
        record.block = block
        setShown(true)
        start(honorsReset: true, isNewBlock: true)
    }

    func show() {
        guard !isShown else { return }
        setShown(true)
        if script == nil { start(honorsReset: false, isNewBlock: false) }
        onChange()
    }

    func hide() {
        guard isShown else { return }
        letGo()
        setShown(false)
        onChange()
    }

    /// Takes the scene out of the room for good.
    func remove() {
        letGo()
        script = nil
        for entity in entities.values { entity.entity.removeFromParent() }
        entities = [:]
        root.removeFromParent()
    }

    private func setShown(_ shown: Bool) {
        isShown = shown
        record.isShown = shown
    }

    private func letGo() {
        for entity in entities.values { RoomGrab.shared.letGo(entity.entity) }
    }

    /// Each frame in the Immersive Space. `head` is in the space.
    func step(head: simd_float4x4) {
        root.isEnabled = isShown
        guard isShown else { return }
        if record.placement == nil {
            record.placement = .inFront(of: head)
            onChange()
        }
        if let placement = record.placement, root.transform != placement.transform { root.transform = placement.transform }
        let eyes = content.convert(position: SIMD3(head.columns.3.x, head.columns.3.y, head.columns.3.z), from: root.parent)
        for entity in entities.values {
            guard case .textAlong(_, let line) = entity.thing.kind else { continue }
            entity.follow(things[line], head: eyes, offset: entities[line]?.entity.position ?? .zero)
        }
    }

    // MARK: Running the script

    private func start(honorsReset: Bool, isNewBlock: Bool) {
        letGo()
        error = nil
        waiting = [:]
        let script = SceneScript(source: record.block.content)
        self.script = script
        isRunning = true
        let known = record.reported?.positions
        script.start(moved: record.moved, honorsReset: honorsReset) { [weak self] frame in
            guard let self, self.script === script else { return }
            let failedToStart = frame.moved == nil
            // A version that never ran leaves the last one's things in sight, with the error.
            if !failedToStart {
                for id in entities.keys where frame.changed[id] == nil { dropThing(id) }
                things = [:]
            }
            apply(frame, hands: [:])
            if isNewBlock, !failedToStart {
                // The agent knows where its own block puts things, and where the last state it got
                // had the moved ones.
                var positions = state.positions
                for id in record.moved.keys where positions[id] != nil { positions[id] = known?[id] }
                record.reported = SceneState(positions: positions, error: nil)
            }
            onChange()
        }
    }

    private func grab(_ id: String, _ phase: RoomGrab.Phase) {
        switch phase {
        case .began: break
        case .moved(let place):
            let place = SIMD3<Double>(place)
            let last = held[id] ?? things[id]?.at ?? place
            held[id] = place
            let by = waiting[id].map { $0.by + place - last } ?? place - last
            waiting[id] = SceneScript.Hand(at: place, by: by)
            // Straight to the hand; the rest follows when the script has run.
            if !steered.contains(id) { entities[id]?.entity.position = SIMD3<Float>(place) }
            runIfNeeded()
        case .ended:
            held[id] = nil
            steered.remove(id)
            if let at = things[id]?.at, waiting[id] == nil { entities[id]?.entity.position = SIMD3<Float>(at) }
            if !isRunning { onChange() }
        }
    }

    /// Tells the script of every move since its last run, so it is never more than one run behind
    /// the hand however slow it is.
    private func runIfNeeded() {
        guard !isRunning, !waiting.isEmpty, let script else { return }
        isRunning = true
        let hands = waiting
        waiting = [:]
        script.move(hands) { [weak self] frame in
            guard let self, self.script === script else { return }
            apply(frame, hands: hands)
            if held.isEmpty, !isRunning { onChange() }
        }
    }

    private func apply(_ frame: SceneScript.Frame, hands: [String: SceneScript.Hand]) {
        isRunning = false
        for id in frame.removed { dropThing(id) }
        for (id, thing) in frame.changed {
            things[id] = thing
            if let entity = entities[id] {
                entity.update(thing)
            } else {
                let entity = SceneThingEntity(id: id, thing: thing) { [weak self] in self?.grab(id, $0) }
                entities[id] = entity
                content.addChild(entity.entity)
            }
        }
        for (id, hand) in hands {
            guard let at = things[id]?.at, held[id] != nil else { continue }
            if simd_distance(at, hand.at) > 1e-4 { steered.insert(id) } else { steered.remove(id) }
        }
        for (id, place) in held where !steered.contains(id) { entities[id]?.entity.position = SIMD3<Float>(place) }
        if let offset = frame.offset { content.position = SIMD3<Float>(offset) }
        if let moved = frame.moved { record.moved = moved }
        if let error = frame.error { self.error = error }
        runIfNeeded()
    }

    private func dropThing(_ id: String) {
        things[id] = nil
        held[id] = nil
        steered.remove(id)
        waiting[id] = nil
        guard let entity = entities.removeValue(forKey: id) else { return }
        RoomGrab.shared.letGo(entity.entity)
        entity.entity.removeFromParent()
    }

    // MARK: What the agent hears

    /// Where the things a hand can take are now, and the last error.
    var state: SceneState {
        SceneState(positions: things.filter(\.value.isGrabbable).mapValues { SceneState.rounded($0.at) }, error: error)
    }

    func agentHeard(_ state: SceneState?) {
        record.reported = state
    }

    #if DEBUG
    /// Drags a thing as a hand would, for a UI test. False when there is no such thing to take.
    func uiTestDrag(_ id: String, by distance: SIMD3<Float>, seconds: Float) async -> Bool {
        guard let entity = entities[id], entity.thing.isGrabbable, root.isEnabled else { return false }
        await RoomGrab.shared.uiTestDrag(entity.entity, by: distance, seconds: seconds) { [weak self] in self?.grab(id, $0) }
        return true
    }
    #endif
}

/// A scene as it came in an agent's message.
struct SceneBlock: Codable, Equatable {
    var sessionKey: String
    var messageID: String
    var index: Int
    /// The word after `tuner-scene`.
    var name: String
    var content: String

    /// An agent's scenes go by name: a later block with the same name is the same scene.
    var sceneID: String { sessionKey + "\n" + name }

    func isSameBlock(as other: SceneBlock) -> Bool {
        sessionKey == other.sessionKey && messageID == other.messageID && index == other.index
    }
}

/// What goes back to the agent with the person's next message.
struct SceneState: Codable, Equatable {
    var positions: [String: SIMD3<Double>]
    var error: String?

    /// To the millimeter, which is finer than a hand.
    static func rounded(_ place: SIMD3<Double>) -> SIMD3<Double> {
        (place * 1000).rounded(.toNearestOrAwayFromZero) / 1000
    }

    var json: String {
        func quoted(_ text: String) -> String {
            let data = (try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
        func number(_ value: Double) -> String { value == value.rounded() ? String(Int(value)) : String(value) }
        let places = positions.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.map { id, at in
            "\(quoted(id)): [\(number(at.x)), \(number(at.y)), \(number(at.z))]"
        }
        return "{\"positions\": {\(places.joined(separator: ", "))}, \"error\": \(error.map(quoted) ?? "null")}"
    }

    init(positions: [String: SIMD3<Double>], error: String?) {
        self.positions = positions
        self.error = error
    }

    init?(json: String) {
        guard let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let places = root["positions"] as? [String: Any] else { return nil }
        positions = places.compactMapValues { SceneThing.point($0) }
        error = root["error"] as? String
    }
}
