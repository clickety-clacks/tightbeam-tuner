import simd
import XCTest
@testable import TightbeamTunerVision

/// Windows drawn smaller the further they are from where the head points (V6): how much, that it is
/// only how they are drawn, and that what a hand holds of a window stays under the hand.
@MainActor
final class VisionEdgeScalingTests: XCTestCase {
    private let degree: Float = .pi / 180
    private let eye = SIMD3<Float>(0, 1.4, 0)

    /// A head at `eye`, turned to the left, then tilted up, then leaning to its left, in degrees.
    private func head(turned: Float = 0, up: Float = 0, leaning: Float = 0, at position: SIMD3<Float>? = nil) -> simd_float4x4 {
        var matrix = simd_float4x4(
            simd_quatf(angle: turned * degree, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: up * degree, axis: SIMD3(1, 0, 0))
                * simd_quatf(angle: leaning * degree, axis: SIMD3(0, 0, 1))
        )
        matrix.columns.3 = SIMD4(position ?? eye, 1)
        return matrix
    }

    /// A place to the right and up from straight ahead, in degrees, as far from the eye as windows open.
    private func place(_ right: Float, _ up: Float = 0, distance: Float = 1.55) -> SIMD3<Float> {
        eye + HeadSpace.point(at: SIMD2(right, up) * degree, distance: distance)
    }

    /// Windows resting at these places, each as large as a chat opens.
    private func workspace(_ places: [String: SIMD3<Float>], head: simd_float4x4) -> SpatialTurntableController {
        let controller = SpatialTurntableController()
        controller.arrangeAroundHead(agentIDs: places.keys.sorted(), headTransform: head)
        for (id, place) in places { controller.moveWindow(agentID: id, toLocalPosition: place, headTransform: head) }
        settle(controller, head: head)
        return controller
    }

    private func settle(_ controller: SpatialTurntableController, seconds: Float = 3, head: simd_float4x4) {
        for _ in 0..<Int(seconds * 90) { controller.step(deltaTime: 1.0 / 90, headTransform: head) }
    }

    /// Where a spot of a window, in its own space at its full size, is drawn.
    private func drawn(_ spot: SIMD3<Float>, of id: String, in controller: SpatialTurntableController) throws -> SIMD3<Float> {
        let window = try XCTUnwrap(controller.window(for: id)), shown = controller.drawnWindow(window)
        return shown.localPosition + controller.drawnOrientation(window).act(spot * controller.drawnScale(id))
    }

    // MARK: - The Falloffs

    func testWindowsShrinkSidewaysAndUpAndDownApart() {
        let scaling = EdgeScaling()
        func scale(_ right: Float, _ up: Float = 0) -> Float { scaling.scale(ofWindowAt: place(right, up), from: eye, head: head()) }
        for (right, up) in [(Float(0), Float(0)), (9.9, 0), (-9.9, 0), (0, 9.9), (0, -9.9), (9.9, -9.9)] {
            XCTAssertEqual(scale(right, up), 1, accuracy: 1e-5, "Not full size in the center, at \(right), \(up)")
        }
        for far: Float in [90, 120, 179, -90, -150] { XCTAssertEqual(scale(far), 0.6, accuracy: 1e-4, "\(far) to the side") }
        for far: Float in [45, 70, -45, -80] { XCTAssertEqual(scale(0, far), 0.75, accuracy: 1e-4, "\(far) up") }
        XCTAssertEqual(scale(90, 45), 0.6 * 0.75, accuracy: 1e-4)
        XCTAssertEqual(scale(40, 30), scale(40) * scale(0, 30), accuracy: 1e-5)
        let out = stride(from: Float(10), through: 90, by: 2).map { scale($0) }
        XCTAssertTrue(zip(out, out.dropFirst()).allSatisfy { $0 > $1 }, "It does not shrink all the way out: \(out)")
    }

    func testTheHeadsDirectionIsWhatCounts() {
        let scaling = EdgeScaling()
        func scale(_ place: SIMD3<Float>, _ head: simd_float4x4) -> Float { scaling.scale(ofWindowAt: place, from: eye, head: head) }
        XCTAssertEqual(scale(place(-90), head(turned: 90)), 1, accuracy: 1e-5)
        XCTAssertEqual(scale(place(0, 40), head(up: 40)), 1, accuracy: 1e-5)
        XCTAssertEqual(scale(place(0), head(turned: 90)), 0.6, accuracy: 1e-4)
        XCTAssertEqual(scale(place(50, 20), head(leaning: 35)), scale(place(50, 20), head()), accuracy: 1e-5, "Leaning the head changes it")
        XCTAssertEqual(scale(place(50, distance: 4), head()), scale(place(50), head()), accuracy: 1e-5, "Distance changes it")
    }

