import SwiftUI
import XCTest
import simd
@testable import TightbeamTunerVision

/// A long pinch on an off-screen indicator picks its window up: when it counts as long, how the
/// window grows out of the flag, and where the hand carries it.
@MainActor
final class VisionIndicatorCarryTests: XCTestCase {

    // MARK: - Short and long pinches

    func testRepeatedShortPinchesAreTaps() {
        for start in [10.0, 10.5, 11.0] {
            var hold = IndicatorPinchHold(id: UUID(), since: start)
            XCTAssertEqual(hold.update(at: start + 0.2), .none)
            XCTAssertEqual(hold.update(at: start + 0.49), .none)
            XCTAssertEqual(hold.release(), .tap)
            XCTAssertEqual(hold.phase, .idle)
        }
    }

    func testHeldPinchPicksTheWindowUpOnTimeEvenWithAStillHandAndPlacesItOnRelease() {
        var hold = IndicatorPinchHold(id: UUID(), since: 10)
        XCTAssertEqual(hold.update(at: 10.5), .carryBegan)
        XCTAssertEqual(hold.update(at: 10.6), .none, "It begins once")
        XCTAssertEqual(hold.phase, .carrying)
        XCTAssertEqual(hold.release(), .place)
        XCTAssertEqual(hold.phase, .idle)
    }

    func testReleaseCannotStartACarryBeforeAFrameConfirmsTheHold() {
        var hold = IndicatorPinchHold(id: UUID(), since: 10)
        XCTAssertEqual(hold.update(at: 10.49), .none)
        XCTAssertEqual(hold.release(), .tap)
        XCTAssertEqual(hold.update(at: 10.55), .none)
    }

    func testCancelledPressCannotCarryAndReacquisitionStartsItsOwnHold() {
        var first = IndicatorPinchHold(id: UUID(), since: 10)
        XCTAssertEqual(first.cancel(), .none)
        XCTAssertEqual(first.update(at: 10.5), .none)
        var second = IndicatorPinchHold(id: UUID(), since: 10.4)
        XCTAssertEqual(second.update(at: 10.5), .none)
        XCTAssertEqual(second.release(), .tap)
    }

    func testCancelledCarryGoesBack() {
        var hold = IndicatorPinchHold(id: UUID(), since: 10)
        XCTAssertEqual(hold.update(at: 10.5), .carryBegan)
        XCTAssertEqual(hold.cancel(), .cancel)
        XCTAssertEqual(hold.phase, .idle)
    }

    func testUnidentifiedHoldDoesNotAccrueTimeAndReleaseWithoutIdentityDoesNothing() {
        var hold = IndicatorPinchHold(id: UUID(), since: 10, source: .hand(nil))
        hold.awaitHand()
        XCTAssertEqual(hold.update(at: 11), .none)
        XCTAssertEqual(hold.release(), .none)

        var identified = IndicatorPinchHold(id: UUID(), since: 10, source: .hand(nil))
        identified.awaitHand()
        identified.identifyHand(from: .hand(.right))
        identified.confirmHand(at: 11)
        XCTAssertEqual(identified.source, .hand(.right))
        XCTAssertEqual(identified.update(at: 11.49), .none)
        XCTAssertEqual(identified.update(at: 11.5), .carryBegan)
    }

    // MARK: - The morph

    func testMorphStartsExactlyAsTheFlagAndEndsExactlyAsTheWindow() {
        let flag = CGSize(width: 150, height: 38)
        let window = CGSize(width: 680, height: 760)
        // At the start: the flag's width, its height at that scale, its fill and name over nothing.
        XCTAssertEqual(IndicatorWindowMorph.scale(0, flagWidth: 150, windowWidth: 680), 150 / 680, accuracy: 1e-6)
        let start = IndicatorWindowMorph.outlineSize(0, flag: flag, window: window)
        XCTAssertEqual(start.width, 680)
        XCTAssertEqual(start.height * 150 / 680, 38, accuracy: 1e-4)
        XCTAssertEqual(IndicatorWindowMorph.flagOpacity(0), 1)
        XCTAssertEqual(IndicatorWindowMorph.contentOpacity(0), 0)
        XCTAssertEqual(IndicatorWindowMorph.chromeOpacity(0), 0)
        // At the end: the window, nothing of the flag.
        XCTAssertEqual(IndicatorWindowMorph.scale(1, flagWidth: 150, windowWidth: 680), 1)
        XCTAssertEqual(IndicatorWindowMorph.outlineSize(1, flag: flag, window: window), window)
        XCTAssertEqual(IndicatorWindowMorph.flagOpacity(1), 0)
        XCTAssertEqual(IndicatorWindowMorph.contentOpacity(1), 1)
        XCTAssertEqual(IndicatorWindowMorph.chromeOpacity(1), 1)
    }

