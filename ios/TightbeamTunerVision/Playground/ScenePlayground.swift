import Foundation
import Observation
import RealityKit
import simd

/// The scenes agents have sent in their chats: which there are, which are shown, and what each
/// agent has been told of them. `docs/scenes.md` is the format agents write.
@MainActor @Observable
final class ScenePlayground: ChatBlockHost {
    private struct Saved: Codable {
        var scenes: [PlaygroundScene.Record] = []
        /// The time and place of the last block handled from each agent, in order of time.
        var handled: [String: [Double]] = [:]
        /// When Tuner first had scenes. Blocks from before it wait for a tap on their card.
        var since: Double
    }

    /// Every scene, the first one sent first.
    private(set) var scenes: [PlaygroundScene] = []

    /// Holds every scene in the Immersive Space.
    @ObservationIgnored let root = Entity()
    @ObservationIgnored private var saved: Saved
    @ObservationIgnored private let defaults: UserDefaults
    /// The blocks each open chat page has shown, and what their cards were last told.
    @ObservationIgnored private var cards: [ObjectIdentifier: [Card]] = [:]
    @ObservationIgnored private var isRestoring = true

    private static let key = "playgroundScenes.v1"

    private struct Card {
        weak var bridge: ChatHostBridge?
        var block: SceneBlock
        var told: ChatHostBlock.State?
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        root.name = "playground"
        saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
            ?? Saved(since: Date().timeIntervalSince1970 * 1000)
        for record in saved.scenes { add(PlaygroundScene(record: record)) }
        isRestoring = false
        save()
    }

    private func add(_ scene: PlaygroundScene) {
        scene.onChange = { [weak self] in self?.sceneChanged() }
        scenes.append(scene)
        root.addChild(scene.root)
    }

    private func sceneChanged() {
        guard !isRestoring else { return }
        save()
        tellCards()
    }

    private func save() {
        saved.scenes = scenes.map(\.record)
        defaults.set(try? JSONEncoder().encode(saved), forKey: Self.key)
    }

    // MARK: In the room

    /// Each frame in the Immersive Space. `opacity` is how far the rest of the space has faded, as
    /// while a fist gathers the indicators.
    func step(head: simd_float4x4, opacity: Float) {
        if opacity < 1 {
            root.components.set(OpacityComponent(opacity: opacity))
        } else if root.components.has(OpacityComponent.self) {
            root.components.remove(OpacityComponent.self)
        }
        for scene in scenes { scene.step(head: head) }
    }

    func remove(_ scene: PlaygroundScene) {
        scene.remove()
        scenes.removeAll { $0 === scene }
        sceneChanged()
    }

    private func show(_ block: SceneBlock) {
        if let scene = scenes.first(where: { $0.id == block.sceneID }) {
            if scene.record.block == block { scene.show() } else { scene.replace(with: block) }
        } else {
            add(PlaygroundScene(block: block))
        }
        sceneChanged()
    }

    // MARK: From the chat

    let blockLanguages = ["tuner-scene"]
    let foldedLanguages = [stateLanguage]
    private static let stateLanguage = "tuner-scene-state"

    func received(_ block: ChatHostBlock, from bridge: ChatHostBridge) {
        let name = block.info.trimmingCharacters(in: .whitespacesAndNewlines)
        let sceneBlock = SceneBlock(
            sessionKey: block.sessionKey, messageID: block.messageID, index: block.index,
            name: name.isEmpty ? "Scene" : name, content: block.content
        )
        var known = cards[ObjectIdentifier(bridge)]?.filter { $0.bridge === bridge } ?? []
        known.removeAll { $0.block.isSameBlock(as: sceneBlock) }
        known.append(Card(bridge: bridge, block: sceneBlock))
        cards[ObjectIdentifier(bridge)] = known

        switch block.reason {
        case .message:
            // Only a block newer than the last one from this agent comes up by itself.
            let order = [block.createdAt, Double(block.index)]
            if (saved.handled[block.sessionKey] ?? [saved.since, 0]).lexicographicallyPrecedes(order) {
                saved.handled[block.sessionKey] = order
                show(sceneBlock)
            }
        case .toggle:
            if let scene = scenes.first(where: { $0.record.block.isSameBlock(as: sceneBlock) }), scene.isShown {
                scene.hide()
            } else {
                show(sceneBlock)
            }
        }
        tellCards()
    }

    func pageEnded(_ bridge: ChatHostBridge) {
        cards[ObjectIdentifier(bridge)] = nil
    }

    /// Each card says whether its own block is the one in the room, and what is wrong with it.
    private func tellCards() {
        for (page, known) in cards {
            for (index, card) in known.enumerated() {
                let scene = scenes.first { $0.record.block.isSameBlock(as: card.block) }
                let state = ChatHostBlock.State(isShown: scene?.isShown == true, error: scene?.error)
                guard card.told != state, let bridge = card.bridge else { continue }
                cards[page]?[index].told = state
                bridge.tell(state, sessionKey: card.block.sessionKey, messageID: card.block.messageID, index: card.block.index)
            }
        }
    }

    // MARK: Back to the agent

    /// A block for each of this agent's scenes in sight that has changed since the agent last heard.
    func addition(to sessionKey: String) -> String? {
        let blocks = scenes.compactMap { scene -> String? in
            guard scene.record.block.sessionKey == sessionKey, scene.isShown else { return nil }
            let state = scene.state
            guard state != scene.record.reported else { return nil }
            return "```\(Self.stateLanguage) \(scene.name)\n\(state.json)\n```"
        }
        return blocks.isEmpty ? nil : blocks.joined(separator: "\n\n")
    }

    func additionArrived(_ text: String, sessionKey: String) {
        agentHeard(text, sessionKey: sessionKey) { SceneState(json: $0) }
    }

    func additionLost(_ text: String, sessionKey: String) {
        agentHeard(text, sessionKey: sessionKey) { _ in nil }
    }

    private func agentHeard(_ text: String, sessionKey: String, _ state: (String) -> SceneState?) {
        for block in text.matches(of: /```tuner-scene-state ([^\n]*)\n([^\n]*)\n```/) {
            scenes.first { $0.id == sessionKey + "\n" + block.1 }?.agentHeard(state(String(block.2)))
        }
        save()
    }

    func withoutAddition(_ text: String) -> String {
        text.replacing(/(?:\n*```tuner-scene-state [^\n]*\n[^\n]*\n```)+\s*$/, with: "")
    }
}

extension ScenePlayground {
    /// The scenes in the Immersive menu: a tap shows or hides one, and the trash takes it away.
    var menuItems: [ImmersiveHUDMenu.Item] {
        scenes.map { scene in
            ImmersiveHUDMenu.Item(
                title: scene.name, systemImage: scene.isShown ? "eye" : "eye.slash",
                action: { scene.isShown ? scene.hide() : scene.show() },
                onRemove: { [weak self] in self?.remove(scene) },
                key: scene.id
            )
        }
    }
}
