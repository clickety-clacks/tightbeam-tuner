import Foundation
import JavaScriptCore
import simd

enum SceneSource: String, Decodable, Sendable {
    case windows, rows, turntable, indicators, head, hands
}

/// The existing public activity fields, separate from the per-frame pose payload.
struct SceneWindowActivity: Codable, Equatable, Sendable {
    let kind: String
    let mode: String
    var unread: Bool?
    var submissionSequence: Int?
    var promptSequence: Int?
    var replySequence: Int?
    var progress: Double?
}

struct SceneWindowActivities: Sendable {
    var revision = 0
    var values: [String: SceneWindowActivity] = [:]
}

/// Each JS runtime compares with what it has received, even if it skipped workspace samples.
struct SceneWindowActivityDelivery {
    private var last: SceneWindowActivities?

    mutating func delta(for sample: SceneWindowActivities) -> Data? {
        guard last?.revision != sample.revision else { return nil }
        let previous = last?.values ?? [:]
        var changes: [String: SceneWindowActivity?] = [:]
        for (id, activity) in sample.values where previous[id] != activity { changes[id] = activity }
        for id in previous.keys where sample.values[id] == nil { changes[id] = .some(nil) }
        last = sample
        return changes.isEmpty ? nil : try? JSONEncoder().encode(changes)
    }
}

/// Captured once per workspace tick and shared by the scenes on the main actor.
struct SceneRoomSample {
    let values: [SceneSource: Any]
    let windowActivity: SceneWindowActivities?

    func input(for sources: Set<SceneSource>, sceneFromRoom: simd_float4x4) -> Data? {
        var selected: [String: Any] = [:]
        for source in sources {
            guard let value = values[source] else { return nil }
            selected[source.rawValue] = value
        }
        let columns = sceneFromRoom.columns
        let matrix = [columns.0, columns.1, columns.2, columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }
        return try? JSONSerialization.data(withJSONObject: ["sources": selected, "sceneFromRoom": matrix])
    }
}

/// One version of a scene and its JavaScript virtual machine. Every call into JavaScript
/// runs on this instance's queue, including the scheduler's timers.
final class SceneScript: @unchecked Sendable {
    struct Move: Codable, Equatable, Sendable {
        let name: String
        let to: [Double]

        var arguments: [String: Any] { ["name": name, "to": to] }
    }

    struct Input: Sendable {
        enum Kind: String, Sendable { case begin, move, end }
        let kind: Kind
        let name: String
        var delta: SIMD3<Float> = .zero

        var arguments: [String: Any] {
            ["kind": kind.rawValue, "name": name, "delta": [delta.x, delta.y, delta.z]]
        }
    }

    struct Triangles: Decodable, Equatable, Sendable {
        let positions: [[Float]]
        let normals: [[Float]]?
        let indices: [UInt32]?
        let skin: Skin?
    }

    /// A Three.js SkinnedMesh binding: four influences per vertex and each joint's inverse bind pose.
    struct Skin: Decodable, Equatable, Sendable {
        let joints: [[Int]]
        let weights: [[Float]]
        let inverseBindPoses: [[Float]]
    }

    struct Part: Decodable, Equatable, Sendable {
        let id: String
        let kind: String
        let handle: String?
        let billboard: String?
        let manipulation: String?
        let name: String?
        var matrix: [Float]
        let color: [Float]?
        let points: [[Float]]?
        let triangles: Triangles?
        /// Each skin joint's current pose relative to the mesh, column-major.
        let joints: [[Float]]?
        let width: Float?
        let worldUnits: Bool?
        let radius: Float?
        let opacity: Float?
        /// "standard" for a MeshStandardMaterial; absent for the unlit materials.
        let material: String?
        let roughness: Float?
        let metalness: Float?
        let emissive: [Float]?
        let emissiveIntensity: Float?
        let softness: Float?
        let glow: Float?
        let height: Float?
        let text: String?
        let icon: String?
        let size: Float?
        let offset: Float?
        let anchorX: String?
        let anchorY: String?
        let anchorXOffset: Float?
        let anchorYOffset: Float?
    }

    struct Frame: Decodable, Sendable {
        let parts: [Part]
        /// When present, parts contains all handles and these matrices update the other drawings in place.
        let transforms: [String: [Float]]?
        let positions: [String: [Double]]
        let hasFrames: Bool
        let resetsMoves: Bool
        let draggable: Bool
        let subscribe: Set<SceneSource>
    }

    struct Failure: Error, Sendable {
        let message: String
    }

    typealias Reply<T: Sendable> = @MainActor @Sendable (Result<T, Failure>) -> Void

