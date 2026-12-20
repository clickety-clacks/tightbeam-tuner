#if DEBUG
import Foundation
import simd

/// Stands in for the user's hands in a UI test of the Immersive Space's layout, since the
/// simulator tracks no hands and does not expose the space's panels to UI tests. Launched with
/// `TUNER_UITEST_LAYOUT_PAGE` set to a page's address, the space opens that page in a window, turns
/// the turntable with two fists, and drags the page over a neighbour, stops there, goes on past it
/// and back. Then the fists raise and lower the turntable and flick it outward, and the page goes over a
/// neighbour again, far out. The fists go through the same gesture as tracked ones. At the end it
/// tells the test what the neighbours did, by asking the page's server for `report` with the
/// measurements in its query.
///
/// Without a page, the fists make whatever moves the test asks for one at a time (`Move`, through
/// `UITestControls`).
struct UITestLayoutScript {
    static let page = ProcessInfo.processInfo.environment["TUNER_UITEST_LAYOUT_PAGE"].flatMap(URL.init(string:))
    static let report = "/layout-report"

    /// What the hands do at a moment, in seconds since the windows were arranged.
    enum Act: Equatable {
        case nothing
        case open
        /// The opened window, dragged this share of the way from where it opened to right in front
        /// of its nearest neighbour; `isResting` once it has stopped over it for a moment.
        case drag(over: Float, isResting: Bool)
        case letGo
        case report
        case fists(left: SIMD3<Float>, right: SIMD3<Float>)
    }

    /// One two-fist grab: the fists close, move at a steady pace, hold still and open.
    struct Move: Codable, Equatable {
        /// How far both fists rise, in meters.
        var lift: Float = 0
        /// How far they turn about the point between them, in radians, counterclockwise from above.
        var turn: Float = 0
        /// How many times as far apart they end.
        var spread: Float = 1
        /// How long they move, and how long they then hold still before they open, in seconds.
        var seconds: Float
        var hold: Float = 0
        /// How long they are closed before they move, so that the grab is under way.
        static let before: Float = 0.2

        /// The fists' places from the head after `time`, or nil once they have opened.
        func fists(at time: Float) -> (left: SIMD3<Float>, right: SIMD3<Float>)? {
            guard time < Self.before + seconds + hold else { return nil }
            let share = min(max((time - Self.before) / seconds, 0), 1)
            let line = SIMD3(cos(turn * share), 0, -sin(turn * share)) * 0.2 * pow(spread, share)
            let middle = SIMD3<Float>(0, -0.3 + lift * share, -0.4)
            return (middle - line, middle + line)
        }
    }

    /// The move the test asked for, until it begins.
    @MainActor static var asked: Move?
    private var move: (Move, time: Float)?

    /// How far the fists raise the turntable, in meters, and when they start up and have held
    /// still at the top for long enough that the turntable's spring is at rest there.
    private static let highLift: Float = 0.25
    private static let liftTimes = (start: Float(23.5), top: Float(25.1))

    static func act(at time: Float) -> Act {
        func ramp(_ from: Float, _ to: Float, _ time: Float) -> Float { PeripheralIndicatorLayout.smoothstep((time - from) / (to - from)) }
        func fists(turn: Float, lift: Float, spread: Float) -> Act {
            let line = SIMD3(cos(turn), 0, -sin(turn)) * 0.2 * spread
            let middle = SIMD3<Float>(0, -0.3 + lift, -0.4)
            return .fists(left: middle - line, right: middle + line)
        }
        func dragging(_ time: Float) -> Act {
            let share = ramp(0, 1.5, time) + 0.3 * ramp(4, 5.5, time) - 1.3 * ramp(6, 8, time)
            return .drag(over: share, isResting: time >= 3 && time < 4)
        }
        switch time {
        case ..<4: return .nothing
        case ..<8: return .open
        case ..<11: return fists(turn: 0.5 * ramp(8.5, 10, time), lift: 0, spread: 1)
        case ..<12.5: return .nothing
        case ..<21: return dragging(time - 12.5)
        case ..<23: return .letGo
        case ..<27: return fists(turn: 0, lift: highLift * ramp(23.5, 24.5, time) - 0.2 * ramp(25.2, 26.2, time), spread: exp(1.2 * max(time - 26.5, 0)))
        case ..<30.5: return .nothing
        case ..<39: return dragging(time - 30.5)
        case ..<41: return .letGo
        default: return .report
        }
    }

