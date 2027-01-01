#if DEBUG
import Foundation
import RealityKit
import SwiftUI
import UIKit
import simd

/// Raises a hand, palm to the face, for a UI test of the arm list, since the simulator tracks no
/// hands, and tells the test how the rest of the Immersive Space is drawn meanwhile.
///
/// With `TUNER_UITEST_ARM_LIST` set to an address, the hands go through `steps` once the windows are
/// arranged, through the same gestures as tracked ones, and the app asks for the address ten times a
/// second with what it has drawn in the query's `state`. The hands are drawn, so a capture shows
/// where the list sits on them.
@MainActor
struct UITestArmList {
    private static let address = ProcessInfo.processInfo.environment["TUNER_UITEST_ARM_LIST"]
    private static let startingQuery = ProcessInfo.processInfo.environment["TUNER_UITEST_ARM_LIST_START_QUERY"]

    private enum Pose {
        case open
        /// Neither a fist nor open: on the way from one to the other.
        case halfOpen
        case curledMiddleFinger
        case fist
    }

    private struct Step {
        var name: String
        var duration: Float
        var left: Pose?
        var right: Pose?
    }

    private static let steps = [
        Step(name: "before", duration: 3),
        Step(name: "raised", duration: 5, right: .open),
        Step(name: "lowered", duration: 3, right: .curledMiddleFinger),
        Step(name: "raised briefly", duration: 0.4, right: .open),
        Step(name: "dismissed halfway in", duration: 3),
        Step(name: "raised again", duration: 3, right: .open),
        Step(name: "lowered briefly", duration: 0.35, right: .curledMiddleFinger),
        Step(name: "raised halfway out", duration: 3, right: .open),
        Step(name: "straight to a fist", duration: 4, left: .fist),
        Step(name: "opening", duration: 0.2, left: .halfOpen),
        Step(name: "straight to the list", duration: 4, left: .open),
        Step(name: "two fists", duration: 4, left: .fist, right: .fist),
        Step(name: "after", duration: 60),
    ]

    struct Report: Codable {
        /// Which of the steps this is, and for how long it has lasted, in seconds.
        var step: String
        var held: Float
        var isFirstFrameOfStep: Bool
        /// The faintest and the strongest window, the search field, the strongest flag or tab, and the list.
        var windows: [Float]
        var searchField: Float
        var searchInput: Float
        var grabBar: Float
        var grabBarHasCollider: Bool
        var isTurntableGrabbed: Bool
        var indicators: Float
        var list: Float
        var isListShown: Bool
        var isListEnabled: Bool
        var attachmentID: String?
        var isAttachmentActive: Bool
        var flyBackRemaining: Float?
        var targetPosition: SIMD3<Float>?
        var listPosition: SIMD3<Float>
        var listUp: SIMD3<Float>
        var isGathering: Bool
        var isRingDrawn: Bool
        var badges: Int
    }

    private var requested: Step?
    private var time: Float = 0
    private var untilReport: Float = 0
    private var reportedStep: String?
    private var reportedFadeSample = false
    private var targetPosition: SIMD3<Float>?
    private var bones: [ModelEntity] = []

    private var current: (step: Step, held: Float) {
        if let requested { return (requested, time) }
        var start: Float = 0
        for step in Self.steps {
            if time < start + step.duration { return (step, time - start) }
            start += step.duration
        }
        return (Self.steps[Self.steps.count - 1], time - start)
    }

    /// Stands in for raising or lowering an arm when a test asks.
    mutating func holdPalm(_ side: HandSide?) {
        requested = Step(name: "requested", duration: 0,
                         left: side == .left ? .open : nil, right: side == .right ? .open : nil)
    }

