#if DEBUG
import Foundation
import RealityKit
import simd

/// Stands in for the hands in a UI test that drags or resizes windows, by their bars and corners or
/// from anywhere on them during a gather, since the simulator tracks none and a UI test's own taps do not reach the Immersive Space, and tells the test where
/// things are, since the space's panels are not exposed to it. With `TUNER_UITEST_GATHER_DRAG` set
/// to an address, the app asks for it five times a second with a `Report` in the query's `state`,
/// and the answer is the `Hands` to hold.
///
/// The hands go through the same gestures as tracked ones. The pinch lands on the nearest thing in
/// the scene that a line from the eye through its place on the window meets, as a look and pinch
/// does, and drags it through the same code. Like a real one, it lasts only as long as what it
/// landed on.
@MainActor
final class UITestGatherDrag {
    struct Hands: Codable, Equatable {
        struct Pinch: Codable, Equatable {
            enum End: String, Codable { case release, cancel }

            /// The window it aims at, and where on it from its center, in meters.
            var window: String
            var at: [Float]
            /// How far the hand has gone since, in meters in the space.
            var moved: [Float]
            var cancelled: Bool?
            /// Keeps the recorded target so opening can inject a late release after it disappeared.
            var releaseAfterTargetDisappears: Bool?
            /// End this pinch on arrival, with the recent hand samples still available.
            var end: End?
        }

        enum Hand: String, Codable { case none, open, fist }

        var left = Hand.none
        var right = Hand.none
        /// A pinch, while it lasts, whatever the hands above do.
        var pinch: Pinch?
        /// A pinch on an indicator, until it has ended.
        var carry: Carry?
    }

    struct Carry: Codable, Equatable {
        enum Phase: String, Codable { case held, opened, cancelled, tapped, aborted }

        var indicator: String
        /// How far the hand has gone from the indicator's center, in meters in the space.
        var moved: [Float]
        var phase: Phase
        var hand: String?
        /// Substitute this joint sample for the source hand after the begin event.
        var handAfterBegin: Hands.Hand?
        var trackedSide: String?
        var replayPreviousRelease: Bool?
        /// Where the hand is instead of `moved` on every frame after the one the pinch began on, so a
        /// hand can move within a frame of pinching.
        var movedAfterBegin: [Float]?
    }

    struct Report: Codable {
        struct Window: Codable {
            var key: String
            /// Where its center is in the space, in meters.
            var position: [Float]
            /// The window's resting position in turntable space, independent of simulated gaze.
            var restingPosition: [Float]
            var isDragged: Bool
            var isCoasting: Bool
            var isCarried: Bool
            var anchor: [Float]
            var saved: [Float]?
            var drawnStrips: Float?
            var anchorStrips: Float?
            /// The nearest its center has been to the eye in any frame since the last report, in meters.
            var nearest: Float
            var opacity: Float
            /// Whether a pinch on its content lands on something in front of it.
            var isCovered: Bool
            /// How large it is drawn, as a share of its real size, and that size in points.
            var scale: Float
            var size: [Float]
        }

        struct Flag: Codable {
            var name: String
            var position: [Float]
            /// How far from the eye its center is, and the nearest thing to pinch on the same line
            /// besides the flags, in meters.
            var distance: Float
            var nextDistance: Float?
            /// The edge of the Safe Area it stands on, while it is in the layout.
            var edge: String?
            /// Where it is drawn, as azimuth and elevation in degrees in the head it rides on.
            var angles: [Float]?
        }

        struct Guide: Codable {
            var edge: String
            /// Its ends, in the space and as azimuth and elevation in degrees in the indicators' head.
            var ends: [[Float]]
            var angles: [[Float]]
        }