    private static let bundleSource: String? = Bundle.main.url(forResource: "scene-runtime", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    private let onTimer: @MainActor @Sendable (SceneScript) -> Void
    private var loadedAt: UInt64 = 0

    init(onTimer: @escaping @MainActor @Sendable (SceneScript) -> Void) {
        self.onTimer = onTimer
    }

    private let queue = DispatchQueue(label: "Playground scene", qos: .userInitiated)
    // Accessed only on queue.
    private var context: JSContext?
    private var session: JSValue?
    private var error: Failure?
    private var pendingTimerError: Failure?
    private var timers: [Int: JSValue] = [:]
    private var nextTimer = 0
    private var windowActivityDelivery = SceneWindowActivityDelivery()

    func load(_ text: String, moves: [Move], honorReset: Bool = false, reply: @escaping Reply<Frame>) {
        queue.async { [self] in
            guard let source = Self.bundleSource,
                  let context = JSContext(virtualMachine: JSVirtualMachine()) else {
                deliver(reply, .failure(Failure(message: "The scene runtime could not be loaded")))
                return
            }
            self.context = context
            windowActivityDelivery = SceneWindowActivityDelivery()
            context.exceptionHandler = { [weak self] _, exception in
                self?.error = Failure(message: exception?.toString() ?? "The scene script failed")
            }
            installTimers(in: context)
            context.evaluateScript(Self.globals)
            context.evaluateScript(source)
            let promise = context.objectForKeyedSubscript("Tuner")?.invokeMethod("openScene", withArguments: [
                text, moves.map(\.arguments), honorReset,
            ])
            if let error {
                deliver(reply, .failure(error))
                return
            }
            let loaded: @convention(block) (JSValue) -> Void = { [weak self] value in
                guard let self else { return }
                self.session = value
                self.loadedAt = DispatchTime.now().uptimeNanoseconds
                self.deliver(reply, self.snapshot())
            }
            let failed: @convention(block) (JSValue) -> Void = { [weak self] value in
                self?.deliver(reply, .failure(Failure(message: value.toString() ?? "The scene script failed")))
            }
            promise?.invokeMethod("then", withArguments: [loaded, failed])
        }
    }

    func replay(_ moves: [Move], reply: @escaping Reply<Frame>) {
        queue.async { [self] in
            error = nil
            session?.invokeMethod("replay", withArguments: [moves.map(\.arguments)])
            deliver(reply, snapshot())
        }
    }

    func input(_ input: Input, reply: @escaping Reply<(Frame, Move?)>) {
        queue.async { [self] in
            error = nil
            let value = session?.invokeMethod("input", withArguments: [input.arguments])
            let move: Move?
            if let value, value.isObject,
               let name = value.forProperty("name")?.toString(),
               let xyz = value.forProperty("to")?.toArray() as? [Double] {
                move = Move(name: name, to: xyz)
            } else {
                move = nil
            }
            deliver(reply, snapshot(gesture: input.kind.rawValue).map { ($0, move) })
        }
    }

    func refresh(animate: Bool, input: Data?, activity: SceneWindowActivities?, reply: @escaping Reply<Frame>) {
        queue.async { [self] in
            if let pendingTimerError {
                self.pendingTimerError = nil
                deliver(reply, .failure(pendingTimerError))
                return
            }
            error = nil
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - loadedAt) / 1_000_000_000
            var arguments: [Any] = [animate ? elapsed as Any : NSNull()]
            if let input {
                arguments.append(String(decoding: input, as: UTF8.self))
                if let activity, let delta = windowActivityDelivery.delta(for: activity) {
                    arguments.append(String(decoding: delta, as: UTF8.self))
                }
            }
            let value = session?.invokeMethod("advance", withArguments: arguments)
            deliver(reply, decodeFrame(value))
        }
    }

    private func snapshot(gesture: String = "") -> Result<Frame, Failure> {
        if let error { return .failure(error) }
        return decodeFrame(session?.invokeMethod("snapshot", withArguments: [gesture]))
    }

    private func decodeFrame(_ value: JSValue?) -> Result<Frame, Failure> {
        if let error { return .failure(error) }
        guard let value, value.isObject,
              let json = context?.objectForKeyedSubscript("JSON")?.invokeMethod("stringify", withArguments: [value])?.toString() else {
            return .failure(Failure(message: "The scene did not produce a frame"))
        }
        do {
            return .success(try JSONDecoder().decode(Frame.self, from: Data(json.utf8)))
        } catch {
            return .failure(Failure(message: "The scene produced invalid drawing values: \(error)"))
        }
    }

    private func deliver<T>(_ reply: @escaping Reply<T>, _ result: Result<T, Failure>) {
        DispatchQueue.main.async { reply(result) }
    }

    private func installTimers(in context: JSContext) {
        let schedule: @convention(block) (JSValue, Double) -> Int = { [weak self] callback, milliseconds in
            guard let self, milliseconds.isFinite else { return 0 }
            self.nextTimer += 1
            let id = self.nextTimer
            self.timers[id] = callback
            self.queue.asyncAfter(deadline: .now() + max(milliseconds, 0) / 1000) { [weak self] in
                guard let self, let callback = timers.removeValue(forKey: id) else { return }
                let previous = error
                error = nil
                callback.call(withArguments: [])
                if let error { pendingTimerError = error }
                error = previous
                if session != nil {
                    DispatchQueue.main.async { [weak self] in
                        if let self { onTimer(self) }
                    }
                }
            }
            return id
        }
        let cancel: @convention(block) (Int) -> Void = { [weak self] id in
            self?.timers[id] = nil
        }
        context.setObject(schedule, forKeyedSubscript: "setTimeout" as NSString)
        context.setObject(cancel, forKeyedSubscript: "clearTimeout" as NSString)
    }

    private static let globals = """
    globalThis.console ??= { log() {}, warn() {}, error() {}, info() {}, debug() {} };
    globalThis.performance ??= { now: () => Date.now() };
    globalThis.queueMicrotask ??= f => Promise.resolve().then(f);
    """
}
