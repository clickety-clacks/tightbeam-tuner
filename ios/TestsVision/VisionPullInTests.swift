import simd
import XCTest
@testable import TightbeamTunerVision

/// The turntable pulled in until its windows would bump into each other (T11): they make room round the
/// user for a while, a full row comes no nearer, and pushing out puts everything back.
@MainActor
final class VisionPullInTests: XCTestCase {
    private let degree: Float = .pi / 180
    private let eye = SIMD3<Float>(0, 1.4, 0)

    private func head(turned: Float = 0, at position: SIMD3<Float>? = nil) -> simd_float4x4 {
        var matrix = simd_float4x4(simd_quatf(angle: turned * degree, axis: SIMD3(0, 1, 0)))
        matrix.columns.3 = SIMD4(position ?? eye, 1)
        return matrix
    }

    /// A place round to the right, in degrees, this far above the level rows rest at.
    private func place(_ right: Float, _ up: Float = 0, distance: Float = 1.55) -> SIMD3<Float> {
        eye + SIMD3(0, ImmersiveRowSetting.height.defaultValue, 0)
            + SpatialTurntableController.arcPosition(azimuth: right * degree, radius: distance, height: up)
    }

    private func workspace(_ places: [String: SIMD3<Float>], scaling: Bool = true) -> SpatialTurntableController {
        let controller = SpatialTurntableController()
        if !scaling { (controller.edgeScaling.sideways.endpointPercent, controller.edgeScaling.upDown.endpointPercent) = (100, 100) }
        controller.arrangeAroundHead(agentIDs: places.keys.sorted(), headTransform: head())
        for (id, place) in places { controller.moveWindow(agentID: id, toLocalPosition: place, headTransform: head()) }
        settle(controller)
        return controller
    }

    private func settle(_ controller: SpatialTurntableController, seconds: Float = 3, head: simd_float4x4? = nil) {
        for _ in 0..<Int(seconds * 90) { controller.step(deltaTime: 1.0 / 90, headTransform: head ?? self.head()) }
    }

    /// Moves the fists from a spread of `from` to one of `to`, times what it was as they closed.
    private func pull(
        _ controller: SpatialTurntableController, from: Float = 1, to: Float, seconds: Float = 2, _ each: () -> Void = {}
    ) {
        let frames = Int(seconds * 90)
        for frame in 1...frames {
            let spread = exp(simd_mix(log(from), log(to), Float(frame) / Float(frames)))
            controller.updateTwoHandGrab(rotation: 0, separationScale: spread, headTransform: head())
            controller.step(deltaTime: 1.0 / 90, headTransform: head())
            each()
        }
    }

    private func home(_ controller: SpatialTurntableController, _ id: String) -> SIMD3<Float> { controller.window(for: id)!.localPosition }
    private func drawn(_ controller: SpatialTurntableController, _ id: String) -> SIMD3<Float> {
        controller.drawnWindow(controller.window(for: id)!).localPosition
    }
    /// How far round the user `point` is, across from the vertical line through the middle of the level.
    private func across(_ point: SIMD3<Float>) -> Float { hypot(point.x - eye.x, point.z - eye.z) }
    /// How far round the user, from the middle of the level, a window is drawn.
    private func away(_ controller: SpatialTurntableController, _ id: String) -> Float { across(drawn(controller, id)) }
    private func azimuth(_ point: SIMD3<Float>) -> Float { SpatialTurntableController.horizontalAzimuth(of: point - eye) }

    /// `ids` in order round to the right from behind, as they are drawn.
    private func order(_ controller: SpatialTurntableController, _ ids: [String]) -> [String] {
        let round = ids.sorted { azimuth(drawn(controller, $0)) < azimuth(drawn(controller, $1)) }
        let first = round.firstIndex(of: ids[0])!
        return Array(round[first...] + round[..<first])
    }

    /// The pairs of `ids` one of which covers some of the other, as they are drawn, seen from the eye.
    private func covering(_ controller: SpatialTurntableController, _ ids: [String]) -> [String] {
        let quads = ids.map { id -> WindowQuad in
            var window = controller.drawnWindow(controller.window(for: id)!)
            let scale = CGFloat(controller.drawnScale(id))
            window.size = CGSize(width: window.size.width * scale, height: window.size.height * scale)
            return SpatialTurntableController.quad(of: window)
        }
        return ids.indices.flatMap { i in
            ids.indices.filter { $0 > i && SpatialTurntableController.overlap(quads[i], quads[$0], from: eye) }.map { "\(ids[i]) and \(ids[$0])" }
        }
    }

    private let six: [String: SIMD3<Float>] = {
        var places: [String: SIMD3<Float>] = [:]
        let level = SIMD3<Float>(0, 1.4 + ImmersiveRowSetting.height.defaultValue, 0)
        for (index, right) in [Float(-58), -33, -8, 14, 37, 62].enumerated() {
            places["a\(index)"] = level + SpatialTurntableController.arcPosition(
                azimuth: right * .pi / 180, radius: 1.5 + 0.1 * Float(index % 3), height: index.isMultiple(of: 2) ? 0.03 : -0.03
            )
        }
        for (index, right) in [Float(-20), 25].enumerated() {
            places["b\(index)"] = level + SpatialTurntableController.arcPosition(azimuth: right * .pi / 180, radius: 1.5, height: 0.75)
        }
        return places
    }()
    private let row = (0..<6).map { "a\($0)" }, other = ["b0", "b1"]

    func testLeaningDoesNotChangeWhichWindowsStandInARow() throws {
        let ids: Set<String> = ["a", "b", "c", "d"]
        let controller = workspace([
            "a": place(-12, 0.18), "b": place(-4, -0.18),
            "c": place(4, 0.18), "d": place(12, -0.18),
        ])
        let leaned = head(at: eye + SIMD3(0, 0, -0.4))
        controller.step(deltaTime: 1.0 / 90, headTransform: leaned)

        XCTAssertEqual(controller.rows().map(\.agentIDs), [ids])
        XCTAssertEqual(controller.rowLookedAt(from: leaned)?.agentIDs, ids)
        XCTAssertEqual(controller.currentRow(eye: controller.localEyePoint(from: leaned))?.agentIDs, ids)
        XCTAssertEqual(controller.standingRows().map { Set($0.circle.windows.map(\.agentID)) }, [ids])
    }