        var eye: [Float]
        var headForward: [Float]
        var isGathering: Bool
        /// What the app asks of the system.
        var areHandsHidden: Bool
        var isTurntableGrabbed: Bool
        var isFocusing: Bool
        var indicatorPhase: Carry.Phase?
        var windows: [Window]
        var flags: [Flag]
        /// What the pinch landed on, while it lasts.
        var pinched: String?
        var pinchedIsActive: Bool?
        var aimed: String?
        var pinchDown: Bool
        /// How far the injected hand has actually moved from the grip where it landed.
        var pinchTravel: [Float]?
        /// The farthest the spot the pinch took was drawn from the hand in any frame since the last
        /// report, in meters.
        var offHand: Float
        /// The Safe Area as laid out and as saved, in degrees: top, bottom, left and right.
        var safeArea: [Float]
        var savedSafeArea: [Float]
        /// The edge an indicator is dragging, and the line drawn along it.
        var edgeDrag: String?
        var guide: Guide?
        /// The middle of the bottom edge of the agent bar's field, then its elevation in degrees, from level
        /// and from straight ahead of the head the indicators are drawn on.
        var barBottom: [Float]?
    }

    enum PinchEvent {
        /// Where the pinch began and is now, in the space.
        case moved(entity: Entity, role: SpatialDragTargetComponent.Role, start: SIMD3<Float>, current: SIMD3<Float>)
        case ended(entity: Entity, start: SIMD3<Float>, current: SIMD3<Float>, tracksMotion: Bool)
        case cancelled
    }

    private static let address = ProcessInfo.processInfo.environment["TUNER_UITEST_GATHER_DRAG"]
    static var isOn: Bool { address != nil }
    nonisolated static let layoutSuite = ProcessInfo.processInfo.environment["TUNER_UITEST_WINDOW_MOMENTUM_STORE"]
    /// How fast the pinching hand moves, in meters a second.
    private static let handSpeed: Float = 0.4

    private var hands = Hands()
    private var untilReport: Float = 0
    private var isPinching = false
    private var aimed: String?
    /// What the pinch landed on, where in the space, and which spot of it that was.
    private var landed: (entity: Entity, role: SpatialDragTargetComponent.Role, point: SIMD3<Float>, spot: SIMD3<Float>)?
    private var offHand: Float = 0
    private var moved: SIMD3<Float> = .zero
    private struct IndicatorPinch {
        let agentID: String
        let model: PeripheralIndicatorModel
        let id: UUID
        let start: SIMD3<Float>
        var source: IndicatorPinchEvent.Source
    }

    private var lastIndicatorPulse: Carry?
    private var previousRelease: (pinch: IndicatorPinch, location: SIMD3<Float>)?
    private var indicatorPhase: Carry.Phase?
    private var indicatorPinch: IndicatorPinch?
    private var nearest: [String: Float] = [:]

    /// Holds the hands as the test has them, low in front of the head, each to its own side.
    func holdHands(tracking: SpatialTrackingCoordinator) {
        guard Self.isOn else { return }
        let head = HeadSpace.leveled(tracking.headTransform)
        func sample(_ hand: Hands.Hand, _ side: Float) -> HandJointSample? {
            func world(_ ahead: Float) -> SIMD3<Float> {
                let point = head * SIMD4(0.16 * side, -0.2, -0.45 - ahead, 1)
                return SIMD3(point.x, point.y, point.z)
            }
            let palm = world(0), knuckle = world(0.05), tip = hand == .fist ? palm : world(0.14)
            return hand == .none ? nil : HandJointSample(
                wrist: world(-0.05), palmCenter: palm,
                indexKnuckle: knuckle, indexTip: tip, middleKnuckle: knuckle, middleTip: tip,
                ringKnuckle: knuckle, ringTip: tip, littleKnuckle: knuckle, littleTip: tip
            )
        }
        var left = hands.left, right = hands.right
        if indicatorPinch != nil, let carry = hands.carry, carry.phase == .held, let next = carry.handAfterBegin {
            switch carry.trackedSide ?? carry.hand {
            case "left": left = next
            case "right": right = next
            default: break
            }
        }
        tracking.setUITestHands(left: sample(left, -1), right: sample(right, 1))
    }

