import Foundation
import Observation
import simd
#if canImport(ARKit)
import ARKit
#endif

/// World-space snapshot of the key hand joints needed for deterministic fist detection
/// and two-hand turntable sweep tracking.
struct HandJointSample: Equatable, Sendable {
    let anchorRotation: SIMD4<Float>
    let wrist: SIMD3<Float>
    let palmCenter: SIMD3<Float>
    let indexKnuckle: SIMD3<Float>
    let indexTip: SIMD3<Float>
    let middleKnuckle: SIMD3<Float>
    let middleTip: SIMD3<Float>
    let ringKnuckle: SIMD3<Float>
    let ringTip: SIMD3<Float>
    let littleKnuckle: SIMD3<Float>
    let littleTip: SIMD3<Float>

    init(
        wrist: SIMD3<Float>,
        palmCenter: SIMD3<Float>,
        indexKnuckle: SIMD3<Float>,
        indexTip: SIMD3<Float>,
        middleKnuckle: SIMD3<Float>,
        middleTip: SIMD3<Float>,
        ringKnuckle: SIMD3<Float>,
        ringTip: SIMD3<Float>,
        littleKnuckle: SIMD3<Float>,
        littleTip: SIMD3<Float>,
        anchorRotation: SIMD4<Float> = SIMD4(0, 0, 0, 1)
    ) {
        self.anchorRotation = anchorRotation
        self.wrist = wrist
        self.palmCenter = palmCenter
        self.indexKnuckle = indexKnuckle
        self.indexTip = indexTip
        self.middleKnuckle = middleKnuckle
        self.middleTip = middleTip
        self.ringKnuckle = ringKnuckle
        self.ringTip = ringTip
        self.littleKnuckle = littleKnuckle
        self.littleTip = littleTip
    }

    #if os(visionOS) && canImport(ARKit)
    /// Extracts world-space joint positions from a tracked ARKit `HandAnchor`.
    static func from(handAnchor: HandAnchor) -> HandJointSample? {
        guard handAnchor.isTracked, let skeleton = handAnchor.handSkeleton else {
            return nil
        }

        let originFromAnchor = handAnchor.originFromAnchorTransform

        // A closed fist hides its own fingertips. ARKit still estimates where a hidden joint is, so
        // it is enough that the hand as a whole is tracked.
        func worldPosition(_ jointName: HandSkeleton.JointName) -> SIMD3<Float> {
            let worldMatrix = originFromAnchor * skeleton.joint(jointName).anchorFromJointTransform
            return SIMD3<Float>(
                worldMatrix.columns.3.x,
                worldMatrix.columns.3.y,
                worldMatrix.columns.3.z
            )
        }

        let wrist = worldPosition(.wrist)
        let middleKnuckle = worldPosition(.middleFingerKnuckle)
        return HandJointSample(
            wrist: wrist,
            palmCenter: wrist * 0.4 + middleKnuckle * 0.6,
            indexKnuckle: worldPosition(.indexFingerKnuckle),
            indexTip: worldPosition(.indexFingerTip),
            middleKnuckle: middleKnuckle,
            middleTip: worldPosition(.middleFingerTip),
            ringKnuckle: worldPosition(.ringFingerKnuckle),
            ringTip: worldPosition(.ringFingerTip),
            littleKnuckle: worldPosition(.littleFingerKnuckle),
            littleTip: worldPosition(.littleFingerTip),
            anchorRotation: simd_quatf(originFromAnchor).vector
        )
    }
    #endif
}

/// Pure, scale-invariant closed-fist detector operating on `HandJointSample` positions.
/// All four fingertips must be drawn in to the palm. That rejects open palms, half-curled resting
/// hands, and pinches, whose index fingertip stands off the palm to meet the thumb.
struct FistDetector: Sendable {
    /// Maximum allowed ratio of `distance(tip, palmCenter) / handScale` for a curled finger.
    let maxTipToPalmRatio: Float
    /// Maximum allowed ratio of `distance(tip, knuckle) / handScale` for a curled finger.
    let maxTipToKnuckleRatio: Float
    /// Extra hysteresis margin added when the hand was already classified as a closed fist.
    let releaseHysteresis: Float
    /// Minimum wrist-to-middle-knuckle distance (meters) to guard against degenerate samples.
    let minHandScale: Float