    func testMorphNeverLeavesTheOutlineEmptyAndNeverJumps() {
        var morph = IndicatorWindowMorph()
        var last: Float = 0
        var frames = 0
        while !morph.isSettled {
            morph.step(deltaTime: 1 / 90)
            let p = morph.progress
            // Grows only forward, without overshooting, a little each frame.
            XCTAssertGreaterThanOrEqual(p, last)
            XCTAssertLessThanOrEqual(p, 1)
            XCTAssertLessThan(p - last, 0.12, "No frame jumps")
            // The flag's fill or the window's chat, or both, always fill the outline.
            XCTAssertGreaterThanOrEqual(IndicatorWindowMorph.flagOpacity(p) + IndicatorWindowMorph.contentOpacity(p), 0.999)
            last = p
            frames += 1
            XCTAssertLessThan(frames, 200)
        }
        XCTAssertEqual(morph.progress, 1)
        // Most of the way there in about a third of a second, at 90 frames a second.
        var timed = IndicatorWindowMorph()
        for _ in 0..<32 { timed.step(deltaTime: 1 / 90) }
        XCTAssertGreaterThan(timed.progress, 0.85)
        XCTAssertGreaterThan(frames, 20, "Spread over many frames, not a pop")
    }

    func testCancelledMorphShrinksBackSmoothlyToExactlyTheFlag() {
        var morph = IndicatorWindowMorph()
        for _ in 0..<20 { morph.step(deltaTime: 1 / 90) }
        let midway = morph.progress
        XCTAssertGreaterThan(midway, 0.3)
        morph.target = 0
        var last = midway
        var steps = 0
        while !morph.isSettled && steps < 400 {
            morph.step(deltaTime: 1 / 90)
            XCTAssertLessThanOrEqual(morph.progress, last + 0.03, "Turns round without a jump")
            XCTAssertGreaterThanOrEqual(morph.progress, 0)
            last = morph.progress
            steps += 1
        }
        XCTAssertEqual(morph.progress, 0)
    }

    func testWindowTravelsFromTheIndicatorToTheHand() {
        let indicator = SIMD3<Float>(-0.6, 1.4, -0.9)
        let hand = SIMD3<Float>(0.1, 1.2, -0.7)
        XCTAssertLessThan(simd_distance(IndicatorWindowMorph.position(0, from: indicator, to: hand), indicator), 1e-6)
        XCTAssertLessThan(simd_distance(IndicatorWindowMorph.position(1, from: indicator, to: hand), hand), 1e-6)
        let half = IndicatorWindowMorph.position(0.5, from: indicator, to: hand)
        XCTAssertLessThan(simd_distance(half, (indicator + hand) / 2), 1e-6)
    }

    // MARK: - Where the hand is

    func testPinchLocationOnAnIndicatorIsFoundInTheSpace() {
        // An indicator 1.1 m to the left of a head at 1.5 m, turned to face it, drawn at 0.6 scale
        // as in a fisting ring.
        let turn = simd_quatf(angle: .pi / 2, axis: SIMD3(0, 1, 0))
        var pose = simd_float4x4(turn)
        pose.columns.3 = SIMD4(-1.1, 1.5, 0, 1)
        let scale: Float = 0.6
        pose.columns.0 *= scale
        pose.columns.1 *= scale
        pose.columns.2 *= scale
        // 136 points right, 68 down and 34 toward the user, in the indicator's own view.
        let point = IndicatorCarryMath.carriedPoint(
            indicatorWorld: pose,
            indicatorScale: scale,
            translation: SIMD3(136, 68, 34)
        )
        let local = SIMD3<Float>(0.1, -0.05, 0.025) * scale
        let expected = SIMD3<Float>(-1.1, 1.5, 0) + turn.act(local)
        XCTAssertLessThan(simd_distance(point, expected), 1e-5)
        // Its center is the indicator's position.
        XCTAssertEqual(
            IndicatorCarryMath.carriedPoint(indicatorWorld: pose, indicatorScale: scale, translation: .zero),
            SIMD3(-1.1, 1.5, 0)
        )
    }