    /// What the pinch does this frame.
    func pinch(deltaTime: Float, head: simd_float4x4, windows: [String: Entity]) -> PinchEvent? {
        guard let pinch = hands.pinch else {
            isPinching = false
            aimed = nil
            return end(cancelled: false)
        }
        if !isPinching {
            isPinching = true
            moved = .zero
            if let window = windows[pinch.window] {
                let aim = window.convert(position: SIMD3(pinch.at[0], pinch.at[1], 0), to: nil)
                let hit = Self.targets(from: Self.eye(head), through: aim, in: window.scene).first
                aimed = hit?.entity.name
                if let hit, let role = hit.entity.components[SpatialDragTargetComponent.self]?.role, role != .spotlightHUD {
                    landed = (hit.entity, role, hit.position, hit.entity.convert(position: hit.position, from: nil))
                }
            }
        }
        guard let landed else { return nil }
        if pinch.cancelled == true { return end(cancelled: true) }
        if !landed.entity.isActive {
            return pinch.releaseAfterTargetDisappears == true ? nil : end(cancelled: true)
        }
        let left = SIMD3(pinch.moved[0], pinch.moved[1], pinch.moved[2]) - moved
        if left == .zero, let ending = pinch.end {
            return end(cancelled: ending == .cancel, tracksMotion: true)
        }
        let step = Self.handSpeed * deltaTime
        moved += simd_length(left) > step ? simd_normalize(left) * step : left
        return .moved(entity: landed.entity, role: landed.role, start: landed.point, current: landed.point + moved)
    }

    /// What the pinch on an indicator does this frame, as its own gesture tells it: where the hand is
    /// on the indicator, wherever that is now.
    func indicatorPinchEvents(
        on indicators: [String: (entity: Entity, model: PeripheralIndicatorModel)]
    ) -> [(agentID: String, indicator: PeripheralIndicatorModel, event: IndicatorPinchEvent)] {
        var events: [(String, PeripheralIndicatorModel, IndicatorPinchEvent)] = []
        if hands.carry?.phase != .tapped && hands.carry?.phase != .aborted { lastIndicatorPulse = nil }
        if hands.carry == nil { indicatorPhase = nil }
        let target = hands.carry.flatMap { indicators[$0.indicator] }
        if let pinch = indicatorPinch, target?.model !== pinch.model {
            events.append((pinch.agentID, pinch.model, IndicatorPinchEvent(id: pinch.id, source: pinch.source, phase: .cancelled)))
            indicatorPinch = nil
        }
        guard let carry = hands.carry, let target else { return events }
        let began = indicatorPinch == nil
        guard !began || carry.phase == .held || carry.phase == .tapped || carry.phase == .aborted else { return events }
        let source = carry.hand.map { IndicatorPinchEvent.Source.hand(HandSide(rawValue: $0)) } ?? .other
        var pinch = indicatorPinch ?? IndicatorPinch(
            agentID: carry.indicator, model: target.model, id: UUID(),
            start: target.entity.position(relativeTo: nil), source: source
        )
        if case .hand(nil) = pinch.source, case .hand(let side?) = source { pinch.source = .hand(side) }
        let moved = (began ? nil : carry.movedAfterBegin) ?? carry.moved
        let hand = target.entity.convert(position: pinch.start + SIMD3(moved[0], moved[1], moved[2]), from: nil)
        let location = SIMD3(hand.x, -hand.y, hand.z) * IndicatorCarryMath.pointsPerMeter
        let size = target.model.viewSize
        if carry.phase == .tapped || carry.phase == .aborted {
            guard lastIndicatorPulse != carry else { return events }
            lastIndicatorPulse = carry
            if began {
                events.append((pinch.agentID, pinch.model, IndicatorPinchEvent(
                    id: pinch.id, source: pinch.source, phase: .began(location: location, flagSize: size)
                )))
            }
        }
        let phase: IndicatorPinchEvent.Phase = switch carry.phase {
        case .held where began: .began(location: location, flagSize: size)
        case .held: .changed(location: location, flagSize: size)
        case .opened, .tapped: .ended(location: location)
        case .cancelled, .aborted: .cancelled
        }
        indicatorPinch = carry.phase == .held ? pinch : nil
        indicatorPhase = carry.phase
        events.append((pinch.agentID, pinch.model, IndicatorPinchEvent(id: pinch.id, source: pinch.source, phase: phase)))
        if carry.phase == .aborted {
            previousRelease = (pinch, location)
            events.append((pinch.agentID, pinch.model, IndicatorPinchEvent(
                id: pinch.id, source: pinch.source, phase: .ended(location: location)
            )))
        }
        if began, carry.replayPreviousRelease == true, let previousRelease {
            let old = previousRelease.pinch
            events.append((old.agentID, old.model, IndicatorPinchEvent(
                id: old.id, source: old.source, phase: .ended(location: previousRelease.location)
            )))
        }
        return events
    }

