import Foundation
import Observation
import RealityKit
import simd

@MainActor @Observable
final class PlaygroundScene {
    struct Record: Codable {
        var block: SceneBlock
        var isShown = true
        var placement: RoomPlacement?
        var scale: Float?
        var pendingMove: Move?
        var moves: [SceneScript.Move] = []
        var changed = false
        var error: String?
        var positions: [String: SIMD3<Double>]?
    }

    struct Move: Codable {
        let direction: RoomPlacement.Direction
        let distance: Float
    }

    @ObservationIgnored private(set) var record: Record
    private(set) var isShown: Bool
    private(set) var error: String?

    @ObservationIgnored private let drawing = SceneDrawing()
    @ObservationIgnored private var script: SceneScript?
    @ObservationIgnored private var candidate: SceneScript?
    @ObservationIgnored private var restoring: SceneScript?
    @ObservationIgnored private var ready: (script: SceneScript, frame: SceneDrawing.Frame, base: [SceneScript.Move], text: String, preserveError: Bool)?
    private struct Hold {
        let id: UUID
        let start: SIMD3<Float>
    }

    @ObservationIgnored private var holds: [String: Hold] = [:]
    @ObservationIgnored private var waiting: [(id: UUID, input: SceneScript.Input)] = []
    // While hands overlap, keep enough information to remove an entire failed gesture and
    // still replay the other hand's successful movements in order.
    @ObservationIgnored private var beforeGestures: [SceneScript.Move] = []
    @ObservationIgnored private var gestureMoves: [(id: UUID, move: SceneScript.Move)] = []
    @ObservationIgnored private var running = false
    @ObservationIgnored private var usesFrames = false
    @ObservationIgnored private(set) var subscriptions: Set<SceneSource> = []
    @ObservationIgnored private var latestRoom: SceneRoomSample?
    @ObservationIgnored private var needsFrame = false
    @ObservationIgnored private var needsRefresh = false
    @ObservationIgnored var onChange: () -> Void = {}

    @ObservationIgnored private var active = false
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var lastText: String?
    @ObservationIgnored private var etag: String?
    @ObservationIgnored private var lastModified: String?
    @ObservationIgnored private var fetchError: String?

    var id: String { record.block.url.absoluteString }
    private(set) var name: String
    @ObservationIgnored let root = Entity()
    @ObservationIgnored private(set) lazy var roomHandle = TurntableWindowEntities.makeGrabHandle(
        name: "playground-room-handle", width: ChatWindowControlLayout.barWidth,
        height: ChatWindowControlLayout.strokeWidth, role: .playgroundScene(id: id)
    )
    @ObservationIgnored private var dragStart: SIMD3<Float>?
    @ObservationIgnored private var needsHandlePlacement = false
    var isHoldingRoomHandle: Bool { dragStart != nil }
    var isHoldingContent: Bool { isHoldingRoomHandle || drawing.isManipulating }

    init(block: SceneBlock) {
        record = Record(block: block)
        isShown = true
        name = block.name
        prepare()
    }

    init(record: Record) {
        self.record = record
        isShown = record.isShown
        error = record.error
        name = record.block.name
        prepare()
    }

    private func prepare() {
        root.name = "scene-\(name)"
        root.isEnabled = false
        root.addChild(drawing.root)
        drawing.root.scale = SIMD3(repeating: record.scale ?? 1)
        roomHandle.isEnabled = false
        root.addChild(roomHandle)
    }

    private func updateRoomHandle(draggable: Bool) {
        if draggable {
            placeRoomHandle()
        } else {
            needsHandlePlacement = false
            roomHandle.isEnabled = false
        }
    }

    private func placeRoomHandle() {
        guard !isHoldingRoomHandle else {
            needsHandlePlacement = true
            return
        }
        needsHandlePlacement = false
        // Use the installed drawing's bounds so the bar does not chase animation or authored drags.
        let bounds = drawing.root.visualBounds(relativeTo: root)
        let clearance = 2 * RoomGrab.smallestReach
        let edge = bounds.isEmpty ? .zero : SIMD3(bounds.center.x, bounds.min.y, bounds.max.z)
        roomHandle.position = edge + SIMD3(0, -clearance, ChatWindowControlLayout.frontOffset)
        roomHandle.isEnabled = true
    }

    func moveRoomHandle(from start: SIMD3<Float>, to current: SIMD3<Float>) {
        guard active, root.isEnabled, roomHandle.isEnabled, var placement = record.placement else { return }
        let origin = dragStart ?? placement.position
        dragStart = origin
        placement.position = origin + (current - start)
        record.placement = placement
        root.position = placement.position
    }