    /// A closed fist centered on `palm`.
    static func fist(at palm: SIMD3<Float>) -> HandJointSample {
        let knuckle = palm + SIMD3(0, 0, -0.05)
        return HandJointSample(
            wrist: palm + SIMD3(0, 0, 0.05), palmCenter: palm,
            indexKnuckle: knuckle, indexTip: palm, middleKnuckle: knuckle, middleTip: palm,
            ringKnuckle: knuckle, ringTip: palm, littleKnuckle: knuckle, littleTip: palm
        )
    }

    /// What the neighbour did while the page was dragged over it. Distances are in meters.
    private struct Pass {
        let pageAt: SIMD3<Float>
        let neighbour: String
        let home: SIMD3<Float>
        let drawnBefore: SIMD3<Float>
        /// Where it was drawn while the page rested over it.
        var peekedAt: SIMD3<Float>?
        /// How much of it showed there, in peek strips.
        var stripsShown: Float = 0
        var movedAtRest: Float = 0
        /// How far it moved from there as the page went on.
        var movedOn: Float = 0
        /// How far its own and drawn places changed once the page had gone.
        var homeMoved: Float = 0
        var leftFromStart: Float = 0
    }

    private var time: Float = 0
    private var opened: String?
    private var pass: Pass?
    private var passes: [Pass] = []
    private var hasReported = false
    /// The opened window's height before the fists raise it, and how far up it went with them.
    private var heightBeforeLift: Float?
    private var rise: Float?

    @MainActor
    private func quad(_ id: String, in turntable: SpatialTurntableController) -> WindowQuad? {
        turntable.window(for: id).map { window in
            var drawn = turntable.drawnWindow(window)
            let scale = CGFloat(turntable.drawnScale(id))
            drawn.size = CGSize(width: drawn.size.width * scale, height: drawn.size.height * scale)
            return SpatialTurntableController.quad(of: drawn)
        }
    }

    /// Notes what the neighbour does while the page is over it.
    @MainActor
    private mutating func watchNeighbour(isResting: Bool, turntable: SpatialTurntableController, eye: SIMD3<Float>) {
        guard let pass, isResting || pass.peekedAt != nil, let drawn = quad(pass.neighbour, in: turntable) else { return }
        guard let peekedAt = pass.peekedAt else {
            let others = turntable.windows.filter { $0.agentID != pass.neighbour }.compactMap { quad($0.agentID, in: turntable) }
            self.pass?.peekedAt = drawn.center
            self.pass?.stripsShown = WindowOcclusion.visibleArea(of: drawn, past: others, from: eye) / WindowOcclusion.peekArea(of: drawn, from: eye)
            return
        }
        let moved = simd_distance(drawn.center, peekedAt)
        if isResting {
            self.pass?.movedAtRest = max(pass.movedAtRest, moved)
        } else {
            self.pass?.movedOn = max(pass.movedOn, moved)
        }
    }

    /// Ends a drag once the neighbour has had time to go home.
    @MainActor
    private mutating func endPass(turntable: SpatialTurntableController) {
        guard var ended = pass, let window = turntable.window(for: ended.neighbour) else { return }
        ended.homeMoved = simd_distance(window.localPosition, ended.home)
        ended.leftFromStart = simd_distance(turntable.drawnWindow(window).localPosition, ended.drawnBefore)
        passes.append(ended)
        pass = nil
    }