    private func end(cancelled: Bool, tracksMotion: Bool = false) -> PinchEvent? {
        guard let landed else { return nil }
        self.landed = nil
        return cancelled ? .cancelled : .ended(entity: landed.entity, start: landed.point, current: landed.point + moved, tracksMotion: tracksMotion)
    }

    func report(
        deltaTime: Float, head: simd_float4x4, isGathering: Bool, areHandsHidden: Bool,
        turntable: SpatialTurntableController, windows: [String: Entity], indicators: [String: Entity],
        safeArea: ViewSafeArea = ViewSafeArea(), edgeDrag: ViewSafeArea.Edge? = nil, guide: SafeAreaGuideEntity? = nil,
        barBottom: [Float]? = nil
    ) {
        guard let address = Self.address else { return }
        if let landed {
            offHand = max(offHand, simd_distance(landed.entity.convert(position: landed.spot, to: nil), landed.point + moved))
        }
        for (key, entity) in windows {
            nearest[key] = min(nearest[key] ?? .infinity, simd_distance(Self.eye(head), entity.position(relativeTo: nil)))
        }
        untilReport -= deltaTime
        guard untilReport <= 0 else { return }
        untilReport = 0.2
        func array(_ point: SIMD3<Float>) -> [Float] { [point.x, point.y, point.z] }
        let eye = Self.eye(head)
        var drawnQuads: [String: WindowQuad] = [:], anchorQuads: [String: WindowQuad] = [:]
        if Self.layoutSuite != nil {
            for window in turntable.windows {
                guard let entity = windows[window.agentID] else { continue }
                let scale = CGFloat(entity.scale.x)
                let size = CGSize(width: window.size.width * scale, height: window.size.height * scale)
                drawnQuads[window.agentID] = WindowQuad(
                    position: entity.position(relativeTo: nil), orientation: entity.orientation(relativeTo: nil), size: size
                )
                anchorQuads[window.agentID] = WindowQuad(
                    position: turntable.worldPosition(for: window), orientation: SpatialTurntableController.orientation(of: window),
                    size: size
                )
            }
        }
        func strips(of key: String, in quads: [String: WindowQuad]) -> Float? {
            guard let panel = quads[key] else { return nil }
            let occluders = quads.filter { $0.key != key }.map(\.value)
            return WindowOcclusion.visibleArea(of: panel, past: occluders, from: eye)
                / WindowOcclusion.peekArea(of: panel, from: eye)
        }
        func degrees(_ area: ViewSafeArea) -> [Float] {
            ViewSafeArea.Edge.allCases.map { area[$0] * 180 / .pi }
        }
        let layout = turntable.indicators
        let guideReport = guide?.drawn.flatMap { drawn in
            guide?.worldEnds().map { ends in
                Report.Guide(
                    edge: drawn.edge.rawValue, ends: [array(ends.0), array(ends.1)],
                    angles: [drawn.ends.0, drawn.ends.1].map { [$0.x * 180 / .pi, $0.y * 180 / .pi] }
                )
            }
        }
        let report = Report(
            eye: array(eye), headForward: array(-SIMD3(head.columns.2.x, head.columns.2.y, head.columns.2.z)),
            isGathering: isGathering, areHandsHidden: areHandsHidden,
            isTurntableGrabbed: turntable.isTurntableGrabbed, isFocusing: turntable.isAnimatingFocus,
            indicatorPhase: indicatorPhase,
            windows: turntable.windows.compactMap { window in
                guard let entity = windows[window.agentID] else { return nil }
                let position = entity.position(relativeTo: nil)
                return Report.Window(
                    key: window.agentID, position: array(position),
                    restingPosition: array(window.restingWindow.localPosition), isDragged: window.activity == .dragging,
                    isCoasting: turntable.windowCoasts[window.agentID] != nil, isCarried: window.activity.carry != nil,
                    anchor: array(turntable.worldPosition(for: window)),
                    saved: turntable.savedCustomPlacements[window.agentID].map { array(turntable.turntableOrigin + $0) },
                    drawnStrips: strips(of: window.agentID, in: drawnQuads),
                    anchorStrips: strips(of: window.agentID, in: anchorQuads),
                    nearest: nearest[window.agentID] ?? .infinity,
                    opacity: entity.components[OpacityComponent.self]?.opacity ?? 1,
                    isCovered: !Self.targets(from: eye, through: position, in: entity.scene).isEmpty,
                    scale: entity.scale.x, size: [Float(window.size.width), Float(window.size.height)]
                )
            },
            flags: indicators.map { name, entity in
                let position = entity.position(relativeTo: nil)
                return Report.Flag(
                    name: name, position: array(position), distance: simd_distance(eye, position),
                    nextDistance: Self.targets(from: eye, through: position, in: entity.scene).first?.distance,
                    edge: layout.targets[name].map { PeripheralIndicatorLayout.edge(of: $0, safeArea: safeArea).rawValue },
                    angles: layout.items[name].map { [$0.drawnAngles.x * 180 / .pi, $0.drawnAngles.y * 180 / .pi] }
                )
            },
            pinched: landed?.entity.name, pinchedIsActive: landed?.entity.isActive, aimed: aimed,
            pinchDown: isPinching, pinchTravel: landed.map { _ in array(moved) }, offHand: offHand,
            safeArea: degrees(safeArea), savedSafeArea: degrees(ViewSafeArea()),
            edgeDrag: edgeDrag?.rawValue, guide: guideReport, barBottom: barBottom
        )
        nearest = [:]
        offHand = 0
        guard let state = try? JSONEncoder().encode(report), var components = URLComponents(string: address) else { return }
        components.queryItems = [URLQueryItem(name: "state", value: String(decoding: state, as: UTF8.self))]
        guard let url = components.url else { return }
        Task {
            guard let (answer, _) = try? await URLSession.shared.data(from: url),
                  let hands = try? JSONDecoder().decode(Hands.self, from: answer) else { return }
            self.hands = hands
        }
    }

    private static func eye(_ head: simd_float4x4) -> SIMD3<Float> {
        SIMD3(head.columns.3.x, head.columns.3.y, head.columns.3.z)
    }

    /// What can be pinched along the line from `eye` through `point`, nearest first.
    private static func targets(from eye: SIMD3<Float>, through point: SIMD3<Float>, in scene: RealityKit.Scene?) -> [CollisionCastHit] {
        (scene?.raycast(from: eye, to: eye + simd_normalize(point - eye) * 5, query: .all) ?? [])
            .filter { $0.entity.components.has(InputTargetComponent.self) }
            .sorted { $0.distance < $1.distance }
    }
}
#endif