    init(
        maxTipToPalmRatio: Float = 0.62,
        maxTipToKnuckleRatio: Float = 0.72,
        releaseHysteresis: Float = 0.16,
        minHandScale: Float = 0.03
    ) {
        self.maxTipToPalmRatio = maxTipToPalmRatio
        self.maxTipToKnuckleRatio = maxTipToKnuckleRatio
        self.releaseHysteresis = releaseHysteresis
        self.minHandScale = minHandScale
    }

    /// Returns `true` when all four non-thumb fingers are curled close to the palm/knuckles.
    func isClosedFist(_ sample: HandJointSample, wasClosed: Bool = false) -> Bool {
        let handScale = simd_distance(sample.wrist, sample.middleKnuckle)
        guard handScale >= minHandScale else { return false }

        let hysteresis = wasClosed ? releaseHysteresis : 0
        let palmLimit = maxTipToPalmRatio + hysteresis
        let knuckleLimit = maxTipToKnuckleRatio + hysteresis

        let fingers: [(tip: SIMD3<Float>, knuckle: SIMD3<Float>)] = [
            (sample.indexTip, sample.indexKnuckle),
            (sample.middleTip, sample.middleKnuckle),
            (sample.ringTip, sample.ringKnuckle),
            (sample.littleTip, sample.littleKnuckle)
        ]

        for finger in fingers {
            let tipToPalmRatio = simd_distance(finger.tip, sample.palmCenter) / handScale
            let tipToKnuckleRatio = simd_distance(finger.tip, finger.knuckle) / handScale
            if tipToPalmRatio > palmLimit || tipToKnuckleRatio > knuckleLimit {
                return false
            }
        }

        return true
    }
}

/// Per-frame hand input to `TwoHandTurntableGesture`.
struct TwoHandInput: Equatable, Sendable {
    let leftHand: HandJointSample?
    let rightHand: HandJointSample?
    let isDraggingIndividualWindow: Bool
    /// When the hands were sampled, in seconds; used to measure how fast the fists were turning.
    let timestamp: TimeInterval

    init(
        leftHand: HandJointSample?,
        rightHand: HandJointSample?,
        isDraggingIndividualWindow: Bool = false,
        timestamp: TimeInterval = 0
    ) {
        self.leftHand = leftHand
        self.rightHand = rightHand
        self.isDraggingIndividualWindow = isDraggingIndividualWindow
        self.timestamp = timestamp
    }
}

/// Output produced by `TwoHandTurntableGesture` on each update, measured from the grab.
struct TurntableGestureUpdate: Equatable, Sendable {
    let isEngaged: Bool
    /// How far the pair of fists has turned about a vertical axis since the grab, in radians,
    /// positive counterclockwise seen from above (RealityKit's rotation about +Y). It keeps
    /// counting past half a turn.
    let rotation: Float
    /// The distance between the fists now, divided by the distance at the grab.
    let separationScale: Float
    /// How far up the turntable goes for the fists' own rise since the grab, in meters.
    let lift: Float
    /// On the frame the grab lets go: how fast the fists were turning just before, in radians per
    /// second about +Y. Zero otherwise.
    let releaseAngularVelocity: Float

    init(isEngaged: Bool, rotation: Float, separationScale: Float, lift: Float = 0, releaseAngularVelocity: Float = 0) {
        self.isEngaged = isEngaged
        self.rotation = rotation
        self.separationScale = separationScale
        self.lift = lift
        self.releaseAngularVelocity = releaseAngularVelocity
    }

    static let released = TurntableGestureUpdate(isEngaged: false, rotation: 0, separationScale: 1)
}

