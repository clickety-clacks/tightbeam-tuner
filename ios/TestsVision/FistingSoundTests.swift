import RealityKit
import XCTest
import simd
@testable import TightbeamTunerVision

/// The off-screen indicators sound from themselves as a fist gathers them and as it lets them go.
@MainActor
final class FistingSoundTests: XCTestCase {
    private func hand(wrist: SIMD3<Float>, closed: Bool) -> HandJointSample {
        let scale: Float = 0.09
        let palm = wrist + SIMD3<Float>(0, scale * 0.55, 0)
        let curl = scale * 0.32
        return HandJointSample(
            wrist: wrist,
            palmCenter: palm,
            indexKnuckle: wrist + SIMD3<Float>(-scale * 0.30, scale * 0.98, 0),
            indexTip: closed ? palm + SIMD3<Float>(-scale * 0.22, scale * 0.12, curl) : wrist + SIMD3<Float>(-scale * 0.32, scale * 1.92, 0),
            middleKnuckle: wrist + SIMD3<Float>(0, scale, 0),
            middleTip: closed ? palm + SIMD3<Float>(0, scale * 0.10, curl) : wrist + SIMD3<Float>(0, scale * 2.02, 0),
            ringKnuckle: wrist + SIMD3<Float>(scale * 0.28, scale * 0.95, 0),
            ringTip: closed ? palm + SIMD3<Float>(scale * 0.20, scale * 0.08, curl) : wrist + SIMD3<Float>(scale * 0.30, scale * 1.88, 0),
            littleKnuckle: wrist + SIMD3<Float>(scale * 0.52, scale * 0.85, 0),
            littleTip: closed ? palm + SIMD3<Float>(scale * 0.36, scale * 0.04, curl) : wrist + SIMD3<Float>(scale * 0.55, scale * 1.65, 0)
        )
    }

