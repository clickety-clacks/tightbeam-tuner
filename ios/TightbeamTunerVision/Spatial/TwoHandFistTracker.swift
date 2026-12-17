import Foundation
import Observation
import simd
#if canImport(ARKit)
import ARKit
#endif

/// World-space snapshot of the key hand joints needed for deterministic fist detection
/// and two-hand turntable sweep tracking.
struct HandJointSample: Equatable, Sendable {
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
        littleTip: SIMD3<Float>
    ) {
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
            littleTip: worldPosition(.littleFingerTip)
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

/// Per-frame hand and head input to `TwoHandTurntableGesture`.
struct TwoHandInput: Equatable, Sendable {
    let leftHand: HandJointSample?
    let rightHand: HandJointSample?
    let headPosition: SIMD3<Float>
    let isDraggingIndividualWindow: Bool

    init(
        leftHand: HandJointSample?,
        rightHand: HandJointSample?,
        headPosition: SIMD3<Float> = .zero,
        isDraggingIndividualWindow: Bool = false
    ) {
        self.leftHand = leftHand
        self.rightHand = rightHand
        self.headPosition = headPosition
        self.isDraggingIndividualWindow = isDraggingIndividualWindow
    }
}

/// Output produced by `TwoHandTurntableGesture` on each update.
struct TurntableGestureUpdate: Equatable, Sendable {
    let isEngaged: Bool
    /// Signed turntable yaw increment around +Y in radians.
    let yawDelta: Float
}

/// Pure, deterministic state machine for two-hand fist turntable rotation.
/// Engages only when both left and right hands are tracked as closed fists and no individual
/// window is being dragged; releases cleanly when either hand opens or tracking drops.
struct TwoHandTurntableGesture: Sendable {
    let detector: FistDetector
    /// Rotational sensitivity multiplier (~1.35x gives effortless full-circle spins).
    let gain: Float
    /// Exponential smoothing factor in `(0, 1]` applied to per-frame yaw deltas.
    let smoothingAlpha: Float
    /// Per-frame angular jump threshold (radians) guarding against single-frame tracking glitches.
    let maxFrameDeltaRadians: Float
    /// How far below the head both wrists may be to start a grab (meters). Hands resting in a lap
    /// are lower, and often loosely closed.
    let maxStartDropBelowHead: Float

    private(set) var isEngaged: Bool = false
    private var previousOrbitAngle: Float?
    private var previousBarAngle: Float?
    private var smoothedYawDelta: Float = 0

    init(
        detector: FistDetector = FistDetector(),
        gain: Float = 1.35,
        smoothingAlpha: Float = 0.42,
        maxFrameDeltaRadians: Float = 0.75,
        maxStartDropBelowHead: Float = 0.5
    ) {
        self.detector = detector
        self.gain = gain
        self.smoothingAlpha = min(max(smoothingAlpha, 0.05), 1.0)
        self.maxFrameDeltaRadians = maxFrameDeltaRadians
        self.maxStartDropBelowHead = maxStartDropBelowHead
    }

    /// Resets engagement state and clears stored angular history.
    mutating func reset() {
        isEngaged = false
        previousOrbitAngle = nil
        previousBarAngle = nil
        smoothedYawDelta = 0
    }

    /// Evaluates one frame of hand tracking input and returns whether the gesture is engaged
    /// along with the smoothed turntable yaw delta to apply.
    mutating func update(_ input: TwoHandInput) -> TurntableGestureUpdate {
        guard
            !input.isDraggingIndividualWindow,
            let left = input.leftHand,
            let right = input.rightHand
        else {
            reset()
            return TurntableGestureUpdate(isEngaged: false, yawDelta: 0)
        }

        let leftClosed = detector.isClosedFist(left, wasClosed: isEngaged)
        let rightClosed = detector.isClosedFist(right, wasClosed: isEngaged)

        let areRaised = min(left.wrist.y, right.wrist.y) >= input.headPosition.y - maxStartDropBelowHead

        guard leftClosed && rightClosed && (isEngaged || areRaised) else {
            reset()
            return TurntableGestureUpdate(isEngaged: false, yawDelta: 0)
        }

        let orbitAngle = Self.midpointOrbitAngle(
            leftWrist: left.wrist,
            rightWrist: right.wrist,
            headPosition: input.headPosition
        )
        let barAngle = Self.wristBarAngle(leftWrist: left.wrist, rightWrist: right.wrist)

        if !isEngaged {
            isEngaged = true
            previousOrbitAngle = orbitAngle
            previousBarAngle = barAngle
            smoothedYawDelta = 0
            return TurntableGestureUpdate(isEngaged: true, yawDelta: 0)
        }

        let orbitDelta = Self.optionalAngleDelta(from: previousOrbitAngle, to: orbitAngle)
        let barDelta = Self.optionalAngleDelta(from: previousBarAngle, to: barAngle)

        previousOrbitAngle = orbitAngle
        previousBarAngle = barAngle

        let combinedHandSweep: Float
        switch (orbitDelta, barDelta) {
        case let (.some(orbit), .some(bar)):
            combinedHandSweep = orbit * 0.65 + bar * 0.35
        case let (.some(orbit), .none):
            combinedHandSweep = orbit
        case let (.none, .some(bar)):
            combinedHandSweep = bar
        case (.none, .none):
            combinedHandSweep = 0
        }

        // Guard against single-frame tracking teleports.
        guard abs(combinedHandSweep) <= maxFrameDeltaRadians else {
            return TurntableGestureUpdate(isEngaged: true, yawDelta: 0)
        }

        // Negate hand sweep so pulling both fists to the right (+X) rotates windows to the right
        // (+X) under right-handed Y-up turntable rotation.
        let rawYawDelta = -combinedHandSweep * gain
        smoothedYawDelta = smoothedYawDelta + (rawYawDelta - smoothedYawDelta) * smoothingAlpha

        return TurntableGestureUpdate(isEngaged: true, yawDelta: smoothedYawDelta)
    }

    private static func midpointOrbitAngle(
        leftWrist: SIMD3<Float>,
        rightWrist: SIMD3<Float>,
        headPosition: SIMD3<Float>
    ) -> Float? {
        let midpoint = (leftWrist + rightWrist) * 0.5 - headPosition
        guard hypot(midpoint.x, midpoint.z) >= 0.08 else { return nil }
        return atan2(midpoint.x, -midpoint.z)
    }

    private static func wristBarAngle(
        leftWrist: SIMD3<Float>,
        rightWrist: SIMD3<Float>
    ) -> Float? {
        let bar = rightWrist - leftWrist
        guard hypot(bar.x, bar.z) >= 0.08 else { return nil }
        return atan2(bar.z, bar.x)
    }

    private static func optionalAngleDelta(from previous: Float?, to current: Float?) -> Float? {
        guard let previous, let current else { return nil }
        return SpatialTurntableController.shortestAngleDelta(from: previous, to: current)
    }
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
    /// True when the fist gesture cannot work: hand tracking is missing, or the user declined it.
    /// Stays false while the permission prompt is up.
    private(set) var isHandTrackingUnavailable: Bool
    /// Whether the two-hand fist turntable grab is currently engaged.
    var isTwoHandFistEngaged: Bool = false
    /// Set by the workspace while dragging an individual window to inhibit turntable grabs.
    var isDraggingIndividualWindow: Bool = false
    /// Invoked whenever two-hand fist rotation emits a non-zero turntable yaw delta.
    var onTurntableYawDelta: ((Float) -> Void)?

    private var gestureMachine = TwoHandTurntableGesture()
    private var latestLeftHand: HandJointSample?
    private var latestRightHand: HandJointSample?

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
                if case .authorizationChanged(.handTracking, let status) = event, status != .allowed {
                    self?.isHandTrackingUnavailable = true
                }
            }
        }

        if let handTracking = self.handTracking {
            handUpdatesTask = Task { [weak self] in
                for await update in handTracking.anchorUpdates {
                    let anchor = update.anchor
                    let sample = HandJointSample.from(handAnchor: anchor)
                    let chirality = anchor.chirality
                    await MainActor.run {
                        guard let self else { return }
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
        isTwoHandFistEngaged = false
        hasHeadPose = false
        gestureMachine.reset()
    }

    /// Polls the current head pose and steps the two-hand fist gesture state machine.
    func pollFrame(atTimestamp timestamp: TimeInterval) {
        #if os(visionOS) && canImport(ARKit)
        if let worldTracking,
           worldTracking.state == .running,
           let deviceAnchor = worldTracking.queryDeviceAnchor(atTimestamp: timestamp),
           deviceAnchor.isTracked {
            // Without a fresh pose, the last good one stays.
            headTransform = deviceAnchor.originFromAnchorTransform
            hasHeadPose = true
        }
        #endif

        let headPosition = SIMD3<Float>(
            headTransform.columns.3.x,
            headTransform.columns.3.y,
            headTransform.columns.3.z
        )

        let update = gestureMachine.update(
            TwoHandInput(
                leftHand: latestLeftHand,
                rightHand: latestRightHand,
                headPosition: headPosition,
                isDraggingIndividualWindow: isDraggingIndividualWindow
            )
        )

        if isTwoHandFistEngaged != update.isEngaged {
            isTwoHandFistEngaged = update.isEngaged
        }
        if update.isEngaged && abs(update.yawDelta) > 1e-5 {
            onTurntableYawDelta?(update.yawDelta)
        }
    }
}
