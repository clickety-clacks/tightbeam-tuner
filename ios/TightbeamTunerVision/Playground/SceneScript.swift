import Foundation
import JavaScriptCore

/// Runs one scene's script in JavaScriptCore, on a queue of its own. A slow or stuck script holds
/// up only its own scene.
final class SceneScript: @unchecked Sendable {
    /// Where a hand has put a thing, and how far it moved it since the script last ran.
    struct Hand: Sendable {
        var at: SIMD3<Double>
        var by: SIMD3<Double>
    }

    /// What one run changed.
    struct Frame: Sendable {
        var changed: [String: SceneThing] = [:]
        var removed: [String] = []
        /// Shifts the whole scene from its place in the room.
        var offset: SIMD3<Double>?
        /// Everything that has moved since the scene's first version, and where it is now.
        var moved: [String: SIMD3<Double>]?
        var error: String?
    }

    private static let sceneFile = "scene.js"
    private let queue = DispatchQueue(label: "Playground scene", qos: .userInteractive)
    private let source: String
    // Only on `queue`.
    private var context: JSContext?
    private var runner: JSValue?
    private var thrown: JSValue?

    init(source: String) {
        self.source = source
    }

    /// Runs the block and the first `update`. Things named in `moved` start there instead, unless
    /// the block says `reset: true` and `honorsReset` is set.
    func start(moved: [String: SIMD3<Double>], honorsReset: Bool, then: @escaping @MainActor (Frame) -> Void) {
        perform(then) { [self] in
            guard let context = JSContext(virtualMachine: JSVirtualMachine()) else { return nil }
            self.context = context
            context.exceptionHandler = { [weak self] _, exception in self?.thrown = exception }
            runner = context.evaluateScript(Self.prelude, withSourceURL: URL(string: "tuner.js"))
            context.evaluateScript(source, withSourceURL: URL(string: Self.sceneFile))
            if thrown != nil { return nil }
            return runner?.invokeMethod("start", withArguments: [moved.mapValues(Self.list), honorsReset])
        }
    }

    /// Puts each thing a hand holds where the hand is and runs `update`.
    func move(_ hands: [String: Hand], then: @escaping @MainActor (Frame) -> Void) {
        perform(then) { [self] in
            runner?.invokeMethod("move", withArguments: [hands.mapValues { ["at": Self.list($0.at), "by": Self.list($0.by)] }])
        }
    }

    private static func list(_ v: SIMD3<Double>) -> [Double] { [v.x, v.y, v.z] }

    private func perform(_ then: @escaping @MainActor (Frame) -> Void, _ run: @escaping @Sendable () -> JSValue?) {
        queue.async { [self] in
            thrown = nil
            let result = run()
            var frame = Frame()
            if let thrown {
                frame.error = Self.message(of: thrown)
            } else if let json = result?.toString() {
                frame = Self.frame(from: json)
            }
            thrown = nil
            DispatchQueue.main.async { MainActor.assumeIsolated { then(frame) } }
        }
    }

    private static func frame(from json: String) -> Frame {
        var frame = Frame()
        guard let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return frame }
        frame.removed = root["removed"] as? [String] ?? []
        frame.offset = SceneThing.point(root["offset"])
        frame.moved = (root["moved"] as? [String: Any])?.compactMapValues(SceneThing.point)
        for (id, value) in (root["changed"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) {
            do {
                frame.changed[id] = try SceneThing(value)
            } catch {
                frame.error = frame.error ?? "\(id): \(error)"
            }
        }
        // What the script did reaches the screen even when something in it failed.
        if let failure = root["error"] as? [String: Any] {
            frame.error = located(failure["message"] as? String ?? "", stack: failure["stack"] as? String,
                                  line: failure["line"] as? Int, file: failure["file"] as? String)
        }
        return frame
    }

    private static func message(of exception: JSValue) -> String {
        func property(_ name: String) -> JSValue? {
            guard exception.isObject, let value = exception.forProperty(name), !value.isUndefined else { return nil }
            return value
        }
        return located(exception.toString() ?? "The script failed", stack: property("stack")?.toString(),
                       line: property("line").map { Int($0.toInt32()) }, file: property("sourceURL")?.toString())
    }

    /// Puts the line of the block in front: where it failed, or where it called the helper that did.
    /// Line 1 is the first line inside the fence.
    private static func located(_ message: String, stack: String?, line: Int?, file: String?) -> String {
        if file == sceneFile, let line { return "line \(line): \(message)" }
        if let stack, let place = stack.firstMatch(of: /scene\.js:(\d+)/) { return "line \(place.1): \(message)" }
        return message
    }

    /// The helpers a scene can use, and the runner that calls its `update`. The runner passes on
    /// only what changed.
    private static let prelude = #"""
    (() => {
      const globals = globalThis
      globals.add = (a, b) => [a[0] + b[0], a[1] + b[1], a[2] + b[2]]
      globals.sub = (a, b) => [a[0] - b[0], a[1] - b[1], a[2] - b[2]]
      globals.scale = (a, k) => [a[0] * k, a[1] * k, a[2] * k]
      globals.mid = (a, b) => [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2, (a[2] + b[2]) / 2]
      globals.dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
      globals.length = (a) => Math.sqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2])
      globals.normalize = (a) => { const n = Math.sqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2]); return n ? [a[0] / n, a[1] / n, a[2] / n] : [0, 0, 0] }
      globals.cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]

      let scene = null, things = {}
      let shown = {}                 // each thing as Tuner last got it, as JSON
      const moved = new Set()        // the things that are no longer where the block put them
      globals.scene = (definition) => { scene = definition }

      const run = (by) => {
        const before = {}
        for (const id in things) before[id] = JSON.stringify(things[id] && things[id].at)
        let error = null
        try {
          if (scene.update) scene.update(things, by)
        } catch (e) {
          const known = e !== null && typeof e === 'object'
          error = { message: String(e), stack: known ? e.stack : undefined, line: known ? e.line : undefined, file: known ? e.sourceURL : undefined }
        }
        const changed = {}, next = {}
        for (const id in things) {
          const json = JSON.stringify(things[id])
          next[id] = json
          if (json !== shown[id]) changed[id] = things[id]
          if (before.hasOwnProperty(id) && before[id] !== JSON.stringify(things[id] && things[id].at)) moved.add(id)
        }
        const removed = Object.keys(shown).filter((id) => !(id in next))
        shown = next
        const places = {}
        for (const id of moved) if (things[id] && things[id].at) places[id] = things[id].at
        return JSON.stringify({ changed, removed, offset: scene.at || [0, 0, 0], moved: places, error })
      }

      return {
        start(kept, honorsReset) {
          if (!scene || typeof scene !== 'object') throw new Error('The block has to call scene({ things, update })')
          if (!scene.things || typeof scene.things !== 'object') throw new Error('scene({ things }) needs an object of things')
          things = scene.things
          if (!(honorsReset && scene.reset)) {
            for (const id in kept) if (things[id]) { things[id].at = kept[id]; moved.add(id) }
          }
          const keptIDs = new Set(moved)
          const result = run({})
          // The first run places things; only what a hand moves counts as moved.
          for (const id of [...moved]) if (!keptIDs.has(id)) moved.delete(id)
          return result
        },
        move(hands) {
          const by = {}
          for (const id in hands) {
            if (!things[id]) continue
            things[id].at = hands[id].at
            moved.add(id)
            by[id] = hands[id].by
          }
          return run(by)
        },
      }
    })()
    """#
}