/// Two closed fists grip handles on opposite sides of a small turntable whose spindle is the
/// point between them. Turning the pair about that point turns the world turntable by the same
/// angle; moving them apart or together scales how far the windows are from the user; raising or
/// lowering both moves the windows up or down with them, by `liftPerHandMeter` as much.
/// Pure and deterministic: engages only when both hands are closed fists and no single window is
/// being dragged, and lets go when either hand opens or tracking drops.
struct TwoHandTurntableGesture: Sendable {
    let detector: FistDetector

    /// Below this horizontal distance between the fists (one almost above the other) the line
    /// between them has no usable direction, so the turn holds until they spread again.
    static let minimumHorizontalSeparation: Float = 0.05
    /// How far the turntable goes up or down for each meter both fists do.
    static let liftPerHandMeter: Float = 16.0 / 9
    /// How far back the turning speed at release is measured, as a scroll view measures a flick.
    static let velocityWindow: TimeInterval = 0.1

    private(set) var isEngaged: Bool = false
    private var previousLineYaw: Float?
    private var rotation: Float = 0
    private var separationAtGrab: Float = 0
    private var heightAtGrab: Float = 0
    /// The turn over the last `velocityWindow`, oldest first.
    private var recentTurn: [(time: TimeInterval, rotation: Float)] = []

    init(detector: FistDetector = FistDetector()) {
        self.detector = detector
    }

    /// Lets go of the turntable and forgets the grab.
    mutating func reset() {
        isEngaged = false
        previousLineYaw = nil
        rotation = 0
        separationAtGrab = 0
        heightAtGrab = 0
        recentTurn = []
    }

    /// How fast the fists have been turning over the last `velocityWindow`, in radians per second.
    var angularVelocity: Float {
        guard let first = recentTurn.first, let last = recentTurn.last, last.time > first.time else { return 0 }
        return (last.rotation - first.rotation) / Float(last.time - first.time)
    }

    /// Evaluates one frame of hand tracking and returns the turn and spread since the grab.
    mutating func update(_ input: TwoHandInput) -> TurntableGestureUpdate {
        guard
            !input.isDraggingIndividualWindow,
            let left = input.leftHand,
            let right = input.rightHand,
            detector.isClosedFist(left, wasClosed: isEngaged),
            detector.isClosedFist(right, wasClosed: isEngaged)
        else {
            let velocity = isEngaged ? angularVelocity : 0
            reset()
            return TurntableGestureUpdate(
                isEngaged: false, rotation: 0, separationScale: 1, releaseAngularVelocity: velocity
            )
        }

        let line = right.palmCenter - left.palmCenter
        let separation = simd_length(line)
        let lineYaw = Self.horizontalYaw(of: line)
        let height = (left.palmCenter.y + right.palmCenter.y) / 2

        if !isEngaged {
            isEngaged = true
            previousLineYaw = lineYaw
            rotation = 0
            separationAtGrab = separation
            heightAtGrab = height
            recentTurn = [(input.timestamp, 0)]
            return TurntableGestureUpdate(isEngaged: true, rotation: 0, separationScale: 1)
        }

        if let lineYaw {
            if let previousLineYaw {
                rotation += SpatialTurntableController.shortestAngleDelta(from: previousLineYaw, to: lineYaw)
            }
            previousLineYaw = lineYaw
        }

        recentTurn.append((input.timestamp, rotation))
        // Keep the newest sample at or before the window's start, so the window is always spanned.
        while recentTurn.count > 2, recentTurn[1].time <= input.timestamp - Self.velocityWindow {
            recentTurn.removeFirst()
        }

        let scale = separationAtGrab > 0 ? separation / separationAtGrab : 1
        let lift = (height - heightAtGrab) * Self.liftPerHandMeter
        return TurntableGestureUpdate(isEngaged: true, rotation: rotation, separationScale: scale, lift: lift)
    }

    /// Direction of the line from the left fist to the right one, as an angle about +Y; `nil`
    /// when the fists are nearly one above the other.
    static func horizontalYaw(of line: SIMD3<Float>) -> Float? {
        guard hypot(line.x, line.z) >= minimumHorizontalSeparation else { return nil }
        // R_y(a) carries +X to (cos a, 0, -sin a).
        return atan2(-line.z, line.x)
    }
}