    func testAmountAndCurve() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: #function))
        defaults.removePersistentDomain(forName: #function)
        defer { defaults.removePersistentDomain(forName: #function) }
        XCTAssertEqual(EdgeScaling.current(in: defaults), EdgeScaling())
        func scale(_ right: Float, _ up: Float = 0) -> Float {
            EdgeScaling.current(in: defaults).scale(ofWindowAt: place(right, up), from: eye, head: head())
        }

        // Steadily: halfway from the edge of the center to the far edge, half as much.
        defaults.set(0.0, forKey: ImmersiveEdgeSetting.sidewaysCurve.defaultsKey)
        XCTAssertEqual(scale(50), 0.8, accuracy: 1e-4)
        XCTAssertEqual(scale(90), 0.6, accuracy: 1e-4)
        // Late: hardly at all there, and as small at the edge.
        defaults.set(1.0, forKey: ImmersiveEdgeSetting.sidewaysCurve.defaultsKey)
        XCTAssertGreaterThan(scale(50), 0.95)
        XCTAssertEqual(scale(90), 0.6, accuracy: 1e-4)
        // One way off leaves the other.
        defaults.set(0.0, forKey: ImmersiveEdgeSetting.sidewaysAmount.defaultsKey)
        XCTAssertEqual(scale(90), 1)
        XCTAssertEqual(scale(90, 45), 0.75, accuracy: 1e-4)
        defaults.set(0.5, forKey: ImmersiveEdgeSetting.upDownAmount.defaultsKey)
        XCTAssertEqual(scale(90, 45), 0.5, accuracy: 1e-4)
    }

    // MARK: - Only How They Are Drawn

    /// The head turns past five windows and looks up: each is drawn at its scale, smoothly, and no
    /// window moves or changes its own size.
    func testWindowsScaleAsTheHeadTurnsAndStayWhereTheyAre() throws {
        let places = ["a": place(0), "b": place(40), "c": place(-40), "d": place(85), "e": place(5, 38)]
        let controller = workspace(places, head: head())
        let before = controller.windows, drawnBefore = before.map(controller.drawnWindow)
        var last = Dictionary(uniqueKeysWithValues: places.keys.map { ($0, controller.drawnScale($0)) })
        var steepest: Float = 0, up: Float = 0, turned: Float = 0
        for frame in 0..<540 {
            // 60 degrees a second to the right, then up.
            if frame < 135 { turned -= 60.0 / 90 } else if frame >= 270, frame < 315 { up += 60.0 / 90 }
            controller.step(deltaTime: 1.0 / 90, headTransform: head(turned: turned, up: up))
            for id in places.keys {
                let scale = controller.drawnScale(id)
                steepest = max(steepest, abs(scale - last[id]!))
                last[id] = scale
            }
        }
        for (id, place) in places {
            let expected = EdgeScaling().scale(ofWindowAt: place, from: eye, head: head(turned: turned, up: up))
            XCTAssertEqual(controller.drawnScale(id), expected, accuracy: 1e-3, id)
        }
        XCTAssertLessThan(steepest, 0.02, "A window's size jumped between two frames")
        XCTAssertEqual(controller.windows, before, "Turning the head changed a window's own place or size")
        for (now, was) in zip(controller.windows.map(controller.drawnWindow), drawnBefore) {
            XCTAssertLessThan(simd_distance(now.localPosition, was.localPosition), 1e-4, "\(now.agentID) slid as the head turned")
        }
    }

    /// Reading the window in front moves the head a little all the time.
    func testSmallHeadMovementsDoNotPulse() {
        let controller = workspace(["reading": place(0), "beside": place(40)], head: head())
        var seen: [String: ClosedRange<Float>] = [:]
        for frame in 0..<900 {
            let time = Float(frame) / 90
            controller.step(deltaTime: 1.0 / 90, headTransform: head(turned: 6 * sin(1.5 * time) + sin(9 * time), up: 4 * sin(2 * time)))
            for id in ["reading", "beside"] {
                let scale = controller.drawnScale(id), range = seen[id] ?? scale...scale
                seen[id] = min(range.lowerBound, scale)...max(range.upperBound, scale)
            }
        }
        XCTAssertEqual(seen["reading"], 1...1, "The window being read changed size")
        let beside = seen["beside"]!
        print("Beside, a window went between \(beside.lowerBound) and \(beside.upperBound) of its size")
        XCTAssertLessThan(beside.upperBound - beside.lowerBound, 0.08)
    }

    /// Peeking, Tile Row and the room for a new window are the same with and without scaling.
    func testPeekingTilingAndMakingRoomGoByFullSizes() {
        func run(_ scaling: EdgeScaling) -> [[SpatialChatWindow]] {
            let controller = SpatialTurntableController()
            controller.edgeScaling = scaling
            controller.arrangeAroundHead(agentIDs: ["a", "b", "c", "d"], headTransform: head())
            for (id, place) in ["a": place(60, distance: 1.2), "b": place(62), "c": place(-50), "d": place(-30, 30)] {
                controller.moveWindow(agentID: id, toLocalPosition: place, headTransform: head())
            }
            settle(controller, head: head())
            var seen = [controller.windows.map(controller.drawnWindow)]
            controller.syncOpenWindows(agentIDs: ["a", "b", "c", "d", "new"], headTransform: head(turned: -50))
            settle(controller, head: head())
            seen.append(controller.windows.map(controller.drawnWindow))
            controller.tileRow(headTransform: head())
            settle(controller, head: head())
            seen.append(controller.windows.map(controller.drawnWindow))
            return seen
        }
        var off = EdgeScaling()
        (off.sideways.amount, off.upDown.amount) = (0, 0)
        XCTAssertEqual(run(EdgeScaling()), run(off))
    }

    /// V1 at the size windows are drawn, wherever the head turns, as much as Settings allows.
    func testNoWindowIsAllHiddenAtTheSizeItIsDrawn() {
        for (amount, curve) in [(Float(0.4), Float(0.5)), (0.8, 0), (0.8, 1)] {
            let controller = workspace([
                "near": place(50, distance: 1), "far": place(52, 2), "farther": place(48, distance: 2.2), "side": place(95, 20, distance: 1.3),
            ], head: head())
            (controller.edgeScaling.sideways.amount, controller.edgeScaling.sideways.curve) = (amount, curve)
            (controller.edgeScaling.upDown.amount, controller.edgeScaling.upDown.curve) = (amount, curve)
            for turned in stride(from: Float(-180), to: 180, by: 15) {
                let head = head(turned: turned, up: 15)
                settle(controller, seconds: 2, head: head)
                let quads = controller.windows.map { window in
                    let scale = CGFloat(controller.drawnScale(window.agentID)), shown = controller.drawnWindow(window)
                    return (window.agentID, WindowQuad(
                        position: shown.localPosition, orientation: controller.drawnOrientation(window),
                        size: CGSize(width: window.size.width * scale, height: window.size.height * scale)
                    ))
                }
                for (id, quad) in quads {
                    let seen = WindowOcclusion.visibleArea(of: quad, past: quads.filter { $0.0 != id }.map(\.1), from: eye)
                    XCTAssertGreaterThan(
                        seen / WindowOcclusion.peekArea(of: quad, from: eye), 0.3, "\(id) is hidden with the head at \(turned), amount \(amount), curve \(curve)"
                    )
                }
            }
        }
    }

    /// A window coming out of its indicator is as large as the indicator at first, and ends as small as
    /// any window there.
    func testAWindowGrowsOutOfItsIndicatorToTheSizeItIsDrawnThere() throws {
        let controller = workspace(["a": place(0), "b": place(80)], head: head())
        let flag = CGSize(width: 150, height: 46), hand = place(60)
        XCTAssertTrue(controller.beginCarry(agentID: "b", flagSize: flag, grabOffset: .zero, hand: hand))
        XCTAssertEqual(controller.drawnScale("b") * Float(SpatialTurntableController.defaultWindowSize.width), 150, accuracy: 0.5)
        settle(controller, head: head())
        let there = EdgeScaling().scale(ofWindowAt: hand, from: eye, head: head())
        XCTAssertEqual(controller.drawnScale("b"), there, accuracy: 1e-3)
        controller.releaseCarry(agentID: "b")
        settle(controller, head: head())
        XCTAssertEqual(controller.drawnScale("b"), there, accuracy: 1e-3)
    }

    // MARK: - In the Hand

    /// Windows taken by the bar and from near a corner go out to the side, up, down, nearer and back,
    /// and then the hand stays while the head turns and leans away: the spot stays under the hand in
    /// every frame, the window faces the head and shrinks as it goes, and its own size stays.
    func testTheGrabbedSpotStaysUnderTheHand() throws {
        for (start, spot) in [(place(0), SIMD3<Float>(0, -0.291, 0.008)), (place(-40, 20), SIMD3(0.2, 0.22, 0.002)), (place(30), SIMD3(-0.24, -0.1, 0))] {
            let controller = workspace(["held": start, "other": place(130)], head: head())
            let taken = try drawn(spot, of: "held", in: controller), size = try XCTUnwrap(controller.window(for: "held")).size
            XCTAssertTrue(controller.beginDrag(agentID: "held", at: taken))
            var smallest: Float = 1, farthest: Float = 0
            let ways = [taken, place(85, distance: 1.3), place(70, 40), place(60, -35), place(0, 0, distance: 0.8), place(-100, 10)]
            var heads = head()
            func check(_ hand: SIMD3<Float>) throws {
                farthest = max(farthest, simd_distance(try drawn(spot, of: "held", in: controller), hand))
                let window = try XCTUnwrap(controller.window(for: "held")), eye = controller.localEyePoint(from: heads)
                XCTAssertGreaterThan(simd_dot(controller.drawnOrientation(window).act(SIMD3(0, 0, 1)), simd_normalize(eye - window.localPosition)), 0.99999)
                smallest = min(smallest, controller.drawnScale("held"))
            }
            for (from, to) in zip(ways, ways.dropFirst()) {
                for frame in 1...90 {
                    let share = Float(frame) / 90, distance = simd_mix(simd_distance(from, eye), simd_distance(to, eye), share)
                    let turn = simd_quatf(from: simd_normalize(from - eye), to: simd_normalize(to - eye))
                    let hand = eye + simd_slerp(simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)), turn, share).act(simd_normalize(from - eye)) * distance
                    controller.step(deltaTime: 1.0 / 90, headTransform: heads)
                    controller.moveHand(to: hand)
                    try check(hand)
                }
            }
            XCTAssertLessThan(smallest, 0.65, "It did not shrink as it was dragged aside")
            for frame in 1...180 {
                heads = head(turned: Float(frame), at: eye + SIMD3(0.1, 0.05, 0.1) * Float(frame) / 180)
                controller.step(deltaTime: 1.0 / 90, headTransform: heads)
                try check(ways.last!)
            }
            XCTAssertLessThan(farthest, 1e-4, "The spot slid out from under the hand")

            // Let go, it stays there at its own size.
            let held = try XCTUnwrap(controller.window(for: "held"))
            controller.endHandMoves()
            settle(controller, head: heads)
            let put = try XCTUnwrap(controller.window(for: "held"))
            XCTAssertLessThan(simd_distance(put.localPosition, held.localPosition), 1e-5)
            XCTAssertEqual(put.size, size)
        }
    }