    /// Holds the hands where they are this frame, and draws them on `parent`, which is in the room.
    mutating func step(deltaTime: Float, tracking: SpatialTrackingCoordinator, on parent: Entity) {
        guard Self.address != nil || requested != nil else { return }
        if time > 0 || Self.startingQuery == nil ||
            (KeyboardHolder.currentField as? UITextField)?.text == Self.startingQuery {
            time += deltaTime
        }
        let (step, held) = current
        let head = HeadSpace.leveled(tracking.headTransform)
        func hand(_ side: HandSide, _ pose: Pose?) -> HandJointSample? {
            guard var hand = pose.map({ Self.hand(side, $0) }) else { return nil }
            if step.name == "lowered" || step.name == "lowered briefly" {
                // Dismiss by curling one finger, then move the same hand before its sample is lost.
                guard held < 0.5 else { return nil }
                let progress = min(held / 0.25, 1)
                let rotation = simd_quatf(angle: 0.6 * progress, axis: SIMD3(0, 0, 1))
                let pivot = hand.palmCenter
                hand = hand.mapped { pivot + rotation.act($0 - pivot) + SIMD3(-0.15, 0.08, 0) * progress }
            }
            return hand.mapped { point in
                let point = head * SIMD4(point, 1)
                return SIMD3(point.x, point.y, point.z)
            }
        }
        let left = hand(.left, step.left), right = hand(.right, step.right)
        tracking.setUITestHands(left: left, right: right)
        let target = right.flatMap { PalmPanelDetector.trackedPanelTransform(beside: $0, side: .right) }
            ?? left.flatMap { PalmPanelDetector.trackedPanelTransform(beside: $0, side: .left) }
        targetPosition = target.map { SIMD3($0.columns.3.x, $0.columns.3.y, $0.columns.3.z) }
        draw(left ?? right, on: parent)
    }

    /// A hand ahead of the head and to its own side, fingers up and the palm toward the face.
    private static func hand(_ side: HandSide, _ pose: Pose) -> HandJointSample {
        let out: Float = side == .right ? 1 : -1
        let knuckles = SIMD3<Float>(0.16 * out, -0.05, -0.45)
        func knuckle(_ across: Float, _ up: Float) -> SIMD3<Float> { knuckles + SIMD3(across * out, up, 0) }
        func tip(_ knuckle: SIMD3<Float>, _ length: Float) -> SIMD3<Float> {
            switch pose {
            case .open, .curledMiddleFinger: knuckle + SIMD3((knuckle.x - knuckles.x) * 0.3, length, 0)
            case .halfOpen: knuckle + SIMD3(0, length * 0.15, 0.065)
            case .fist: knuckle + SIMD3(0, -0.035, 0.03)
            }
        }
        let (index, middle) = (knuckle(0.025, 0), knuckle(0.005, 0.003))
        let (ring, little) = (knuckle(-0.015, 0), knuckle(-0.035, -0.008))
        let wrist = knuckles + SIMD3(0, -0.09, 0)
        return HandJointSample(
            wrist: wrist, palmCenter: wrist * 0.4 + middle * 0.6,
            indexKnuckle: index, indexTip: tip(index, 0.078),
            middleKnuckle: middle, middleTip: pose == .curledMiddleFinger ? wrist : tip(middle, 0.088),
            ringKnuckle: ring, ringTip: tip(ring, 0.08), littleKnuckle: little, littleTip: tip(little, 0.063)
        )
    }

