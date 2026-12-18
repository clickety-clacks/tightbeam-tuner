#if DEBUG
import Foundation
import simd

/// Stands in for the user's hands in a UI test of the Immersive Space's layout, since the
/// simulator tracks no hands and does not expose the space's panels to UI tests. Launched with
/// `TUNER_UITEST_LAYOUT_PAGE` set to a page's address, the space opens that page in a window,
/// drags the window over a neighbour and back, then turns, raises and flicks the turntable
/// outward with two fists. The fists go through the same gesture as tracked ones.
struct UITestLayoutScript {
    static let page = ProcessInfo.processInfo.environment["TUNER_UITEST_LAYOUT_PAGE"].flatMap(URL.init(string:))

    /// What the hands do at a moment, in seconds since the windows were arranged.
    enum Act: Equatable {
        case nothing
        case open
        /// The opened window, dragged `turn` radians to the right around the user from where it
        /// opened and brought nearer by `near` (`1` is as far as it opened).
        case drag(turn: Float, near: Float)
        case letGo
        case fists(left: SIMD3<Float>, right: SIMD3<Float>)
    }

    static func act(at time: Float) -> Act {
        func ramp(_ from: Float, _ to: Float) -> Float { PeripheralIndicatorLayout.smoothstep((time - from) / (to - from)) }
        switch time {
        case ..<4: return .nothing
        case ..<8: return .open
        case ..<14:
            let out = ramp(8, 9.5) - ramp(11.5, 13)
            return .drag(turn: -0.6 * out, near: 1 - 0.35 * out)
        case ..<16: return .letGo
        case ..<21.5:
            let turn = 0.5 * ramp(16.5, 18)
            let spread = 0.2 * exp(1.2 * max(time - 21, 0))
            let line = SIMD3(cos(turn), 0, -sin(turn)) * spread
            let middle = SIMD3<Float>(0, -0.3 + 0.2 * ramp(19, 20), -0.4)
            return .fists(left: middle - line, right: middle + line)
        default: return .nothing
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

    private var time: Float = 0
    private var opened: String?
    private var openedAt = SIMD3<Float>.zero

    /// Advances the script a frame, before the frame's tracking is read.
    @MainActor
    mutating func step(deltaTime: Float, model: VisionAppModel, turntable: SpatialTurntableController, tracking: SpatialTrackingCoordinator) {
        guard let page = Self.page else { return }
        time += deltaTime
        let head = tracking.headTransform
        switch Self.act(at: time) {
        case .nothing:
            tracking.setUITestHands(left: nil, right: nil)
        case .open:
            if opened == nil { opened = model.openBrowser(page).windowKey }
        case .drag(let turn, let near):
            guard let opened else { return }
            if turntable.window(for: opened)?.activity == .resting {
                turntable.beginDrag(agentID: opened)
                openedAt = turntable.window(for: opened)?.localPosition ?? .zero
            }
            let eye = turntable.localEyePoint(from: head)
            let around = simd_quatf(angle: -turn, axis: SIMD3(0, 1, 0)).act(openedAt - eye)
            turntable.moveWindow(agentID: opened, toLocalPosition: eye + around * near, headTransform: head)
        case .letGo:
            turntable.endHandMoves()
        case .fists(let left, let right):
            func world(_ point: SIMD3<Float>) -> SIMD3<Float> {
                let placed = HeadSpace.leveled(head) * SIMD4(point, 1)
                return SIMD3(placed.x, placed.y, placed.z)
            }
            tracking.setUITestHands(left: Self.fist(at: world(left)), right: Self.fist(at: world(right)))
        }
    }
}
#endif