/// What the two-fist grab is doing, reported once per frame while it lasts.
enum TwoHandGrabEvent: Equatable, Sendable {
    case began
    case changed(rotation: Float, separationScale: Float, lift: Float)
    /// The grab let go while the fists turned at `releaseAngularVelocity` radians per second.
    case ended(releaseAngularVelocity: Float)
}

/// Coordinates ARKit `WorldTrackingProvider` (head pose) and `HandTrackingProvider` (two-hand fist
/// turntable grab) on Apple Vision Pro hardware while gracefully degrading on Simulator.
@MainActor
@Observable
final class SpatialTrackingCoordinator {
    /// Latest world-space head transform. Changes every frame, so it does not redraw views.
    @ObservationIgnored private(set) var headTransform: simd_float4x4 = matrix_identity_float4x4
    /// Whether ARKit has reported where the head is yet.
    @ObservationIgnored private(set) var hasHeadPose = false
    @ObservationIgnored private(set) var isHeadTracked = false
    /// True when the fist gesture cannot work: hand tracking is missing, or the user declined it.
    /// Stays false while the permission prompt is up.
    private(set) var isHandTrackingUnavailable: Bool
    /// Whether the two-hand fist turntable grab is currently engaged.
    var isTwoHandFistEngaged: Bool = false
    /// Set by the workspace while dragging an individual window to inhibit turntable grabs.
    var isDraggingIndividualWindow: Bool = false
    /// Invoked as the two-fist grab begins, moves, and ends.
    var onTwoHandGrab: ((TwoHandGrabEvent) -> Void)?

    #if DEBUG
    @ObservationIgnored var uiTestHeadTurn = UITestHeadTurn()
    @ObservationIgnored var uiTestSceneTracking: Bool?
    #endif

    private var gestureMachine = TwoHandTurntableGesture()
    private(set) var latestLeftHand: HandJointSample?
    private(set) var latestRightHand: HandJointSample?

    #if os(visionOS) && canImport(ARKit)
    /// Head and hands run in separate sessions: the head pose needs no permission, and must not
    /// wait for, or fail with, the hand-tracking permission.
    private var headSession: ARKitSession?
    private var handSession: ARKitSession?
    private var worldTracking: WorldTrackingProvider?
    private var handTracking: HandTrackingProvider?
    private var headSessionTask: Task<Void, Never>?
    private var handSessionTask: Task<Void, Never>?
    private var handUpdatesTask: Task<Void, Never>?
    #endif

    init() {
        #if os(visionOS) && canImport(ARKit)
        self.isHandTrackingUnavailable = !HandTrackingProvider.isSupported
        #else
        self.isHandTrackingUnavailable = true
        #endif
    }

    /// Starts ARKit world and hand tracking providers supported by the current runtime.
    func start() {
        #if os(visionOS) && canImport(ARKit)
        stop()

        if WorldTrackingProvider.isSupported {
            let session = ARKitSession()
            let world = WorldTrackingProvider()
            headSession = session
            worldTracking = world
            headSessionTask = Task { try? await session.run([world]) }
        }

        guard HandTrackingProvider.isSupported else { return }
        let session = ARKitSession()
        let hand = HandTrackingProvider()
        handSession = session
        handTracking = hand
        handSessionTask = Task { [weak self] in
            let authorization = await session.requestAuthorization(for: [.handTracking])
            guard !Task.isCancelled else { return }
            guard authorization[.handTracking] == .allowed, (try? await session.run([hand])) != nil else {
                self?.isHandTrackingUnavailable = true
                return
            }
            self?.isHandTrackingUnavailable = false
            // The permission can also be withdrawn in Settings while the space is open.
            for await event in session.events {
                if case .authorizationChanged(.handTracking, let status) = event, let self {
                    isHandTrackingUnavailable = status != .allowed
                    if isHandTrackingUnavailable {
                        latestLeftHand = nil
                        latestRightHand = nil
                    }
                }
            }
        }

        if let handTracking = self.handTracking {
            handUpdatesTask = Task { [weak self] in
                for await update in handTracking.anchorUpdates {
                    let anchor = update.anchor
                    let sample = update.event == .removed ? nil : HandJointSample.from(handAnchor: anchor)
                    let chirality = anchor.chirality
                    await MainActor.run {
                        guard let self, !Task.isCancelled, !self.isHandTrackingUnavailable else { return }
                        switch chirality {
                        case .left:
                            self.latestLeftHand = sample
                        case .right:
                            self.latestRightHand = sample
                        @unknown default:
                            break
                        }
                    }
                }
            }
        }
        #endif
    }