    // MARK: - Frames of the morph

    /// Draws the carry from the app's own morph view and math: the indicator on the left of view,
    /// the window coming out of it on the spring as the hand pulls it toward the middle, and the
    /// window put down. Each frame is a view of the user's field of view, 1.2 m wide at 1.1 m.
    func testRenderCarryFrames() throws {
        // With room all round for the point.
        let flag = CGSize(width: 190, height: 82)
        let window = CGSize(width: 680, height: 760)
        let fieldWidth: CGFloat = 900
        let pointsPerFieldPoint = fieldWidth / 1.2 / CGFloat(IndicatorCarryMath.pointsPerMeter)
        let indicator = CGPoint(x: 110, y: 360)
        let hand = CGPoint(x: 470, y: 330)

        var morph = IndicatorWindowMorph()
        var frames: [(String, Float, CGPoint)] = [("Long pinch held: the indicator", 0, indicator)]
        for frame in 1...14 {
            morph.step(deltaTime: 1 / 30)
            // The hand moves toward the middle over the first third of a second.
            let pull = min(1, CGFloat(frame) / 10)
            let handNow = CGPoint(x: indicator.x + (hand.x - indicator.x) * pull, y: indicator.y + (hand.y - indicator.y) * pull)
            let p = morph.progress
            let at = CGPoint(
                x: indicator.x + (handNow.x - indicator.x) * CGFloat(p),
                y: indicator.y + (handNow.y - indicator.y) * CGFloat(p)
            )
            if [1, 2, 3, 4, 6, 9, 14].contains(frame) {
                frames.append((String(format: "%.0f ms, %.0f%%", Double(frame) / 30 * 1000, Double(p) * 100), p, at))
            }
        }
        frames.append(("Let go: placed", 1, hand))

        let tiles = frames.map { title, progress, at in
            let scale = CGFloat(IndicatorWindowMorph.scale(progress, flagWidth: Float(flag.width), windowWidth: Float(window.width)))
            return ZStack(alignment: .topLeading) {
                Color(white: 0.16)
                IndicatorMorphFrame(
                    progress: progress,
                    flagSize: flag,
                    windowSize: window,
                    direction: simd_normalize(SIMD2(-1, 0.6)),
                    name: "Release deliverator",
                    accent: PeripheralIndicatorBubble.accentColor(for: .working),
                    cornerRadius: 28
                ) {
                    VStack(alignment: .leading, spacing: 18) {
                        Text("Release deliverator").font(.system(size: 34, weight: .semibold))
                        ForEach(0..<8) { line in
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.white.opacity(0.35))
                                .frame(width: CGFloat([520, 400, 580, 300, 480, 360, 540, 260][line]), height: 22)
                        }
                        Spacer()
                    }
                    .foregroundStyle(.white)
                    .padding(40)
                    .frame(width: window.width, height: window.height, alignment: .topLeading)
                    .background(Color(red: 0.24, green: 0.26, blue: 0.3))
                }
                .scaleEffect(scale * pointsPerFieldPoint)
                .frame(width: window.width, height: window.height)
                .position(at)
                Text(title)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(12)
            }
            .frame(width: fieldWidth, height: 620)
            .clipped()
            .overlay(Rectangle().stroke(Color.black, lineWidth: 2))
        }
        let sheet = VStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<3, id: \.self) { column in
                        if row * 3 + column < tiles.count { tiles[row * 3 + column] }
                    }
                }
            }
        }
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 1
        let png = try XCTUnwrap(renderer.uiImage?.pngData())
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = "indicator-carry-frames"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