    /// The corner of a window off to the side, drawn small, stays under the hand as it moves and as the
    /// head turns, and the window's own size is what has it there.
    func testTheCornerStaysUnderTheHandAndTheRealSizeIsRight() throws {
        for corner in [ChatResizeCorner.bottomLeading, .bottomTrailing] {
            let controller = workspace(["a": place(70, 25), "b": place(-60)], head: head())
            let start = try XCTUnwrap(controller.window(for: "a")), scale = controller.drawnScale("a")
            XCTAssertLessThan(scale, 0.75)
            func corner(of size: CGSize) -> SIMD3<Float> {
                SIMD3(corner.outward * Float(size.width), -Float(size.height), 0) / 2 / WindowOcclusion.pointsPerMeter
            }
            let taken = try drawn(corner(of: start.size), of: "a", in: controller)
            XCTAssertTrue(controller.beginResize(agentID: "a", corner: corner, at: taken))
            XCTAssertEqual(try XCTUnwrap(controller.sizeInHand).size.width, start.size.width, accuracy: 0.1)

            // 6 cm out and 4 cm down as it is drawn, which is more of its own size.
            let moved = controller.drawnOrientation(start).act(SIMD3(corner.outward * 0.06, -0.04, 0)), hand = taken + moved
            controller.moveHand(to: hand)
            var size = try XCTUnwrap(controller.sizeInHand).size
            XCTAssertEqual(size.width, start.size.width + CGFloat(2 * 0.06 / scale * 1360), accuracy: 0.5)
            XCTAssertEqual(size.height, start.size.height + CGFloat(2 * 0.04 / scale * 1360), accuracy: 0.5)
            for frame in 1...180 {
                controller.step(deltaTime: 1.0 / 90, headTransform: head(turned: -Float(min(frame, 90)) * 70 / 90))
                size = try XCTUnwrap(controller.sizeInHand).size
                controller.setSize(size, for: "a")
                XCTAssertLessThan(simd_distance(try drawn(corner(of: size), of: "a", in: controller), hand), 1e-4)
            }
            controller.endHandMoves()
            XCTAssertNil(controller.sizeInHand)
            XCTAssertEqual(controller.window(for: "a")?.size, size)
            XCTAssertEqual(try XCTUnwrap(controller.window(for: "a")).localPosition, start.localPosition, "Resizing moved it")
        }
    }
}