    /// Stops active ARKit tracking tasks and resets gesture engagement.
    func stop() {
        #if os(visionOS) && canImport(ARKit)
        handUpdatesTask?.cancel()
        handUpdatesTask = nil
        headSessionTask?.cancel()
        headSessionTask = nil
        handSessionTask?.cancel()
        handSessionTask = nil
        headSession?.stop()
        headSession = nil
        handSession?.stop()
        handSession = nil
        worldTracking = nil
        handTracking = nil
        #endif

        latestLeftHand = nil
        latestRightHand = nil
        if isTwoHandFistEngaged {
            isTwoHandFistEngaged = false
            onTwoHandGrab?(.ended(releaseAngularVelocity: 0))
        }
        hasHeadPose = false
        isHeadTracked = false
        gestureMachine.reset()
    }

    #if DEBUG
    /// Hands from `UITestLayoutScript`, where none are tracked.
    func setUITestHands(left: HandJointSample?, right: HandJointSample?) {
        latestLeftHand = left
        latestRightHand = right
    }
    #endif

    var sceneHands: (left: HandJointSample?, right: HandJointSample?) {
        #if DEBUG
        if let uiTestSceneTracking {
            return uiTestSceneTracking ? (UITestLayoutScript.fist(at: SIMD3(-0.2, 1, -0.5)), nil) : (nil, nil)
        }
        #endif
        #if os(visionOS) && canImport(ARKit)
        guard !isHandTrackingUnavailable, handTracking?.state == .running else { return (nil, nil) }
        return (latestLeftHand, latestRightHand)
        #else
        return (nil, nil)
        #endif
    }

    /// Polls the current head pose and steps the two-hand fist gesture.
    func pollFrame(atTimestamp timestamp: TimeInterval) {
        isHeadTracked = false
        #if os(visionOS) && canImport(ARKit)
        #if DEBUG
        let pollHead = uiTestSceneTracking != false
        #else
        let pollHead = true
        #endif
        if pollHead, let worldTracking,
           worldTracking.state == .running,
           let deviceAnchor = worldTracking.queryDeviceAnchor(atTimestamp: timestamp),
           deviceAnchor.isTracked {
            // Without a fresh pose, the last good one stays.
            headTransform = deviceAnchor.originFromAnchorTransform
            #if DEBUG
            headTransform = uiTestHeadTurn.turned(headTransform)
            #endif
            hasHeadPose = true
            isHeadTracked = true
        }
        #endif

        let update = gestureMachine.update(
            TwoHandInput(
                leftHand: latestLeftHand,
                rightHand: latestRightHand,
                isDraggingIndividualWindow: isDraggingIndividualWindow,
                timestamp: timestamp
            )
        )

        let wasEngaged = isTwoHandFistEngaged
        if wasEngaged != update.isEngaged {
            isTwoHandFistEngaged = update.isEngaged
        }
        switch (wasEngaged, update.isEngaged) {
        case (false, true):
            onTwoHandGrab?(.began)
        case (true, true):
            onTwoHandGrab?(.changed(rotation: update.rotation, separationScale: update.separationScale, lift: update.lift))
        case (true, false):
            onTwoHandGrab?(.ended(releaseAngularVelocity: update.releaseAngularVelocity))
        case (false, false):
            break
        }
    }
}