    /// Six in a row and two in another, all the way in and back out, with and without windows shrinking
    /// to the side.
    func testARowGoesRoundTheUserAsItIsPulledInAndBack() {
        for scaling in [true, false] {
            let controller = workspace(six, scaling: scaling), before = controller.windows
            XCTAssertEqual(covering(controller, row), [])
            for id in six.keys { XCTAssertEqual(drawn(controller, id), home(controller, id), "\(id) was aside already") }

            controller.beginTwoHandGrab(headTransform: head())
            var steps: [(pull: Float, row: Float, other: Float)] = [], covered: Set<String> = [], behind: Float = 0, jump: Float = 0
            var last = Dictionary(uniqueKeysWithValues: six.keys.map { ($0, drawn(controller, $0)) })
            func watch() {
                covered.formUnion(covering(controller, row) + covering(controller, other))
                XCTAssertEqual(order(controller, row), row, "They changed places")
                steps.append((across(home(controller, "a0")), away(controller, "a0"), away(controller, "b0")))
                behind = max(behind, row.map { abs(azimuth(drawn(controller, $0))) }.max()!)
                for id in six.keys {
                    jump = max(jump, simd_distance(drawn(controller, id), last[id]!))
                    last[id] = drawn(controller, id)
                }
            }
            pull(controller, to: 0.12, seconds: 6, watch)
            for _ in 0..<180 { controller.step(deltaTime: 1.0 / 90, headTransform: head()); watch() }
            XCTAssertEqual(covered, [], "Windows bumped into each other")
            XCTAssertGreaterThan(behind, 140 * degree, "The row did not go on behind")
            XCTAssertLessThan(jump, 0.06, "A window jumped")
            let nearest = steps.map(\.row).min()!
            print("Scaling \(scaling): the row of six stops \(nearest) m away, the row of two \(steps.map(\.other).min()!) m")
            XCTAssertGreaterThan(nearest, 0.4)
            XCTAssertLessThan(steps.map(\.other).min()!, nearest - 0.05, "The other row stopped too")
            // The full row stood still while the other came on.
            let full = steps.first { $0.row < nearest * 1.03 }!, end = steps.last!
            XCTAssertEqual(full.row, end.row, accuracy: 0.03)
            XCTAssertLessThan(end.other, full.other - 0.05)

            // Nothing can come nearer: the fists, far past that, push out at once.
            let stopped = away(controller, "b0"), own = across(home(controller, "b0"))
            pull(controller, from: 0.12, to: 0.13, seconds: 0.2)
            settle(controller, seconds: 0.5)
            XCTAssertGreaterThan(across(home(controller, "b0")), own * 1.01, "Pushing out did nothing at first")
            XCTAssertGreaterThanOrEqual(away(controller, "b0"), stopped)

            // Let go there, it stays, and the next push takes every window back to where it was put.
            controller.endTwoHandGrab()
            settle(controller)
            XCTAssertFalse(controller.isTurntableManipulated)
            let rest = across(home(controller, "a0")) / across(before.first { $0.agentID == "a0" }!.localPosition)
            controller.beginTwoHandGrab(headTransform: head())
            pull(controller, to: 1 / rest, seconds: 3, watch)
            settle(controller)
            XCTAssertEqual(covered, [], "Windows bumped into each other on the way out")
            for window in before {
                XCTAssertLessThan(simd_distance(home(controller, window.agentID), window.localPosition), 2e-3, "\(window.agentID)'s own place changed")
                XCTAssertLessThan(simd_distance(drawn(controller, window.agentID), home(controller, window.agentID)), 1e-4, "\(window.agentID) is still aside")
            }
            controller.endTwoHandGrab()
        }
    }