    func releaseRoomHandle() {
        guard isHoldingRoomHandle else { return }
        dragStart = nil
        if needsHandlePlacement { placeRoomHandle() }
        onChange()
        swapWhenIdle()
    }

    func associate(sessionKey: String?, name: String?) {
        if let sessionKey { record.block.sessionKey = sessionKey }
        if let name {
            self.name = name
            record.block.name = name
        }
    }

    func setActive(_ active: Bool) {
        self.active = active
        if !active {
            latestRoom = nil
            drawing.stopObservingManipulation()
            releaseRoomHandle()
        }
        updatePolling()
    }

    func show() {
        guard !isShown else { return }
        isShown = true
        record.isShown = true
        updatePolling()
        onChange()
    }

    private func updatePolling() {
        guard isShown, active else {
            poll?.cancel()
            poll = nil
            return
        }
        if lastText == nil { lastText = record.block.content }
        restoreIfNeeded()
        guard poll == nil else { return }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                await self?.fetch()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// A saved working file can fill the room independently of a fresh fetch.
    /// A broken first response after relaunch must leave that cached picture intact.
    private func restoreIfNeeded() {
        guard script == nil, restoring == nil, let text = record.block.content else { return }
        let cached = makeScript()
        restoring = cached
        cached.load(text, moves: record.moves) { [weak self, weak cached] result in
            guard let self, let cached, restoring === cached else { return }
            restoring = nil
            guard script == nil else { return }
            switch result.flatMap(drawing.validate) {
            case .success(let frame):
                script = cached
                apply(frame)
                updateRoomHandle(draggable: frame.script.draggable)
            case .failure(let failure):
                if candidate == nil, error == nil { setError(failure.message) }
            }
        }
    }

    private func fetch() async {
        var request = URLRequest(url: record.block.url, cachePolicy: .reloadIgnoringLocalCacheData)
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let lastModified { request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since") }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard !Task.isCancelled else { return }
            guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if response.statusCode == 304 { clearFetchError(); return }
            guard (200..<300).contains(response.statusCode) else {
                networkError("Scene file returned HTTP \(response.statusCode)")
                return
            }
            guard let text = String(data: data, encoding: .utf8) else {
                networkError("Scene file is not UTF-8")
                return
            }
            etag = response.value(forHTTPHeaderField: "ETag")
            lastModified = response.value(forHTTPHeaderField: "Last-Modified")
            clearFetchError()
            guard text != lastText else { return }
            lastText = text
            load(text)
        } catch {
            guard !Task.isCancelled else { return }
            networkError("Scene file could not be loaded: \(error.localizedDescription)")
        }
    }

    private func networkError(_ message: String) {
        guard fetchError != message else { return }
        fetchError = message
        record.changed = true
        onChange()
    }

    private func clearFetchError() {
        guard fetchError != nil else { return }
        fetchError = nil
        record.changed = true
        onChange()
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        record.isShown = false
        latestRoom = nil
        root.isEnabled = false
        drawing.stopObservingManipulation()
        releaseRoomHandle()
        updatePolling()
        drawing.releaseHandles()
        onChange()
    }

    func remove() {
        setActive(false)
        script = nil
        candidate = nil
        restoring = nil
        ready = nil
        waiting.removeAll()
        drawing.releaseHandles()
        root.removeFromParent()
    }

    func move(_ direction: RoomPlacement.Direction, distance: Float) {
        record.pendingMove = Move(direction: direction, distance: distance)
        onChange()
    }

    func resize(_ scale: Float) {
        record.scale = scale
        drawing.root.scale = SIMD3(repeating: scale)
        if roomHandle.isEnabled { placeRoomHandle() }
        onChange()
    }

    #if DEBUG
    var uiTestScale: SIMD3<Float> { drawing.root.scale }
    var uiTestTriangles: [SceneDrawing.TriangleReport] { drawing.uiTestTriangles }
    var uiTestMaterials: [SceneDrawing.MaterialReport] { drawing.uiTestMaterials }

    func uiTestManipulate(_ name: String, translation: SIMD3<Float>, yaw: Float, scale: Float,
                          planeHitSize: SIMD3<Float>) -> Bool {
        let pose = Transform(scale: SIMD3(repeating: scale),
                             rotation: simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)), translation: translation)
        guard root.isEnabled, drawing.uiTestManipulate(name, pose: pose, planeHitSize: planeHitSize) else { return false }
        manipulationEnded()
        return true
    }
    #endif

    func step(head: simd_float4x4, room: SceneRoomSample) {
        root.isEnabled = isShown
        if isShown || record.pendingMove != nil {
            var placement = record.placement ?? .inFront(of: head)
            let pendingMove = record.pendingMove
            if let move = pendingMove {
                let before = placement.position
                placement.move(move.direction, distance: move.distance, from: head)
                if let start = dragStart { dragStart = start + (placement.position - before) }
                record.pendingMove = nil
            }
            if record.placement != placement || pendingMove != nil {
                record.placement = placement
                onChange()
            }
            if root.transform != placement.transform { root.transform = placement.transform }
        }
        guard isShown else { return }
        drawing.observeManipulation { [weak self] in self?.manipulationEnded() }
        drawing.updateViewpoint(SIMD3(head.columns.3.x, head.columns.3.y, head.columns.3.z))
        if !subscriptions.isEmpty { latestRoom = room }
        if usesFrames || !subscriptions.isEmpty {
            needsFrame = true
            runIfNeeded()
        }
    }

    private func makeScript() -> SceneScript {
        SceneScript { [weak self] sender in
            guard let self, script === sender, isShown, active else { return }
            needsRefresh = true
            runIfNeeded()
        }
    }

    private func load(_ text: String, preserveError: Bool = false) {
        let next = makeScript()
        let base = record.moves
        let honorReset = text != record.block.content
        ready = nil
        candidate = next
        reportedLoading = false
        next.load(text, moves: base, honorReset: honorReset) { [weak self, weak next] result in
            guard let self, let next, candidate === next else { return }
            switch result.flatMap(drawing.validate) {
            case .failure(let failure):
                candidate = nil
                setError(failure.message)
                restoreIfNeeded()
            case .success(let frame):
                ready = (next, frame, base, text, preserveError)
                swapWhenIdle()
            }
        }
    }

    private func swapWhenIdle() {
        guard !isHoldingContent, holds.isEmpty, waiting.isEmpty, !running, let ready else { return }
        self.ready = nil
        if ready.frame.script.resetsMoves {
            record.moves = []
            install(ready.script, frame: ready.frame, text: ready.text)
            if !ready.preserveError { setError(nil) }
            return
        }
        // A concurrent drag can replace the tail of the replay list. A fresh
        // candidate in that case runs the now-current list exactly once.
        guard record.moves.starts(with: ready.base) else {
            load(ready.text, preserveError: ready.preserveError)
            return
        }
        let extra = Array(record.moves.dropFirst(ready.base.count))
        if extra.isEmpty {
            install(ready.script, frame: ready.frame, text: ready.text)
            if !ready.preserveError { setError(nil) }
        } else {
            // Finish on the candidate queue before replacing the displayed scene.
            let applied = record.moves
            ready.script.replay(extra) { [weak self, weak next = ready.script] result in
                guard let self, let next, candidate === next else { return }
                switch result.flatMap(drawing.validate) {
                case .success(let frame):
                    self.ready = (next, frame, applied, ready.text, ready.preserveError)
                    swapWhenIdle()
                case .failure(let failure):
                    candidate = nil
                    setError(failure.message)
                    restoreIfNeeded()
                }
            }
        }
    }

    private func install(_ next: SceneScript, frame: SceneDrawing.Frame, text: String) {
        script = next
        candidate = nil
        restoring = nil
        record.block.content = text
        apply(frame)
        updateRoomHandle(draggable: frame.script.draggable)
        onChange()
    }

    private func apply(_ frame: SceneDrawing.Frame) {
        usesFrames = frame.script.hasFrames
        subscriptions = frame.script.subscribe
        record.positions = frame.script.positions.compactMapValues { values in
            guard values.count == 3 else { return nil }
            return SIMD3(values[0], values[1], values[2])
        }
        drawing.apply(frame) { [weak self] name, phase in self?.grab(name, phase) }
    }

    private func manipulationEnded() {
        record.changed = true
        onChange()
        swapWhenIdle()
    }

    private func grab(_ name: String, _ phase: RoomGrab.Phase) {
        guard script != nil else { return }
        switch phase {
        case .began:
            guard let start = drawing.handles[name]?.position else { return }
            if holds.isEmpty, waiting.isEmpty, !running { beforeGestures = record.moves }
            let id = UUID()
            holds[name] = Hold(id: id, start: start)
            waiting.append((id, .init(kind: .begin, name: name)))
        case .moved(let to):
            guard let hold = holds[name] else { return }
            if let previous = waiting.lastIndex(where: { $0.id == hold.id && $0.input.kind == .move }) {
                waiting.remove(at: previous)
            }
            waiting.append((hold.id, .init(kind: .move, name: name, delta: to - hold.start)))
        case .ended:
            guard let hold = holds.removeValue(forKey: name) else { return }
            waiting.append((hold.id, .init(kind: .end, name: name)))
        }
        runIfNeeded()
    }

    private func runIfNeeded() {
        guard !running, let script else { return }
        if waiting.isEmpty {
            refreshIfNeeded(script)
            return
        }
        running = true
        let pending = waiting.removeFirst()
        script.input(pending.input) { [weak self, weak script] result in
            guard let self, let script, self.script === script else { return }
            running = false
            switch result.flatMap({ frame, move in drawing.validate(frame).map { ($0, move) } }) {
            case .success(let (frame, move)):
                if let move {
                    gestureMoves.append((pending.id, move))
                    append(move)
                    record.changed = true
                }
                apply(frame)
                if holds.isEmpty, waiting.isEmpty {
                    if !gestureMoves.isEmpty { onChange() }
                    beforeGestures.removeAll()
                    gestureMoves.removeAll()
                }
                runIfNeeded()
                swapWhenIdle()
            case .failure(let failure):
                recover(failure, failedGesture: pending.id)
            }
        }
    }

    private func refreshIfNeeded(_ script: SceneScript) {
        guard isShown, active, needsRefresh || needsFrame else { return }
        let animate = needsFrame
        let input: Data?
        if animate, !subscriptions.isEmpty {
            // A replacement may declare sources absent from the preceding tick.
            input = latestRoom?.input(for: subscriptions, sceneFromRoom: drawing.root.transformMatrix(relativeTo: nil).inverse)
            guard input != nil else { return }
        } else {
            input = nil
        }
        needsFrame = false
        needsRefresh = false
        running = true
        let activity = subscriptions.contains(.windows) ? latestRoom?.windowActivity : nil
        script.refresh(animate: animate, input: input, activity: activity) { [weak self, weak script] result in
            guard let self, let script, self.script === script else { return }
            running = false
            switch result.flatMap(drawing.validate) {
            case .success(let frame):
                apply(frame)
                swapWhenIdle()
                runIfNeeded()
            case .failure(let failure):
                recover(failure, failedGesture: nil)
            }
        }
    }

    private func recover(_ failure: SceneScript.Failure, failedGesture: UUID?) {
        script = nil
        waiting.removeAll()
        holds.removeAll()
        drawing.releaseHandles()
        if let failedGesture {
            record.moves = beforeGestures
            for entry in gestureMoves where entry.id != failedGesture { append(entry.move) }
        }
        beforeGestures.removeAll()
        gestureMoves.removeAll()
        needsFrame = false
        needsRefresh = false
        setError(failure.message)
        onChange()
        if candidate == nil {
            restoreIfNeeded()
        } else {
            swapWhenIdle()
        }
    }

    private func append(_ move: SceneScript.Move) {
        if record.moves.last?.name == move.name { record.moves.removeLast() }
        record.moves.append(move)
    }

    private func setError(_ message: String?) {
        guard error != message else { return }
        error = message
        record.error = message
        record.changed = true
        onChange()
    }

    var wantsToReport: Bool { record.changed || (candidate != nil && ready == nil && !reportedLoading) }
    @ObservationIgnored private var reportedLoading = false

    var state: SceneState {
        SceneState(url: record.block.url, positions: drawing.positions(record.positions ?? [:]),
                   error: fetchError ?? error ?? (candidate != nil && ready == nil ? "The scene is still loading" : nil))
    }

    func agentHeard(_ state: SceneState?) {
        if state == nil { record.changed = true }
        else if state == self.state {
            record.changed = false
            reportedLoading = candidate != nil && ready == nil
        }
    }

    #if DEBUG
    func uiTestDrag(_ name: String, by distance: SIMD3<Float>, seconds: Float) async -> Bool {
        guard let handle = drawing.handles[name], root.isEnabled,
              handle.components.has(GestureComponent.self),
              !handle.components.has(SpatialDragTargetComponent.self) else { return false }
        await RoomGrab.shared.uiTestDrag(handle, by: distance, seconds: seconds) { [weak self] in self?.grab(name, $0) }
        return true
    }
    #endif
}
