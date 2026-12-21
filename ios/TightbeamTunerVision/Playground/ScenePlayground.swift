import Foundation
import Observation
import RealityKit
import simd

/// Immersive scenes, their saved room placement, and state sent with the next chat message.
@MainActor @Observable
final class ScenePlayground: ChatSceneHost {
    private struct Saved: Codable {
        var scenes: [PlaygroundScene.Record] = []
        var handled: [String: [String]] = [:]
    }

    private(set) var scenes: [PlaygroundScene] = []
    @ObservationIgnored let root = Entity()
    @ObservationIgnored private var saved: Saved
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var names: [String: [URL: String]] = [:]
    @ObservationIgnored private var activeSince: Date?
    @ObservationIgnored private var isRestoring = true
    private static let key = "playgroundScenes.v2"
    private static let stateLanguage = "tuner-scene-state"
    let foldedLanguages = [stateLanguage]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        root.name = "playground"
        saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        for record in saved.scenes { add(PlaygroundScene(record: record)) }
        isRestoring = false
    }

    private func add(_ scene: PlaygroundScene) {
        scene.onChange = { [weak self] in self?.save() }
        scenes.append(scene)
        root.addChild(scene.root)
        scene.setActive(activeSince != nil)
    }

    private func save() {
        guard !isRestoring else { return }
        saved.scenes = scenes.map(\.record)
        defaults.set(try? JSONEncoder().encode(saved), forKey: Self.key)
    }

    func setActive(_ active: Bool) {
        if active { if activeSince == nil { activeSince = Date() } }
        else { activeSince = nil }
        for scene in scenes { scene.setActive(active) }
    }

    var isHoldingRoomHandle: Bool { scenes.contains(where: \.isHoldingRoomHandle) }

    func moveRoomHandle(_ entity: Entity, from start: SIMD3<Float>, to current: SIMD3<Float>) {
        guard case .playgroundScene(let id)? = entity.components[SpatialDragTargetComponent.self]?.role,
              let scene = scenes.first(where: { $0.id == id && $0.roomHandle === entity }) else { return }
        scene.moveRoomHandle(from: start, to: current)
    }

    func releaseRoomHandles() {
        for scene in scenes { scene.releaseRoomHandle() }
    }

    func step(head: simd_float4x4, sample: (SceneSource) -> Any, windowActivity: () -> SceneWindowActivities) {
        var sources: Set<SceneSource> = []
        for scene in scenes where scene.isShown { sources.formUnion(scene.subscriptions) }
        let room = SceneRoomSample(values: Dictionary(uniqueKeysWithValues: sources.map { ($0, sample($0)) }),
                                   windowActivity: sources.contains(.windows) ? windowActivity() : nil)
        for scene in scenes { scene.step(head: head, room: room) }
    }

    func remove(_ scene: PlaygroundScene) {
        scene.remove()
        scenes.removeAll { $0 === scene }
        save()
    }

    private enum Link {
        case scene(URL)
        case closeAll
        case named(String, Command)

        enum Command {
            case hide, show, remove
            case move(RoomPlacement.Direction, Float)
            case resize(Float)
        }

        init?(_ href: String) {
            if let url = ScenePlayground.sceneURL(href) {
                self = .scene(url)
                return
            }
            guard let url = URLComponents(string: href), url.scheme == "tuner", url.host == "scene",
                  url.fragment == nil else { return nil }
            if url.path == "/close-all" {
                self = .closeAll
                return
            }
            let items = url.queryItems ?? []
            func value(_ key: String) -> String? { items.first { $0.name == key }?.value }
            guard let name = value("name"), !name.isEmpty else { return nil }
            let command: Command
            switch url.path {
            case "/close", "/hide": command = .hide
            case "/show": command = .show
            case "/remove": command = .remove
            case "/move":
                guard let position = value("position"), let direction = RoomPlacement.Direction(rawValue: position)
                else { return nil }
                let distance: Float
                if let item = items.first(where: { $0.name == "distance" }) {
                    guard let raw = item.value, let number = Float(raw), number.isFinite, number > 0 else { return nil }
                    distance = number
                } else {
                    distance = RoomPlacement.defaultDistance
                }
                command = .move(direction, distance)
            case "/resize":
                guard let raw = value("scale"), let scale = Float(raw), scale.isFinite, scale > 0 else { return nil }
                command = .resize(scale)
            default: return nil
            }
            self = .named(name, command)
        }
    }

    func received(_ link: ChatHostLink, chatOpened: Date) {
        guard let action = Link(link.href) else { return }
        if case .scene(let url) = action, !link.text.isEmpty { names[link.sessionKey, default: [:]][url] = link.text }
        guard let activeSince, let createdAt = link.createdAt, createdAt >= max(activeSince, chatOpened) else { return }
        let id = "\(link.messageID)/\(link.index)"
        guard !(saved.handled[link.sessionKey] ?? []).contains(id) else { return }
        saved.handled[link.sessionKey, default: []].append(id)
        perform(action, sessionKey: link.sessionKey)
        save()
    }

    @discardableResult
    func open(_ href: URL, sessionKey: String? = nil) -> ChatSceneLinkKind? {
        guard let action = Link(href.absoluteString) else { return nil }
        perform(action, sessionKey: sessionKey)
        if case .scene = action { return .scene }
        return .command
    }

    private func perform(_ action: Link, sessionKey: String?) {
        switch action {
        case .scene(let url):
            show(url, sessionKey: sessionKey)
        case .closeAll:
            for scene in scenes { scene.hide() }
        case .named(let name, let command):
            guard let scene = scenes.first(where: { $0.name == name }) else { return }
            switch command {
            case .hide: scene.hide()
            case .show: scene.show()
            case .remove: remove(scene)
            case .move(let direction, let distance): scene.move(direction, distance: distance)
            case .resize(let scale): scene.resize(scale)
            }
        }
    }

    nonisolated private static func sceneURL(_ href: String) -> URL? {
        let prefix = "tuner://scene?url="
        guard href.hasPrefix(prefix), let url = URL(string: String(href.dropFirst(prefix.count))),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host != nil else { return nil }
        return url
    }

    private func show(_ url: URL, sessionKey: String?) {
        let name = sessionKey.flatMap { names[$0]?[url] }
        if let scene = scenes.first(where: { $0.record.block.url == url }) {
            scene.associate(sessionKey: sessionKey, name: name)
            scene.show()
        } else {
            add(PlaygroundScene(block: SceneBlock(url: url, sessionKey: sessionKey,
                                               name: name ?? url.lastPathComponent, content: nil)))
        }
        save()
    }

    func addition(to sessionKey: String) -> String? {
        let blocks = scenes.compactMap { scene -> String? in
            guard scene.record.block.sessionKey == sessionKey, scene.isShown, scene.wantsToReport else { return nil }
            return "```\(Self.stateLanguage) \(scene.name)\n\(scene.state.json)\n```"
        }
        return blocks.isEmpty ? nil : blocks.joined(separator: "\n\n")
    }

    func additionArrived(_ text: String, sessionKey: String) { agentHeard(text, sessionKey: sessionKey, arrived: true) }
    func additionLost(_ text: String, sessionKey: String) { agentHeard(text, sessionKey: sessionKey, arrived: false) }

    private func agentHeard(_ text: String, sessionKey: String, arrived: Bool) {
        for block in text.matches(of: /```tuner-scene-state [^\n]*\n([^\n]*)\n```/) {
            guard let state = SceneState(json: String(block.1)),
                  let scene = scenes.first(where: { $0.record.block.sessionKey == sessionKey && $0.record.block.url == state.url })
            else { continue }
            scene.agentHeard(arrived ? state : nil)
        }
        save()
    }

    func withoutAddition(_ text: String) -> String {
        text.replacing(/(?:\n*```tuner-scene-state [^\n]*\n[^\n]*\n```)+\s*$/, with: "")
    }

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

struct SceneBlock: Codable, Equatable {
    let url: URL
    var sessionKey: String?
    var name: String
    var content: String?
}

struct SceneState: Codable, Equatable {
    let url: URL
    var positions: [String: [Double]]
    var error: String?

    var json: String {
        let payload: [String: Any] = ["url": url.absoluteString, "positions": positions, "error": error.map { $0 as Any } ?? NSNull()]
        let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    init(url: URL, positions: [String: SIMD3<Double>], error: String?) {
        self.url = url
        self.positions = positions.mapValues { point in
            let rounded = (point * 1000).rounded(.toNearestOrAwayFromZero) / 1000
            return [rounded.x, rounded.y, rounded.z]
        }
        self.error = error
    }

    init?(json: String) {
        guard let state = try? JSONDecoder().decode(Self.self, from: Data(json.utf8)) else { return nil }
        self = state
    }
}