    /// Windows move no farther than the bump needs, and only those that bump.
    func testOnlyWindowsThatWouldBumpMove() {
        let controller = workspace(["a": place(-12), "b": place(12), "c": place(100)])
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.75)
        settle(controller, seconds: 1)
        XCTAssertEqual(drawn(controller, "c"), home(controller, "c"))
        let a = azimuth(drawn(controller, "a")) / degree, b = azimuth(drawn(controller, "b")) / degree
        XCTAssertLessThan(a, -12.2)
        XCTAssertEqual(a, -b, accuracy: 0.3, "One made room for the other")
        XCTAssertEqual(covering(controller, ["a", "b", "c"]), [])
        XCTAssertLessThan(b, 16)
    }

    /// The eyes, with the middle of the level `level` above them, and three windows in its row: two at the
    /// level, one nearer than the other, and one `raised` above it.
    private func nearTheEyes(level: Float, raised: Float) -> SpatialTurntableController {
        let controller = SpatialTurntableController()
        controller.rowLevel = level
        let middle = eye + SIMD3(0, level, 0)
        let places: [String: SIMD3<Float>] = [
            "near": middle + SpatialTurntableController.arcPosition(azimuth: -30 * degree, radius: 1.3, height: 0),
            "far": middle + SpatialTurntableController.arcPosition(azimuth: 0, radius: 1.8, height: 0),
            "raised": middle + SpatialTurntableController.arcPosition(azimuth: 30 * degree, radius: 1.6, height: raised),
        ]
        controller.arrangeAroundHead(agentIDs: places.keys.sorted(), headTransform: head())
        for (id, place) in places { controller.moveWindow(agentID: id, toLocalPosition: place, headTransform: head()) }
        settle(controller)
        return controller
    }

    /// A window raised or lowered in the row near the eyes, at the lowest, usual and highest row level: pulled in
    /// as far as it goes and past it, every window stays clear of the eyes, and how far the turntable comes in and
    /// where each window is drawn change smoothly as the window's height goes through the eyes' clearance.
    func testAWindowRaisedOrLoweredNearTheEyesStaysClearOfThemAndTheStopChangesSmoothly() {
        let clearance = SpatialTurntableController.headClearance, range = ImmersiveRowSetting.height.range
        var nearest = Float.infinity, nearestGiving = Float.infinity, largestStop: Float = 1, largestJump: Float = 0
        for level in [range.lowerBound, ImmersiveRowSetting.height.defaultValue, range.upperBound] {
            var last: (limit: Float, drawn: [String: SIMD3<Float>])?
            for step in -38...38 {
                let raised = Float(step) / 100, what = "row level \(level), raised \(raised)"
                let controller = nearTheEyes(level: level, raised: raised)
                XCTAssertEqual(controller.rows().count, 1, "\(what): not one row")
                let heights = controller.windows.map(\.localPosition.y), limit = controller.nearestPull()
                // Held past the end, everything gives a little nearer, and comes back once let go.
                func clear(_ when: String, giving: Bool) {
                    let least = clearance * (giving ? exp(-SpatialTurntableController.longestOverpull * SpatialTurntableController.overpullGive) : 1)
                    for window in controller.windows {
                        let away = simd_distance(drawn(controller, window.agentID), eye)
                        if !giving { nearest = min(nearest, away) } else { nearestGiving = min(nearestGiving, away) }
                        XCTAssertGreaterThan(away, least - 1e-3, "\(what), \(when): \(window.agentID) is \(away) m from the eyes")
                    }
                }
                controller.beginTwoHandGrab(headTransform: head())
                pull(controller, to: 0.05, seconds: 1)
                settle(controller, seconds: 1)
                clear("pulled past the end", giving: true)
                controller.endTwoHandGrab()
                settle(controller)
                clear("back at the end", giving: false)
                XCTAssertEqual(controller.windows.map(\.localPosition.y), heights, "\(what): a height changed")
                let shown = Dictionary(uniqueKeysWithValues: controller.windows.map { ($0.agentID, drawn(controller, $0.agentID)) })
                if let last {
                    let stop = max(limit / last.limit, last.limit / limit)
                    let jump = shown.map { simd_distance($0.value, last.drawn[$0.key]!) }.max()!
                    largestStop = max(largestStop, stop)
                    largestJump = max(largestJump, jump)
                    XCTAssertLessThan(stop, 1.25, "\(what): the stop went from \(last.limit) to \(limit)")
                    XCTAssertLessThan(jump, 0.1, "\(what): a window jumped \(jump) m")
                }
                last = (limit, shown)
            }
        }
        print("NEAREYES nearest \(nearest) m from the eyes at the end, \(nearestGiving) m giving past it, stop changed up to \(largestStop)x and a window up to \(largestJump) m a centimetre")
    }

    /// A window put by hand over the head, just clear of the eyes, stays over it as the row beneath is pulled
    /// in as far as it goes and past: it is never pushed out to the side.
    func testAWindowPutOverTheHeadByHandStaysOverItAsTheRowIsPulledIn() {
        let controller = workspace(["a": place(-20), "b": place(20), "over": eye + SIMD3(0, 0.36, -0.12)])
        let put = home(controller, "over")
        XCTAssertEqual(drawn(controller, "over"), put, "It moved by itself")
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.05, seconds: 1)
        settle(controller, seconds: 1)
        for when in ["pulled past the end", "back at the end"] {
            let shown = drawn(controller, "over")
            XCTAssertLessThanOrEqual(across(shown), across(put) + 1e-4, "\(when): pushed out to the side")
            XCTAssertEqual(shown.y, put.y, accuracy: 1e-5, when)
            XCTAssertGreaterThan(simd_distance(shown, eye), SpatialTurntableController.headClearance - 1e-3, when)
            controller.endTwoHandGrab()
            settle(controller)
        }
    }

    /// A row of one window over the head and another below the eyes, each too high or low to come near
    /// them, still leave the pull an end: the last window to get there stops the head clearance across, the
    /// pull gives a little past it and comes back, and no window comes nearer the eyes than the clearance.
    func testLoneWindowsAboveAndBelowTheEyesLeaveThePullAnEnd() {
        let clearance = SpatialTurntableController.headClearance
        let middle = eye + SIMD3(0, ImmersiveRowSetting.height.defaultValue, 0)
        let controller = workspace([
            "near": middle + SpatialTurntableController.arcPosition(azimuth: -40 * degree, radius: 1.3, height: 0),
            "far": middle + SpatialTurntableController.arcPosition(azimuth: 40 * degree, radius: 1.8, height: 0),
            "over": eye + SpatialTurntableController.arcPosition(azimuth: 0, radius: 1.4, height: 0.4),
            "under": eye + SpatialTurntableController.arcPosition(azimuth: 180 * degree, radius: 1.2, height: -0.7),
        ])
        XCTAssertEqual(controller.rows().count, 3)
        let before = Dictionary(uniqueKeysWithValues: controller.windows.map { ($0.agentID, across($0.localPosition)) })
        XCTAssertEqual(controller.nearestPull(), clearance / before["far"]!, accuracy: 1e-3, "The farthest window does not stop the pull")

        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.05, seconds: 1)
        settle(controller, seconds: 1)
        let held = across(home(controller, "far"))
        controller.endTwoHandGrab()
        settle(controller)
        XCTAssertFalse(controller.isTurntableManipulated)
        XCTAssertEqual(controller.nearestPull(), 1, accuracy: 1e-3, "It did not end at the stop")
        let rest = across(home(controller, "far"))
        print("LONEROWS held at \(held) m, rests at \(rest) m across; under rests \(across(home(controller, "under"))) m across")
        XCTAssertEqual(rest, clearance, accuracy: 2e-3)
        XCTAssertLessThan(held, rest, "It did not give")
        for (id, was) in before {
            XCTAssertEqual(across(home(controller, id)) / was, rest / before["far"]!, accuracy: 1e-3, "\(id) did not keep its proportion")
            XCTAssertGreaterThan(simd_distance(drawn(controller, id), eye), clearance - 1e-3, "\(id) came nearer the eyes than the clearance")
        }
    }

    /// A hard pull runs into the end, gives a little, and comes back to rest there.
    func testACoastGivesAtTheEndAndSpringsBack() {
        let controller = workspace(six)
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: exp(-1.5), seconds: 0.5)
        controller.endTwoHandGrab()
        var nearest = Float.infinity
        for _ in 0..<450 {
            controller.step(deltaTime: 1.0 / 90, headTransform: head())
            nearest = min(nearest, away(controller, "b0"))
        }
        XCTAssertFalse(controller.isTurntableManipulated)
        XCTAssertEqual(controller.nearestPull(), 1, accuracy: 1e-3)
        let rest = away(controller, "b0")
        print("It came to \(nearest) m and rests at \(rest) m")
        XCTAssertGreaterThan(rest, nearest * 1.005, "It did not give")
        XCTAssertLessThan(rest, nearest * 1.2, "It gave too much")
        XCTAssertEqual(covering(controller, row), [])
    }

    /// A window the user put partly over another stays so, and pulling in hides no more of it.
    func testAnOverlapTheUserMadeStays() {
        let controller = workspace(["a": place(-5), "b": place(7, distance: 1.4), "c": place(60)])
        for id in ["a", "b", "c"] { XCTAssertEqual(drawn(controller, id), home(controller, id), "\(id) moved by itself") }
        // Wherever the head turns, and as they grow.
        for turned in [Float(50), -60, 0] {
            settle(controller, head: head(turned: turned))
            XCTAssertEqual(drawn(controller, "a"), home(controller, "a"))
        }
        func over() -> Float {
            func reach(_ id: String) -> Float {
                let window = controller.drawnWindow(controller.window(for: id)!)
                var quad = SpatialTurntableController.quad(of: window)
                quad.halfWidth *= controller.drawnScale(id)
                quad.halfHeight *= controller.drawnScale(id)
                return quad.corners.map { abs(SpatialTurntableController.shortestAngleDelta(
                    from: azimuth(quad.center), to: azimuth($0)
                )) }.max()!
            }
            return reach("a") + reach("b") - abs(azimuth(drawn(controller, "a")) - azimuth(drawn(controller, "b")))
        }
        let before = over()
        XCTAssertGreaterThan(before, 5 * degree)
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.5)
        settle(controller, seconds: 1)
        XCTAssertEqual(over(), before, accuracy: 0.5 * degree)
        pull(controller, from: 0.5, to: 1)
        settle(controller)
        for id in ["a", "b", "c"] { XCTAssertLessThan(simd_distance(drawn(controller, id), home(controller, id)), 1e-4) }
        XCTAssertEqual(over(), before, accuracy: 0.01 * degree)
    }

    /// V4: taken from where it stands for now and put down elsewhere, a window has its own place there.
    func testAWindowDraggedWhilePulledInStaysWhereItIsPut() throws {
        let controller = workspace(six)
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.5)
        controller.endTwoHandGrab()
        settle(controller)
        let taken = drawn(controller, "a5")
        XCTAssertGreaterThan(simd_distance(taken, home(controller, "a5")), 0.1, "It was not aside")
        let homes = Dictionary(uniqueKeysWithValues: row.map { ($0, home(controller, $0)) })
        // Into the other row, beside its two.
        controller.beginDrag(agentID: "a5")
        XCTAssertLessThan(simd_distance(home(controller, "a5"), taken), 1e-5)
        let apart = place(140, 0.75 * 0.5, distance: 0.8)
        controller.moveWindow(agentID: "a5", toLocalPosition: apart, headTransform: head())
        controller.endHandMoves()
        settle(controller)
        XCTAssertLessThan(simd_distance(home(controller, "a5"), apart), 1e-4)
        XCTAssertLessThan(simd_distance(drawn(controller, "a5"), apart), 1e-4)
        for id in row.dropLast() { XCTAssertEqual(home(controller, id), homes[id], "\(id)'s own place changed") }

        // Among the ones standing aside, over two of them: it stays between those.
        controller.beginDrag(agentID: "a0")
        settle(controller, seconds: 2)
        let left = drawn(controller, "a3"), right = drawn(controller, "a4")
        let between = place((azimuth(left) + azimuth(right)) / 2 / degree, distance: away(controller, "a3"))
        controller.moveWindow(agentID: "a0", toLocalPosition: between, headTransform: head())
        controller.endHandMoves()
        settle(controller)
        XCTAssertLessThan(abs(azimuth(drawn(controller, "a0")) - azimuth(between)), 8 * degree, "It slid away from where it was put")
        let own = azimuth(home(controller, "a0"))
        XCTAssertTrue((azimuth(home(controller, "a3"))...azimuth(home(controller, "a4"))).contains(own), "It is not between the two it was put between")
    }

    /// Full round the user, the row keeps its distance wherever the head turns, and nothing bumps.
    func testAFullRowIsSteadyAsTheHeadTurns() {
        // The two-row test separately checks cross-row peeking during a pull. Here every
        // measured panel stands in the full row, without a second row to peek around.
        let controller = workspace(six.filter { row.contains($0.key) })
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.2)
        controller.endTwoHandGrab()
        settle(controller)
        let distance = away(controller, "a2"), homes = controller.windows.map(\.localPosition)
        var covered: Set<String> = []
        var distanceRange = distance...distance
        for frame in 0..<720 {
            controller.step(deltaTime: 1.0 / 90, headTransform: head(turned: Float(frame) / 2))
            covered.formUnion(covering(controller, row))
            let radius = away(controller, "a2")
            distanceRange = min(distanceRange.lowerBound, radius)...max(distanceRange.upperBound, radius)
        }
        XCTAssertEqual(distanceRange.upperBound - distanceRange.lowerBound, 0, accuracy: 1e-3)
        XCTAssertEqual(covered, [])
        XCTAssertEqual(controller.windows.map(\.localPosition), homes)

        // A stopped row still sizes every panel from its own position, even if the drawing's
        // angle or distance differs. Let the scale spring settle at an oblique heading.
        let oblique = head(turned: 65)
        settle(controller, head: oblique)
        for id in row {
            let expected = controller.edgeScaling.scale(ofWindowAt: home(controller, id), from: eye, head: oblique)
            XCTAssertEqual(controller.drawnScale(id), expected, accuracy: 1e-4, id)
        }
    }

    /// An indicator brings the window itself to the front, not the place it is aside from.
    func testAnIndicatorBringsAWindowThatStandsAsideToTheFront() throws {
        let controller = workspace(six)
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.35)
        controller.endTwoHandGrab()
        settle(controller)
        XCTAssertGreaterThan(abs(azimuth(drawn(controller, "a5")) - azimuth(home(controller, "a5"))), 20 * degree)
        controller.focusWindow(agentID: "a5", headTransform: head())
        settle(controller)
        XCTAssertEqual(azimuth(drawn(controller, "a5")), 0, accuracy: 0.5 * degree)
    }

    /// Immersive ended while pulled in, the own places are what is kept, and the next visit shows the
    /// windows as they stood, the ones the user put over each other too.
    func testTheNextVisitHasEveryWindowWhereItStood() {
        var places = six
        places["b1"] = place(-12, 0.75, distance: 1.4)
        let controller = workspace(places)
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.4)
        controller.comeToRest()
        settle(controller)
        XCTAssertGreaterThan(simd_distance(drawn(controller, "a5"), home(controller, "a5")), 0.1)
        XCTAssertFalse(controller.savedOverlaps["b0"]!.isEmpty)
        XCTAssertTrue(controller.savedOverlaps["a5"]!.isEmpty)

        let next = SpatialTurntableController()
        next.arrangeAroundHead(agentIDs: places.keys.sorted(), headTransform: head())
        for id in places.keys { next.moveWindow(agentID: id, toLocalPosition: home(controller, id), headTransform: head()) }
        next.restoreOverlaps(controller.savedOverlaps)
        next.step(deltaTime: 1.0 / 90, headTransform: head())
        for id in places.keys {
            XCTAssertEqual(home(next, id), home(controller, id))
            XCTAssertLessThan(simd_distance(drawn(next, id), drawn(controller, id)), 1e-3, "\(id) stands elsewhere")
        }
    }

    // MARK: - A Window Held Still

    /// Takes a window by its middle and moves the hand to `target`, then holds it there with a tremor.
    private func drag(
        _ controller: SpatialTurntableController, _ id: String, to target: SIMD3<Float>, hold: Float, tremor: Float = 0.03,
        head: (Float) -> simd_float4x4, _ each: () -> Void = {}
    ) {
        if controller.window(for: id)?.activity != .dragging { XCTAssertTrue(controller.beginDrag(agentID: id, at: drawn(controller, id))) }
        let start = home(controller, id), way = max(Int(simd_distance(start, target) / 0.8 * 90), 1), held = Int(hold * 90)
        for frame in 1...(way + held) {
            let shake = frame > way ? tremor * SIMD3(sin(Float(frame) * 0.7), cos(Float(frame) * 0.9), sin(Float(frame) * 0.4)) / 2 : .zero
            controller.moveHand(to: simd_mix(start, target, SIMD3(repeating: min(Float(frame) / Float(way), 1))) + shake)
            controller.step(deltaTime: 1.0 / 90, headTransform: head(Float(max(frame - way, 0)) / 90))
            each()
        }
    }

    private func drag(_ controller: SpatialTurntableController, _ id: String, to target: SIMD3<Float>, hold: Float, _ each: () -> Void = {}) {
        drag(controller, id, to: target, hold: hold, head: { _ in self.head() }, each)
    }

    private func homes(_ controller: SpatialTurntableController, but id: String) -> [String: SIMD3<Float>] {
        controller.windows.reduce(into: [:]) { if $1.agentID != id { $0[$1.agentID] = $1.localPosition } }
    }

    private let three: [String: SIMD3<Float>] = {
        let level = SIMD3<Float>(0, 1.4 + ImmersiveRowSetting.height.defaultValue, 0)
        func place(_ right: Float, _ up: Float) -> SIMD3<Float> {
            level + SpatialTurntableController.arcPosition(azimuth: right * .pi / 180, radius: 1.55, height: up)
        }
        return ["a": place(-13, 0), "b": place(13, 0), "c": place(38, 0), "far": place(120, 0), "held": place(0, 0.9)]
    }()

    /// Held still over a row, a window gets room in it; moved on, the room closes; held again and let go,
    /// it stays.
    func testAWindowHeldStillGetsRoomInTheRow() {
        let controller = workspace(three), before = homes(controller, but: "held"), between = place(0, distance: 1.5), row = ["a", "held", "b", "c"]
        controller.holdTime = 4
        drag(controller, "held", to: between, hold: 3.8)
        XCTAssertNil(controller.hold?.openedAt, "The room opened too soon")
        XCTAssertFalse(covering(controller, row).isEmpty)
        drag(controller, "held", to: between, hold: 1.5)
        XCTAssertNotNil(controller.hold?.openedAt, "A tremor kept the room from opening")
        XCTAssertEqual(covering(controller, row), [], "There is not room for it")
        XCTAssertEqual(order(controller, row), row)
        XCTAssertEqual(homes(controller, but: "held"), before, "Own places changed before it was let go")
        XCTAssertEqual(drawn(controller, "far"), before["far"], "One that was not in the way moved")

        // On to somewhere else: the room closes and everything goes back.
        drag(controller, "held", to: place(0, 0.9, distance: 1.5), hold: 2)
        XCTAssertNil(controller.hold?.openedAt)
        for (id, home) in before { XCTAssertLessThan(simd_distance(drawn(controller, id), home), 1e-3, "\(id) did not go back") }

        // Again, and let go a little off.
        drag(controller, "held", to: between, hold: 5.5)
        XCTAssertNotNil(controller.hold?.openedAt)
        let opened = row.dropFirst(2).map { drawn(controller, $0) } + [drawn(controller, "a")]
        let place = controller.hold!.openedAt!
        _ = controller.takeLayoutChange()
        drag(controller, "held", to: between + SIMD3(0.05, 0.02, 0), hold: 0)
        controller.endHandMoves()
        settle(controller)
        XCTAssertTrue(controller.takeLayoutChange(), "The new places are not saved")
        XCTAssertEqual(covering(controller, row), [])
        XCTAssertLessThan(simd_distance(home(controller, "held"), place), 1e-3, "It is not where the room opened for it")
        for (id, was) in zip(row.dropFirst(2) + ["a"], opened) {
            XCTAssertLessThan(simd_distance(home(controller, id), was), 0.02, "\(id) moved as it was let go")
        }
        for id in three.keys { XCTAssertLessThan(simd_distance(drawn(controller, id), home(controller, id)), 1e-3, "\(id) is only there for now") }
        XCTAssertEqual(home(controller, "far"), before["far"])
    }

    /// Nothing moves for a window that fits, nor for one held where there is no row.
    func testAWindowThatFitsMovesNothing() {
        let controller = workspace(three), before = homes(controller, but: "held")
        for target in [place(75), place(0, -1)] {
            drag(controller, "held", to: target, hold: 5.5)
            XCTAssertNotNil(controller.hold?.openedAt)
            for (id, home) in before { XCTAssertLessThan(simd_distance(drawn(controller, id), home), 1e-4, "\(id) moved") }
        }
        controller.endHandMoves()
        settle(controller)
        XCTAssertEqual(homes(controller, but: "held"), before)
    }

    /// Let go farther off than that, even before the next frame, or resized, it opens nothing for good. A
    /// head that turns does not count as the hand moving.
    func testWhatEndsTheRoom() {
        let controller = workspace(three), before = homes(controller, but: "held"), between = place(0, distance: 1.5)
        drag(controller, "held", to: between, hold: 5, head: { self.head(turned: 25 * sin($0)) })
        XCTAssertNotNil(controller.hold?.openedAt, "The head turning started the wait again")
        controller.moveHand(to: between + SIMD3(0, 0.14, 0))
        controller.endHandMoves()
        settle(controller)
        XCTAssertNil(controller.hold?.openedAt)
        XCTAssertEqual(homes(controller, but: "held"), before)

        drag(controller, "held", to: between, hold: 5)
        XCTAssertNotNil(controller.hold?.openedAt)
        controller.endHandMoves(committingSpace: false)
        settle(controller)
        XCTAssertNil(controller.hold?.openedAt)
        XCTAssertEqual(homes(controller, but: "held"), before, "Cancellation made the room permanent")

        controller.beginResize(agentID: "held", corner: .bottomTrailing, at: drawn(controller, "held"))
        settle(controller, seconds: 6)
        XCTAssertNil(controller.hold?.openedAt, "Resizing opened room")
        controller.endHandMoves()

        // Two fists close the room, and the turntable is theirs.
        drag(controller, "held", to: between, hold: 5)
        XCTAssertNotNil(controller.hold?.openedAt)
        controller.beginTwoHandGrab(headTransform: head())
        controller.step(deltaTime: 1.0 / 90, headTransform: head())
        XCTAssertNil(controller.hold?.openedAt)
        controller.endHandMoves()
        controller.endTwoHandGrab()
        settle(controller)
        for (id, home) in before { XCTAssertLessThan(simd_distance(self.home(controller, id), home), 2e-3, "\(id)'s own place changed") }
    }

    func testOpeningWhilePulledInDoesNotSaveGeneratedOverlaps() {
        let controller = workspace(six)
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.6)
        controller.endTwoHandGrab()
        settle(controller)
        XCTAssertEqual(covering(controller, row), [])
        let overlaps = controller.overlaps

        controller.syncOpenWindows(agentIDs: six.keys.sorted() + ["new"], headTransform: head())
        settle(controller)

        XCTAssertEqual(controller.overlaps, overlaps)
        XCTAssertEqual(covering(controller, row + ["new"]), [])
    }

    func testDroppingInAnOpenSpaceWhilePulledInKeepsItsPreview() {
        let controller = workspace(six, scaling: false)
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.6)
        controller.endTwoHandGrab()
        settle(controller)

        let middle = (azimuth(drawn(controller, "a2")) + azimuth(drawn(controller, "a3"))) / 2 / degree
        let between = place(middle, distance: away(controller, "a2"))
        drag(controller, "b0", to: between, hold: 6)
        XCTAssertNotNil(controller.hold?.openedAt)
        let preview = Dictionary(uniqueKeysWithValues: row.map { ($0, drawn(controller, $0)) })
        controller.endHandMoves()
        settle(controller)

        for id in row {
            XCTAssertLessThan(simd_distance(drawn(controller, id), preview[id]!), 0.02, "\(id) shifted after the drop")
        }
        XCTAssertEqual(covering(controller, row + ["b0"]), [])
    }

    func testMakingRoomDoesNotSavePullInAngles() {
        for opening in [false, true] {
            let controller = workspace(six)
            let ends = ["a0", "a5"]
            let original = ends.map { azimuth(home(controller, $0)) }
            controller.beginTwoHandGrab(headTransform: head())
            pull(controller, to: 0.5)
            controller.endTwoHandGrab()
            settle(controller)

            if opening {
                controller.syncOpenWindows(agentIDs: six.keys.sorted() + ["new"], headTransform: head())
            } else {
                let middle = (azimuth(drawn(controller, "a2")) + azimuth(drawn(controller, "a3"))) / 2 / degree
                drag(controller, "b0", to: place(middle, distance: away(controller, "a2")), hold: 6)
                XCTAssertNotNil(controller.hold?.openedAt)
                controller.endHandMoves()
            }
            settle(controller)
            controller.beginTwoHandGrab(headTransform: head())
            pull(controller, to: 2)
            controller.endTwoHandGrab()
            settle(controller)

            for (id, angle) in zip(ends, original) {
                XCTAssertLessThan(abs(azimuth(home(controller, id)) - angle), 30 * degree, "\(id) kept its pull-in angle")
                XCTAssertLessThan(simd_distance(drawn(controller, id), home(controller, id)), 0.02)
            }
        }
    }

    func testOpeningWhilePulledInUsesSpareRoomBeforePushingOut() {
        let ids = ["left", "middle", "right"]
        let controller = workspace(["left": place(-28), "middle": place(0), "right": place(28)])
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.5)
        controller.endTwoHandGrab()
        let gaze = head() * simd_float4x4(simd_quatf(angle: -15 * degree, axis: SIMD3(1, 0, 0)))
        settle(controller, head: gaze)
        let middle = place(0, distance: 0)
        let radii = ids.map { simd_distance(home(controller, $0), middle) }

        controller.syncOpenWindows(agentIDs: ids + ["new"], headTransform: gaze)
        settle(controller, head: gaze)

        for (id, radius) in zip(ids, radii) {
            XCTAssertEqual(simd_distance(home(controller, id), middle), radius, accuracy: 1e-4, id)
        }
        XCTAssertEqual(covering(controller, ids + ["new"]).filter { $0.contains("new") }, [])
    }

    func testOpeningInFrontOfAFullRowLeavesTheNewWindowClear() {
        for tilt: Float in [0, -15] {
            let controller = workspace(six)
            controller.beginTwoHandGrab(headTransform: head())
            pull(controller, to: 0.12)
            controller.endTwoHandGrab()
            let gaze = head() * simd_float4x4(simd_quatf(angle: tilt * degree, axis: SIMD3(1, 0, 0)))
            settle(controller, head: gaze)

            controller.syncOpenWindows(agentIDs: six.keys.sorted() + ["new"], headTransform: gaze)
            settle(controller, head: gaze)

            let overlapping = covering(controller, row + ["new"]).filter { $0.contains("new") }
            XCTAssertEqual(overlapping, [], "\(tilt) degrees")
        }
    }

    func testOpeningInAFullRowDoesNotLeaveTheRowBehindAfterPushingOut() {
        let controller = workspace(six)
        let ends = ["a0", "a5"]
        let originalAngles = ends.map { azimuth(home(controller, $0)) }
        let level = place(0, distance: 0)
        let initialRadius = across(home(controller, "a0"))

        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.12)
        controller.endTwoHandGrab()
        settle(controller)
        controller.syncOpenWindows(agentIDs: six.keys.sorted() + ["new"], headTransform: head())
        settle(controller)

        let push = initialRadius / across(home(controller, "a0"))
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: push)
        settle(controller)
        controller.endTwoHandGrab()
        settle(controller)

        for (id, original) in zip(ends, originalAngles) {
            let turn = SpatialTurntableController.shortestAngleDelta(from: original, to: azimuth(home(controller, id)))
            XCTAssertLessThan(abs(turn), 30 * degree, "\(id) stayed behind after the push")
        }
    }

    /// Over a row that is full round the user, the turntable goes out until one more fits, and back if the
    /// room closes. Let go, it stays out, and the row comes no nearer until one is closed.
    func testAFullRowGoesOutForOneMore() {
        let controller = workspace(six)
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.12, seconds: 3)
        controller.endTwoHandGrab()
        settle(controller)
        let before = homes(controller, but: "b0"), ids = row + ["b1"]
        let were = Dictionary(uniqueKeysWithValues: ids.map { ($0, away(controller, $0)) })
        let beforeStanding = controller.spread(controller.standingRows())
        let middle = (azimuth(drawn(controller, "a2")) + azimuth(drawn(controller, "a3"))) / 2 / degree
        let between = place(middle, distance: away(controller, "a2"))
        var jump: Float = 0, last = Dictionary(uniqueKeysWithValues: ids.map { ($0, drawn(controller, $0)) })
        func watch() {
            for id in ids {
                jump = max(jump, simd_distance(drawn(controller, id), last[id]!))
                last[id] = drawn(controller, id)
            }
        }
        let joined = ["a0", "a1", "a2", "b0", "a3", "a4", "a5"]
        drag(controller, "b0", to: between, hold: 6, watch)
        XCTAssertNotNil(controller.hold?.openedAt)
        let scale = away(controller, "a2") / were["a2"]!
        print("The turntable went out to \(scale) times its size")
        XCTAssertGreaterThan(scale, 1.05)
        for id in row { XCTAssertEqual(away(controller, id) / were[id]!, scale, accuracy: 0.03, "\(id) did not go out as far") }
        XCTAssertGreaterThan(away(controller, "b1"), were["b1"]! * 1.02, "The other row stayed")
        XCTAssertLessThan(jump, 0.06, "A window jumped")
        XCTAssertEqual(covering(controller, joined), [])
        XCTAssertEqual(order(controller, joined), joined)
        XCTAssertLessThan(simd_distance(home(controller, "b0"), between), 0.06, "It left the hand")
        XCTAssertEqual(homes(controller, but: "b0"), before)

        drag(controller, "b0", to: place(middle, 0.9, distance: 0.9), hold: 2, watch)
        // The lifted panel changes what its neighbours can see, so peeks can differ from
        // before the drag. The standing radii and real places must return exactly.
        let restored = controller.spread(controller.standingRows())
        let level = place(0, distance: 0)
        for id in ids {
            XCTAssertEqual(
                simd_distance(restored[id]!.localPosition, level),
                simd_distance(beforeStanding[id]!.localPosition, level), accuracy: 1e-3, "\(id) did not go back"
            )
        }
        XCTAssertEqual(homes(controller, but: "b0"), before)

        drag(controller, "b0", to: between, hold: 6)
        controller.endHandMoves()
        settle(controller)
        XCTAssertEqual(covering(controller, joined), [])
        XCTAssertEqual(order(controller, joined), joined)
        XCTAssertEqual(away(controller, "a2") / were["a2"]!, scale, accuracy: 0.03)
        for id in row {
            let near = across(home(controller, id)) / across(before[id]!)
            let above = across(home(controller, "b1")) / across(before["b1"]!)
            XCTAssertEqual(near, above, accuracy: 0.001, "\(id) saved its temporary distance")
        }
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 2)
        settle(controller)
        let upperRatio = across(home(controller, "b1")) / across(before["b1"]!)
        for id in row {
            let ratio = across(home(controller, id)) / across(before[id]!)
            XCTAssertEqual(ratio, upperRatio, accuracy: 0.002, "\(id) pushed farther out than the other row")
        }
        pull(controller, from: 2, to: 1)
        settle(controller)
        controller.endTwoHandGrab()
        settle(controller)
        // The other row has room yet, so the pull goes on for it alone.
        let full = away(controller, "a2"), other = away(controller, "b1")
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.85)
        controller.endTwoHandGrab()
        settle(controller)
        XCTAssertEqual(away(controller, "a2"), full, accuracy: 0.03, "The full row came nearer")
        XCTAssertLessThan(away(controller, "b1"), other - 0.01)
        controller.syncOpenWindows(agentIDs: controller.windows.map(\.agentID).filter { $0 != "a5" }, headTransform: head())
        settle(controller)
        XCTAssertLessThan(away(controller, "a2"), full - 0.03, "Closing one did not let the row come nearer")
    }

    // MARK: - Zoom as a Cylinder

    /// Three rows the user put at different heights and distances: one with windows a little above and
    /// below the level, one above it and one below.
    private let stacked: [String: SIMD3<Float>] = {
        let level = SIMD3<Float>(0, 1.4 + ImmersiveRowSetting.height.defaultValue, 0)
        func place(_ right: Float, _ up: Float, _ radius: Float) -> SIMD3<Float> {
            level + SpatialTurntableController.arcPosition(azimuth: right * .pi / 180, radius: radius, height: up)
        }
        return [
            "l0": place(-50, -0.12, 1.3), "l1": place(-18, 0.04, 1.55), "l2": place(15, 0.12, 1.8), "l3": place(48, -0.04, 1.45),
            "u0": place(-32, 0.55, 1.6), "u1": place(0, 0.55, 1.4), "u2": place(33, 0.55, 1.7),
            "d0": place(-22, -0.55, 1.5), "d1": place(24, -0.55, 1.75),
        ]
    }()

    /// What a zoom must leave as it was: every window's own height, where each stands in height before
    /// any Depth, and which windows share a row.
    @MainActor
    private final class ZoomWatch {
        let heights: [String: Float]
        let rows: Set<Set<String>>
        var savedDrift: Float = 0
        var standingDrift: Float = 0
        var regrouped = 0
        var regroupings: Set<Set<Set<String>>> = []

        init(_ controller: SpatialTurntableController) {
            heights = Dictionary(uniqueKeysWithValues: controller.windows.map { ($0.agentID, $0.localPosition.y) })
            rows = Set(controller.rows().map(\.agentIDs))
        }

        func callAsFunction(_ controller: SpatialTurntableController) {
            let standing = controller.spread(controller.standingRows())
            for window in controller.windows {
                let height = heights[window.agentID]!
                savedDrift = max(savedDrift, abs(window.localPosition.y - height))
                standingDrift = max(standingDrift, abs((standing[window.agentID]?.localPosition.y ?? window.localPosition.y) - height))
            }
            let now = Set(controller.rows().map(\.agentIDs))
            if now != rows {
                regrouped += 1
                regroupings.insert(now)
            }
        }

        func check(_ stage: String, file: StaticString = #filePath, line: UInt = #line) {
            print("Cylinder zoom, \(stage): saved height drift \(savedDrift) m, standing height drift \(standingDrift) m, "
                  + "frames with other rows \(regrouped) \(regroupings.map { $0.map { $0.sorted() }.sorted { $0[0] < $1[0] } })")
            XCTAssertLessThan(savedDrift, 1e-4, "\(stage): a window's own height moved", file: file, line: line)
            XCTAssertLessThan(standingDrift, 1e-3, "\(stage): a window stood at another height", file: file, line: line)
            XCTAssertEqual(regrouped, 0, "\(stage): the rows changed", file: file, line: line)
        }
    }

    /// The horizontal offset of each window's own place from the middle of the level.
    private func homesAcross(_ controller: SpatialTurntableController) -> [String: SIMD2<Float>] {
        let level = place(0, distance: 0)
        return Dictionary(uniqueKeysWithValues: controller.windows.map {
            ($0.agentID, SIMD2($0.localPosition.x - level.x, $0.localPosition.z - level.z))
        })
    }

    /// Zooming in and out, by the fists and by what coasts on after them, changes only how far round
    /// the user each window is: every height, so every gap between rows, stays as the user put it, the
    /// rows stay the same rows, and at the nearest the turntable goes, the proportions come back.
    func testZoomKeepsEveryHeightAndRow() throws {
        let controller = workspace(stacked)
        let start = homesAcross(controller), watch = ZoomWatch(controller)
        XCTAssertEqual(controller.rows().count, 3, "Three rows to begin with")

        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.5) { watch(controller) }
        controller.endTwoHandGrab()
        for _ in 0..<270 { controller.step(deltaTime: 1.0 / 90, headTransform: head()); watch(controller) }
        watch.check("pulled in and let go")

        // As near as it goes, and past that.
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 0.05, seconds: 3) { watch(controller) }
        controller.endTwoHandGrab()
        for _ in 0..<450 { controller.step(deltaTime: 1.0 / 90, headTransform: head()); watch(controller) }
        watch.check("pulled in as far as it goes")
        XCTAssertFalse(controller.isTurntableManipulated)
        let limit = homesAcross(controller)
        let ratios = start.map { id, offset in simd_length(limit[id]!) / simd_length(offset) }
        print("Cylinder zoom, at the limit: horizontal ratios from \(ratios.min()!) to \(ratios.max()!)")
        XCTAssertLessThan(ratios.max()! - ratios.min()!, 1e-3 * ratios.max()!, "Windows came in by different amounts")
        for (id, offset) in start {
            let turn = SpatialTurntableController.shortestAngleDelta(
                from: atan2(offset.x, -offset.y), to: atan2(limit[id]!.x, -limit[id]!.y)
            )
            XCTAssertEqual(turn, 0, accuracy: 1e-3, "\(id) went round")
        }

        // Back out by as much, and everything is where it was put.
        let ratio = ratios.reduce(0, +) / Float(ratios.count)
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 1 / ratio, seconds: 3) { watch(controller) }
        // Held there until the turntable stops, so nothing coasts on past it.
        for _ in 0..<90 { controller.step(deltaTime: 1.0 / 90, headTransform: head()); watch(controller) }
        controller.endTwoHandGrab()
        for _ in 0..<270 { controller.step(deltaTime: 1.0 / 90, headTransform: head()); watch(controller) }
        watch.check("back out")
        for (id, offset) in homesAcross(controller) {
            XCTAssertLessThan(simd_distance(offset, start[id]!), 2e-3, "\(id) did not come back")
        }

        // Farther out than it was, the rows stay apart.
        controller.beginTwoHandGrab(headTransform: head())
        pull(controller, to: 2.2, seconds: 3) { watch(controller) }
        for _ in 0..<90 { controller.step(deltaTime: 1.0 / 90, headTransform: head()); watch(controller) }
        controller.endTwoHandGrab()
        for _ in 0..<270 { controller.step(deltaTime: 1.0 / 90, headTransform: head()); watch(controller) }
        watch.check("pushed out")
        let out = homesAcross(controller)
        for (id, offset) in start {
            XCTAssertEqual(simd_length(out[id]!) / simd_length(offset), 2.2, accuracy: 0.01, "\(id) went out by another amount")
        }
    }

    /// With no row at the level, a zoom alone, with the fists neither raised nor lowered, leaves every
    /// row at its height once they let go: only a lift pages the rows.
    func testAZoomAloneLeavesRowsOffTheLevelWhereTheyAre() {
        let controller = workspace(stacked.mapValues { $0 + SIMD3(0, 0.2, 0) })
        let watch = ZoomWatch(controller)
        for to in [Float(0.7), 1.3] {
            controller.beginTwoHandGrab(headTransform: head())
            pull(controller, to: to) { watch(controller) }
            controller.endTwoHandGrab()
            for _ in 0..<270 { controller.step(deltaTime: 1.0 / 90, headTransform: head()); watch(controller) }
            XCTAssertFalse(controller.isTurntableManipulated)
        }
        watch.check("zoomed with no row at the level")
    }

    /// A quick zoom let go at speed coasts on, in and out, with every height and row as it was.
    func testAZoomThatCoastsKeepsEveryHeightAndRow() {
        let controller = workspace(stacked)
        let watch = ZoomWatch(controller)
        for to in [Float(0.6), 1.8, 0.4] {
            controller.beginTwoHandGrab(headTransform: head())
            pull(controller, to: to, seconds: 0.25) { watch(controller) }
            controller.endTwoHandGrab()
            for _ in 0..<450 { controller.step(deltaTime: 1.0 / 90, headTransform: head()); watch(controller) }
            XCTAssertFalse(controller.isTurntableManipulated)
        }
        watch.check("coasting")
    }

    /// Lifting with the fists as they zoom still takes every row up or down together, and the next row
    /// comes to the level once they let go: the gaps between the rows stay as they were.
    func testLiftingAsTheFistsZoomKeepsTheGapsBetweenRows() throws {
        let controller = workspace(stacked)
        let before = controller.windows.reduce(into: [String: Float]()) { $0[$1.agentID] = $1.localPosition.y }
        let rows = Set(controller.rows().map(\.agentIDs))
        let upper = try XCTUnwrap(controller.rows().last)
        controller.beginTwoHandGrab(headTransform: head())
        let frames = 135
        for frame in 0...(frames + 45) {
            let share = Float(min(frame, frames)) / Float(frames)
            controller.updateTwoHandGrab(rotation: 0, separationScale: exp(share * log(0.7)), lift: -0.55 * share, headTransform: head())
            controller.step(deltaTime: 1.0 / 90, headTransform: head())
        }
        controller.endTwoHandGrab()
        settle(controller, seconds: 5)
        XCTAssertFalse(controller.isTurntableManipulated)
        XCTAssertEqual(Set(controller.rows().map(\.agentIDs)), rows, "The rows changed")
        let level = place(0, distance: 0).y
        let landed = try XCTUnwrap(controller.rows().first { $0.agentIDs == upper.agentIDs })
        XCTAssertEqual(landed.height, level, accuracy: 0.01, "The upper row did not come to the level")
        let rise = controller.window(for: "u1")!.localPosition.y - before["u1"]!
        var spacing: Float = 0
        for window in controller.windows {
            spacing = max(spacing, abs(window.localPosition.y - before[window.agentID]! - rise))
        }
        print("Cylinder zoom, lifted: everything rose \(rise) m, heights apart by up to \(spacing) m more or less")
        XCTAssertLessThan(spacing, 1e-4, "The gaps between rows changed")
    }

    /// Everything the trace reads at one moment: the turntable, the level and paging, the rows, and each
    /// window's own place, height in the room, standing place before Depth and its row's stand-off.
    private func zoomTrace(_ stage: String, _ controller: SpatialTurntableController, head: simd_float4x4) {
        func list(_ v: SIMD3<Float>) -> [Double] { [Double(v.x), Double(v.y), Double(v.z)] }
        let standing = controller.standingRows(), shown = controller.spread(standing)
        var windows: [String: Any] = [:]
        for window in controller.windows {
            let row = standing.first { $0.circle.windows.contains { $0.agentID == window.agentID } }
            windows[window.agentID] = [
                "own": list(window.localPosition), "worldY": Double(controller.worldPosition(for: window).y),
                "standing": list(shown[window.agentID]?.localPosition ?? window.localPosition),
                "standOff": Double(row?.multiplier ?? 1),
            ]
        }
        let record: [String: Any] = [
            "stage": stage, "head": list(SIMD3(head.columns.3.x, head.columns.3.y, head.columns.3.z)),
            "origin": list(controller.turntableOrigin), "levelMiddle": list(controller.levelMiddle),
            "paging": controller.paging != nil, "rows": controller.rows().map { $0.agentIDs.sorted() },
            "nearestPull": Double(controller.nearestPull()), "windows": windows,
        ]
        let data = try! JSONSerialization.data(withJSONObject: record, options: .sortedKeys)
        print("ZOOMTRACE " + String(decoding: data, as: UTF8.self))
    }

    /// The user pulls the rows in, steps back, spins the row in front while their head drifts aside, steps
    /// back to where they were and pushes the rows out again by as much. Without the spin, that is a pure
    /// zoom and its inverse about a moved head. With it, the spin turns one whole row and nothing else, and
    /// every row comes back whole: the same windows, the same distances between them and the same heights.
    func testWalkingSpinningAndZoomingLeaveEveryRowWhole() throws {
        let home = head(), back = head(at: eye + SIMD3(0, -0.05, 0.35)), aside = head(at: eye + SIMD3(0.1, -0.05, 0.35))
        for spins in [false, true] {
            let name = spins ? "spun" : "control"
            let controller = workspace(stacked)
            let rows = Set(controller.rows().map(\.agentIDs))
            let start = Dictionary(uniqueKeysWithValues: controller.windows.map { ($0.agentID, $0.localPosition) })
            zoomTrace("\(name): start", controller, head: home)
            func grab(_ from: simd_float4x4, to: simd_float4x4, seconds: Float, rotation: Float = 0, scale: Float = 1, hold: Bool) {
                controller.beginTwoHandGrab(headTransform: from)
                let frames = Int(seconds * 90)
                for frame in 1...frames {
                    let share = Float(frame) / Float(frames)
                    let at = from.columns.3 + (to.columns.3 - from.columns.3) * share
                    var now = from
                    now.columns.3 = at
                    controller.updateTwoHandGrab(rotation: rotation * share, separationScale: exp(log(scale) * share), headTransform: now)
                    controller.step(deltaTime: 1.0 / 90, headTransform: now)
                }
                if hold { settle(controller, seconds: 1, head: to) }
                controller.endTwoHandGrab()
                settle(controller, seconds: 6, head: to)
            }
            grab(home, to: home, seconds: 2, scale: 0.5, hold: true)
            zoomTrace("\(name): pulled in", controller, head: home)
            settle(controller, seconds: 1, head: back)
            zoomTrace("\(name): stepped back", controller, head: back)
            let beforeSpin = Dictionary(uniqueKeysWithValues: controller.windows.map { ($0.agentID, $0.localPosition) })
            if spins {
                // Let go while still turning, so the row coasts on.
                grab(back, to: aside, seconds: 0.5, rotation: 0.6, hold: false)
            } else {
                settle(controller, seconds: 1, head: aside)
            }
            zoomTrace("\(name): spun", controller, head: aside)
            let turned = Set(controller.windows.filter { window in
                let was = beforeSpin[window.agentID]!, now = window.localPosition
                return hypot(now.x - was.x, now.z - was.z) > 1e-4
            }.map(\.agentID))
            settle(controller, seconds: 1, head: home)
            zoomTrace("\(name): stepped forward", controller, head: home)
            grab(home, to: home, seconds: 2, scale: 2, hold: true)
            zoomTrace("\(name): pushed out", controller, head: home)

            let end = Dictionary(uniqueKeysWithValues: controller.windows.map { ($0.agentID, $0.localPosition) })
            let standing = controller.spread(controller.standingRows())
            let standsAside = controller.windows.map { simd_distance(standing[$0.agentID]?.localPosition ?? $0.localPosition, $0.localPosition) }.max()!
            var rowChange: Float = 0, heightChange: Float = 0, anyChange: Float = 0
            for a in start.keys {
                for b in start.keys where a < b {
                    let was = start[a]! - start[b]!, now = end[a]! - end[b]!
                    heightChange = max(heightChange, abs(now.y - was.y))
                    anyChange = max(anyChange, simd_length(now - was))
                    if rows.contains(where: { $0.contains(a) && $0.contains(b) }) {
                        rowChange = max(rowChange, abs(simd_length(now) - simd_length(was)))
                    }
                }
            }
            print("ZOOMRESULT \(name): turned \(turned.sorted()), rows at the end \(controller.rows().map { $0.agentIDs.sorted() }), "
                  + "within-row change \(rowChange) m, height difference change \(heightChange) m, any pair change \(anyChange) m, "
                  + "drawn aside at the end \(standsAside) m")
            XCTAssertEqual(Set(controller.rows().map(\.agentIDs)), rows, "\(name): the rows changed")
            XCTAssertLessThan(heightChange, 1e-3, "\(name): heights moved apart or together")
            XCTAssertLessThan(rowChange, 2e-3, "\(name): a row did not come back whole")
            XCTAssertLessThan(standsAside, 2e-3, "\(name): a window still stands aside")
            if spins {
                XCTAssertTrue(rows.contains(turned), "The spin turned \(turned.sorted()), not one whole row")
            } else {
                XCTAssertEqual(turned, [], "Nothing was turned")
                XCTAssertLessThan(anyChange, 2e-3, "The zoom and its inverse did not put every window back")
            }
        }
    }
}