    private mutating func draw(_ hand: HandJointSample?, on parent: Entity) {
        let lines = hand.map { hand in
            [
                (hand.indexKnuckle, hand.indexTip, 0.009), (hand.middleKnuckle, hand.middleTip, 0.009),
                (hand.ringKnuckle, hand.ringTip, 0.009), (hand.littleKnuckle, hand.littleTip, 0.008),
                (hand.wrist, hand.indexKnuckle, 0.014), (hand.wrist, hand.middleKnuckle, 0.014),
                (hand.wrist, hand.ringKnuckle, 0.014), (hand.wrist, hand.littleKnuckle, 0.014),
                (hand.wrist + (hand.wrist - hand.middleKnuckle) * 2.2, hand.wrist, 0.028),
            ] as [(SIMD3<Float>, SIMD3<Float>, Float)]
        } ?? []
        if bones.isEmpty {
            let skin = SimpleMaterial(color: UIColor(red: 0.72, green: 0.52, blue: 0.42, alpha: 1), roughness: 0.9, isMetallic: false)
            bones = lines.map { _ in ModelEntity(mesh: .generateCylinder(height: 1, radius: 1), materials: [skin]) }
            bones.forEach { parent.addChild($0) }
        }
        for (index, bone) in bones.enumerated() {
            bone.isEnabled = index < lines.count
            guard bone.isEnabled else { continue }
            let (from, to, radius) = lines[index]
            bone.position = (from + to) / 2
            bone.orientation = simd_quatf(from: SIMD3(0, 1, 0), to: simd_normalize(to - from))
            bone.scale = SIMD3(radius, simd_distance(from, to), radius)
        }
    }

    mutating func report(
        deltaTime: Float, windows: [Entity], searchField: Entity, indicators: [Entity], list: Entity, attachment: Entity,
        isListShown: Bool, fadeRemaining: Float?, inputOpacity: Float, grabBar: Entity?, isTurntableGrabbed: Bool,
        isGathering: Bool, isRingDrawn: Bool, badges: Int
    ) {
        guard let address = Self.address else { return }
        untilReport -= deltaTime
        let (step, held) = current
        let isFirstFrameOfStep = reportedStep != step.name
        if isFirstFrameOfStep { reportedFadeSample = false }
        let isFading = inputOpacity > 0 && inputOpacity < 1
        guard untilReport <= 0 || isFirstFrameOfStep || (isFading && !reportedFadeSample) else { return }
        reportedStep = step.name
        if isFading { reportedFadeSample = true }
        untilReport = 0.1
        func opacity(_ entity: Entity) -> Float { entity.components[OpacityComponent.self]?.opacity ?? 1 }
        let drawn = windows.map(opacity)
        let report = Report(
            step: step.name, held: held, isFirstFrameOfStep: isFirstFrameOfStep,
            windows: [drawn.min() ?? 1, drawn.max() ?? 1], searchField: opacity(searchField),
            searchInput: opacity(searchField) * inputOpacity,
            grabBar: opacity(searchField) * (grabBar.map(opacity) ?? 1),
            grabBarHasCollider: grabBar?.components.has(CollisionComponent.self) == true,
            isTurntableGrabbed: isTurntableGrabbed,
            indicators: indicators.map(opacity).max() ?? 0, list: opacity(list),
            isListShown: isListShown, isListEnabled: list.isEnabled && attachment.isEnabledInHierarchy,
            attachmentID: attachment.components[ViewAttachmentComponent.self].map { String(describing: $0.id) },
            isAttachmentActive: attachment.parent === list && attachment.isActive,
            flyBackRemaining: fadeRemaining, targetPosition: targetPosition, listPosition: list.position,
            listUp: list.orientation.act(SIMD3(0, 1, 0)),
            isGathering: isGathering, isRingDrawn: isRingDrawn, badges: badges
        )
        guard let state = try? JSONEncoder().encode(report), var components = URLComponents(string: address) else { return }
        components.queryItems = [URLQueryItem(name: "state", value: String(decoding: state, as: UTF8.self))]
        if let url = components.url { URLSession.shared.dataTask(with: url).resume() }
    }
}

private extension HandJointSample {
    /// The hand with each joint moved by `transform`.
    func mapped(_ transform: (SIMD3<Float>) -> SIMD3<Float>) -> HandJointSample {
        HandJointSample(
            wrist: transform(wrist), palmCenter: transform(palmCenter),
            indexKnuckle: transform(indexKnuckle), indexTip: transform(indexTip),
            middleKnuckle: transform(middleKnuckle), middleTip: transform(middleTip),
            ringKnuckle: transform(ringKnuckle), ringTip: transform(ringTip),
            littleKnuckle: transform(littleKnuckle), littleTip: transform(littleTip)
        )
    }
}
#endif