    /// Runs the fisting gesture, the ring layout and the indicators' own animation frame by frame,
    /// as the Immersive Space does, with the head at the origin: three indicators in sight and one
    /// whose window is in view.
    func testEachIndicatorInSightSoundsFromItselfAsItTravelsToTheFistAndBack() throws {
        var played: [(sound: TunerSound, entity: Entity?, gain: Double)] = []
        let engine = SoundEngine(output: { played.append(($0, $1, $2)) })
        var gesture = FistingGesture()
        var animator = PeripheralIndicatorAnimator()
        var sound = FistingSound()

        let natural = [
            PeripheralIndicatorTarget(agentID: "agent:a", side: .left, angles: SIMD2(-0.5, 0.1), opacity: 1),
            PeripheralIndicatorTarget(agentID: "agent:b", side: .right, angles: SIMD2(0.5, 0.05), opacity: 1),
            PeripheralIndicatorTarget(agentID: "agent:c", side: .right, angles: SIMD2(0.5, -0.15), opacity: 1),
            PeripheralIndicatorTarget(agentID: "agent:in-view", side: .left, angles: SIMD2(-0.5, -0.15), opacity: 0),
        ]
        var entities: [String: Entity] = [:]
        for target in natural {
            let entity = Entity()
            entity.name = "indicator-\(target.agentID)"
            entities[target.agentID] = entity
        }
        let inSight = try ["agent:a", "agent:b", "agent:c"].map { try XCTUnwrap(entities[$0]) }
        let fistHand = hand(wrist: SIMD3(0.15, -0.3, -0.4), closed: true)
        let openHand = hand(wrist: SIMD3(0.15, -0.3, -0.4), closed: false)
        let otherHand = hand(wrist: SIMD3(-0.15, -0.3, -0.4), closed: false)

        var time: TimeInterval = 0
        func run(_ seconds: TimeInterval, right: HandJointSample) {
            let frame: TimeInterval = 1.0 / 90
            for _ in 0..<Int((seconds / frame).rounded()) {
                time += frame
                let fist = gesture.update(
                    left: otherHand, right: right, armListHand: nil, isTurntableGrabbed: false,
                    isDraggingWindow: false, timestamp: time
                )
                let shown = fist.map { PeripheralIndicatorRing.arrange(natural: natural, fist: $0.hand.palmCenter, up: SIMD3(0, 1, 0)).targets } ?? natural
                animator.step(toward: shown, deltaTime: Float(frame))
                for (agentID, item) in animator.items {
                    entities[agentID]?.position = HeadSpace.point(at: item.drawnAngles, distance: item.distance)
                }
                sound.update(
                    isGathered: fist != nil,
                    indicators: animator.items.compactMap { agentID, item in
                        item.opacity > FistingSound.audibleOpacity ? entities[agentID] : nil
                    },
                    engine: engine
                )
            }
        }
        func distancesToFist() -> [Float] {
            inSight.map { simd_distance($0.position, fistHand.palmCenter) }
        }

        // Open hands: the indicators come to rest at the sides, in silence.
        run(1, right: openHand)
        XCTAssertTrue(played.isEmpty)
        let atTheSides = distancesToFist()

        // The fist closes and is held: as the ring forms, the gather plays once from each
        // indicator in sight, and from nothing else.
        run(FistingGesture.holdDuration + 0.05, right: fistHand)
        XCTAssertEqual(played.map(\.sound), [.gather, .gather, .gather])
        for entity in inSight {
            XCTAssertEqual(played.filter { $0.entity === entity }.count, 1)
        }
        // Three sources together are as loud as one.
        for play in played { XCTAssertEqual(play.gain, 1 / 3.0.squareRoot(), accuracy: 1e-9) }
        let whenItSounded = distancesToFist()

        // The sound is on the indicators themselves, which travel on to the fist while it plays.
        run(TunerSound.gather.patch.duration, right: fistHand)
        let inTheRing = distancesToFist()
        for index in inSight.indices {
            XCTAssertLessThan(inTheRing[index], whenItSounded[index] - 0.2)
            XCTAssertLessThan(inTheRing[index], 0.25)
        }
        // Holding the ring is silent.
        XCTAssertEqual(played.count, 3)

        // The fist opens: the release plays once from each, where it is in the ring, and they
        // travel back to the sides.
        played = []
        run(0.05, right: openHand)
        XCTAssertEqual(played.map(\.sound), [.release, .release, .release])
        for entity in inSight {
            XCTAssertEqual(played.filter { $0.entity === entity }.count, 1)
        }
        let whenReleased = distancesToFist()
        run(TunerSound.release.patch.duration, right: openHand)
        let backAtTheSides = distancesToFist()
        for index in inSight.indices {
            XCTAssertGreaterThan(backAtTheSides[index], whenReleased[index] + 0.2)
        }
        // They swing in on their springs and come to rest where they were.
        run(1, right: openHand)
        for (now, before) in zip(distancesToFist(), atTheSides) { XCTAssertEqual(now, before, accuracy: 0.02) }
        XCTAssertEqual(played.count, 3)
    }

    /// One indicator alone sounds at full level, and a ring formed with none in sight is silent.
    func testOneIndicatorSoundsAtFullLevelAndNoneIsSilent() {
        var played: [(sound: TunerSound, gain: Double)] = []
        let engine = SoundEngine(output: { sound, _, gain in played.append((sound, gain)) })
        var sound = FistingSound()
        let indicator = Entity()

        sound.update(isGathered: true, indicators: [indicator], engine: engine)
        sound.update(isGathered: true, indicators: [indicator], engine: engine)
        sound.update(isGathered: false, indicators: [indicator], engine: engine)
        XCTAssertEqual(played.map(\.sound), [.gather, .release])
        XCTAssertEqual(played.map(\.gain), [1, 1])

        played = []
        sound.update(isGathered: true, indicators: [], engine: engine)
        sound.update(isGathered: false, indicators: [], engine: engine)
        XCTAssertTrue(played.isEmpty)
    }
}