    private func sendReport(to page: URL) {
        var address = URLComponents(url: page, resolvingAgainstBaseURL: false)
        address?.path = Self.report
        address?.queryItems = zip(["near", "far"], passes).flatMap { name, pass in
            [
                "peeked": simd_distance(pass.peekedAt ?? pass.drawnBefore, pass.drawnBefore), "stripsShown": pass.stripsShown,
                "movedAtRest": pass.movedAtRest, "movedOn": pass.movedOn,
                "homeMoved": pass.homeMoved, "leftFromStart": pass.leftFromStart,
                "drawnFromHomeAtStart": simd_distance(pass.drawnBefore, pass.home),
            ].map { URLQueryItem(name: "\(name).\($0.key)", value: "\($0.value)") }
        }
        address?.queryItems?.append(URLQueryItem(name: "lift.hands", value: "\(Self.highLift)"))
        address?.queryItems?.append(URLQueryItem(name: "lift.windows", value: "\(rise ?? 0)"))
        if let url = address?.url { URLSession.shared.dataTask(with: url).resume() }
    }

    /// Advances the script a frame, before the frame's tracking is read.
    @MainActor
    mutating func step(deltaTime: Float, model: VisionAppModel, turntable: SpatialTurntableController, tracking: SpatialTrackingCoordinator) {
        guard let page = Self.page else { return stepMove(deltaTime: deltaTime, tracking: tracking) }
        time += deltaTime
        let head = tracking.headTransform
        let act = Self.act(at: time)
        switch act {
        case .drag, .letGo: break
        default: endPass(turntable: turntable)
        }
        switch act {
        case .nothing:
            tracking.setUITestHands(left: nil, right: nil)
        case .open:
            if opened == nil { opened = model.openBrowser(page).windowKey }
        case .drag(let share, let isResting):
            guard let opened, let window = turntable.window(for: opened) else { return }
            if pass == nil {
                guard let nearest = turntable.windows.filter({ $0.agentID != opened }).min(by: {
                    simd_distance($0.localPosition, window.localPosition) < simd_distance($1.localPosition, window.localPosition)
                }) else { return }
                pass = Pass(pageAt: window.localPosition, neighbour: nearest.agentID, home: nearest.localPosition,
                            drawnBefore: turntable.drawnWindow(nearest).localPosition)
                turntable.beginDrag(agentID: opened)
            }
            guard let pass else { return }
            let eye = turntable.localEyePoint(from: head)
            watchNeighbour(isResting: isResting, turntable: turntable, eye: eye)
            let from = pass.pageAt - eye, to = pass.drawnBefore - eye
            let over = simd_quatf(from: simd_normalize(from), to: simd_normalize(to))
            let turn = simd_quatf(angle: over.angle * share, axis: over.axis)
            // Nearer than the neighbour, the window hides all of it.
            let distance = simd_mix(simd_length(from), 0.75 * simd_length(to), min(share, 1))
            let position = eye + turn.act(simd_normalize(from)) * distance
            turntable.moveWindow(agentID: opened, toLocalPosition: position, headTransform: head)
        case .letGo:
            turntable.endHandMoves()
        case .report:
            if !hasReported { sendReport(to: page) }
            hasReported = true
        case .fists(let left, let right):
            Self.close(left, right, tracking: tracking)
            guard let opened, let height = turntable.window(for: opened)?.localPosition.y else { return }
            if time > 23, time < Self.liftTimes.start { heightBeforeLift = height }
            if time >= Self.liftTimes.top, rise == nil, let heightBeforeLift { rise = height - heightBeforeLift }
        }
    }

    /// Holds both fists closed at these places from the head.
    @MainActor
    private static func close(_ left: SIMD3<Float>, _ right: SIMD3<Float>, tracking: SpatialTrackingCoordinator) {
        let head = HeadSpace.leveled(tracking.headTransform)
        func world(_ point: SIMD3<Float>) -> SIMD3<Float> {
            let placed = head * SIMD4(point, 1)
            return SIMD3(placed.x, placed.y, placed.z)
        }
        tracking.setUITestHands(left: fist(at: world(left)), right: fist(at: world(right)))
    }

    @MainActor
    private mutating func stepMove(deltaTime: Float, tracking: SpatialTrackingCoordinator) {
        if let asked = Self.asked { (move, Self.asked) = ((asked, 0), nil) }
        guard let (move, time) = move else { return }
        if let fists = move.fists(at: time) {
            Self.close(fists.left, fists.right, tracking: tracking)
            self.move = (move, time + deltaTime)
        } else {
            tracking.setUITestHands(left: nil, right: nil)
            self.move = nil
        }
    }
}
#endif
