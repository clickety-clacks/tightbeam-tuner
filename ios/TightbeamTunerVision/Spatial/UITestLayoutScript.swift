#if DEBUG
import Foundation
import simd

/// Tells a UI test what is open in the Immersive Space, which the simulator does not expose to UI
/// tests. Launched with `TUNER_UITEST_WINDOW_REPORT` set to an address, the space requests that
/// address once a second with every open window's center and size, by window key, except while
/// `UITestLayoutScript` moves them.
struct UITestWindowReport {
    static let address = ProcessInfo.processInfo.environment["TUNER_UITEST_WINDOW_REPORT"].flatMap(URL.init(string:))
    private var untilNext: Float = 0

    mutating func step(deltaTime: Float, windows: () -> [String: [Double]]) {
        guard let address = Self.address else { return }
        untilNext -= deltaTime
        guard untilNext <= 0, let data = try? JSONEncoder().encode(windows()) else { return }
        untilNext = 1
        let report = address.appending(queryItems: [URLQueryItem(name: "windows", value: String(decoding: data, as: UTF8.self))])
        URLSession.shared.dataTask(with: report).resume()
    }
}

/// Stands in for the user's hands in a UI test of the Immersive Space's layout, since the
/// simulator tracks no hands and does not expose the space's panels to UI tests. Launched with
/// `TUNER_UITEST_LAYOUT_PAGE` set to a page's address, the space opens that page in a window, turns,
/// raises and flicks the turntable outward with two fists, then, with all the windows small enough to
/// see at once, drags the page over a neighbour and back. The fists go through the same gesture as
/// tracked ones.
struct UITestLayoutScript {
    static let page = ProcessInfo.processInfo.environment["TUNER_UITEST_LAYOUT_PAGE"].flatMap(URL.init(string:))

    /// What the hands do at a moment, in seconds since the windows were arranged.
    enum Act: Equatable {
        case nothing
        case open
        /// The opened window, dragged this share of the way from where it opened to right in front
        /// of its nearest neighbour.
        case drag(over: Float)
        case letGo
        case fists(left: SIMD3<Float>, right: SIMD3<Float>)
    }

    static func act(at time: Float) -> Act {
        func ramp(_ from: Float, _ to: Float) -> Float { PeripheralIndicatorLayout.smoothstep((time - from) / (to - from)) }
        switch time {
        case ..<4: return .nothing
        case ..<8: return .open
        case ..<13.5:
            let turn = 0.5 * ramp(8.5, 10)
            let spread = 0.2 * exp(1.2 * max(time - 13, 0))
            let line = SIMD3(cos(turn), 0, -sin(turn)) * spread
            let middle = SIMD3<Float>(0, -0.3 + 0.2 * ramp(11, 12), -0.4)
            return .fists(left: middle - line, right: middle + line)
        case ..<17: return .nothing
        case ..<23: return .drag(over: ramp(17, 18.5) - ramp(20.5, 22))
        case ..<25: return .letGo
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
    /// True until the hands are done.
    var isPlaying: Bool { Self.page != nil && time < 25 }
    private var opened: String?
    private var openedAt = SIMD3<Float>.zero
    private var neighbourAt = SIMD3<Float>.zero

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
        case .drag(let share):
            guard let opened else { return }
            if turntable.window(for: opened)?.activity == .resting {
                turntable.beginDrag(agentID: opened)
                openedAt = turntable.window(for: opened)?.localPosition ?? .zero
                neighbourAt = turntable.windows.filter { $0.agentID != opened }.map(\.localPosition)
                    .min { simd_distance($0, openedAt) < simd_distance($1, openedAt) } ?? openedAt
            }
            let eye = turntable.localEyePoint(from: head)
            let from = openedAt - eye, to = neighbourAt - eye
            let turn = simd_slerp(simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), simd_quatf(from: simd_normalize(from), to: simd_normalize(to)), share)
            // Nearer than the neighbour, the window hides all of it.
            let distance = simd_mix(simd_length(from), 0.6 * simd_length(to), share)
            let position = eye + turn.act(simd_normalize(from)) * distance
            turntable.moveWindow(agentID: opened, toLocalPosition: position, headTransform: head)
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
