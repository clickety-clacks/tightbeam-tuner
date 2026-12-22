import CoreGraphics
import Foundation
import RealityKit
import XCTest
import simd
@testable import TightbeamTunerVision

/// Every window in the Immersive Space is on the turntable: in the controller's list, its entity
/// a child of the turntable root, draggable by its bar, and turned with the ring whenever the
/// hand is not moving it. These walk every way a window is opened, moved, put down and closed.
@MainActor
final class VisionWindowStateTests: XCTestCase {

    func testChromeTargetsKeepContentAndAdjacentControlsClearAtMinimumWidth() {
        let ppm = CGFloat(ImmersiveSpotlightHUD.pointsPerMeter)
        let gap = CGFloat(ChatWindowControlLayout.controlGap) * ppm
        let buttonX = CGFloat(ChatWindowControlLayout.barWidth / 2 + ChatWindowControlLayout.buttonOffset) * ppm
        let radius: CGFloat = 28
        let content = CGRect(x: -180, y: -420, width: 360, height: 420)
        let close = ChatWindowControlLayout.closeTarget.offsetBy(dx: -buttonX, dy: gap)
        let bar = ChatWindowControlLayout.barTarget.offsetBy(dx: 0, dy: gap)
        let reload = ChatWindowControlLayout.reloadTarget.offsetBy(dx: buttonX, dy: gap)
        XCTAssertFalse(close.intersects(bar))
        XCTAssertFalse(bar.intersects(reload))
        XCTAssertFalse(close.intersects(content))
        XCTAssertFalse(bar.intersects(content))
        XCTAssertGreaterThan(gap + ChatWindowControlLayout.reloadContentEdge, 0)
        XCTAssertGreaterThan(bar.width * bar.height, 0.13 * 0.04 * ppm * ppm)
        XCTAssertGreaterThan(close.width * close.height, 40 * 40)

        for corner in [ChatResizeCorner.bottomLeading, .bottomTrailing] {
            let origin = CGFloat(corner.outward) * (180 - radius)
            let targets = ChatWindowControlLayout.resizeTargetRects(corner, radius: radius).map {
                $0.offsetBy(dx: origin, dy: -radius)
            }
            for target in targets {
                for neighbor in [close, bar, reload] { XCTAssertFalse(target.intersects(neighbor)) }
            }
            XCTAssertFalse(targets[0].intersects(content.insetBy(dx: 0.01, dy: 0.01)))
            XCTAssertFalse(targets[1].intersects(content.insetBy(dx: 0.01, dy: 0.01)))
            let cornerCutout = targets[2].offsetBy(dx: -origin, dy: radius)
            let nearest = min(abs(cornerCutout.minX), abs(cornerCutout.maxX))
            XCTAssertGreaterThan(hypot(nearest, cornerCutout.minY), radius)
        }

        let menu = ImmersiveSpotlightHUD.menuTarget
        XCTAssertGreaterThan(menu.minX, -ImmersiveSpotlightHUD.fieldHeight / 2 - ImmersiveSpotlightHUD.spacing)
        XCTAssertGreaterThanOrEqual(menu.minY, -ImmersiveSpotlightHUD.fieldHeight / 2)
        XCTAssertGreaterThan(menu.width * menu.height, pow(ImmersiveSpotlightHUD.fieldHeight, 2))
    }

    // MARK: - Fixtures

    private func head(_ position: SIMD3<Float>, yaw: Float = 0) -> simd_float4x4 {
        var matrix = simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0)))
        matrix.columns.3 = SIMD4(position, 1)
        return matrix
    }

    private let startHead = simd_float4x4(1).withTranslation(SIMD3(0, 1.4, 0))

    private func settle(_ controller: SpatialTurntableController, seconds: Float = 3, head: simd_float4x4) {
        for _ in 0..<Int(seconds * 90) {
            controller.step(deltaTime: 1.0 / 90, headTransform: head)
        }
    }

    /// A window's entity as the Immersive Space makes it, as far as being on the turntable and
    /// draggable goes: a container with the standard window bar.
    private func makeContainer(_ window: SpatialChatWindow) -> Entity {
        let container = Entity()
        container.name = "chat-panel-\(window.agentID)"
        container.addChild(TurntableWindowEntities.makeGrabHandle(
            name: "chat-grab-handle-\(window.agentID)", width: 0.12, height: 0.012,
            role: .chatWindow(agentID: window.agentID)
        ))
        return container
    }

    private func world(_ controller: SpatialTurntableController, _ agentID: String) throws -> SIMD3<Float> {
        controller.worldPosition(for: try XCTUnwrap(controller.window(for: agentID)))
    }

    /// Where the hand would carry a window to: `ahead` meters in front of `head`.
    private func handPoint(_ head: simd_float4x4, ahead: Float = 0.9, side: Float = 0) -> SIMD3<Float> {
        let point = head * SIMD4(side, -0.1, -ahead, 1)
        return SIMD3(point.x, point.y, point.z)
    }

    /// Every open window is in the list, has its entity under the turntable root with a bar to
    /// drag it by, and sits where the controller has it; no entity outlives its window.
    private func assertAllOnTurntable(
        _ controller: SpatialTurntableController, _ entities: TurntableWindowEntities,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        entities.sync(with: controller.windows, make: makeContainer)
        entities.apply(controller)
        XCTAssertEqual(Set(entities.containers.keys), Set(controller.windows.map(\.agentID)), file: file, line: line)
        for window in controller.windows {
            guard let container = entities.containers[window.agentID] else {
                XCTFail("\(window.agentID) has no entity", file: file, line: line)
                continue
            }
            XCTAssertTrue(container.parent === entities.root, "\(window.agentID) is off the turntable", file: file, line: line)
            XCTAssertNotNil(entities.dragHandle(of: window.agentID), "\(window.agentID) has no bar", file: file, line: line)
            // Drawn where the layout model draws it, which springs toward where it is.
            let drawn = controller.drawnWindow(window)
            XCTAssertEqual(simd_distance(container.position, drawn.localPosition), 0, accuracy: 1e-5, file: file, line: line)
            XCTAssertEqual(
                simd_distance(container.position(relativeTo: nil), controller.worldPosition(for: drawn)), 0,
                accuracy: 1e-4, file: file, line: line
            )
        }
    }

    /// Once nothing holds them, every window is resting, goes where it is dragged and stays
    /// there, and turns with its row, in the model and in the scene.
    private func assertAllRestingDraggableAndTurning(
        _ controller: SpatialTurntableController, _ entities: TurntableWindowEntities, head: simd_float4x4,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        assertAllOnTurntable(controller, entities, file: file, line: line)
        // Room is made for a window just opened before any is dragged.
        settle(controller, seconds: 1, head: head)
        for window in controller.windows {
            XCTAssertEqual(window.activity, .resting, "\(window.agentID) is still held", file: file, line: line)
        }
        for window in controller.windows {
            XCTAssertTrue(controller.beginDrag(agentID: window.agentID), file: file, line: line)
            controller.moveWindow(
                agentID: window.agentID,
                toLocalPosition: window.localPosition + SIMD3(0.07, 0.03, -0.05),
                headTransform: head
            )
            let dragged = try XCTUnwrap(controller.window(for: window.agentID)).localPosition
            controller.endHandMoves()
            settle(controller, seconds: 1, head: head)
            XCTAssertEqual(simd_distance(try XCTUnwrap(controller.window(for: window.agentID)).localPosition, dragged), 0,
                           accuracy: 1e-5, "\(window.agentID) did not stay where it was dragged", file: file, line: line)
        }
        settle(controller, head: head)
        let before = Dictionary(uniqueKeysWithValues: controller.windows.map { ($0.agentID, controller.worldPosition(for: $0)) })
        // A window hidden behind another is drawn peeking out beside it, and turns with it too.
        let drawnBefore = Dictionary(uniqueKeysWithValues: controller.windows.map {
            ($0.agentID, controller.worldPosition(for: controller.drawnWindow($0)))
        })
        let angle: Float = 0.4
        // Only the row at the level turns.
        let turning = controller.currentRow(eye: controller.localEyePoint(from: head))?.agentIDs ?? []
        XCTAssertEqual(turning.isEmpty, controller.windows.isEmpty, file: file, line: line)
        controller.applyManualTurntableDelta(angle, headTransform: head)
        settle(controller, head: head)
        entities.apply(controller)
        let pivot = SIMD3<Float>(head.columns.3.x, 0, head.columns.3.z)
        let turn = simd_quatf(angle: angle, axis: SIMD3(0, 1, 0))
        for window in controller.windows {
            let turn = turning.contains(window.agentID) ? turn : simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
            let expected = pivot + turn.act(try XCTUnwrap(before[window.agentID]) - pivot)
            XCTAssertEqual(simd_distance(controller.worldPosition(for: window), expected), 0, accuracy: 1e-4,
                           "\(window.agentID) did not turn with its row", file: file, line: line)
            // Windows of two rows may cover each other differently now, and peek elsewhere.
            guard turning.count == controller.windows.count else { continue }
            let container = try XCTUnwrap(entities.containers[window.agentID])
            let expectedDrawn = pivot + turn.act(try XCTUnwrap(drawnBefore[window.agentID]) - pivot)
            XCTAssertEqual(simd_distance(container.position(relativeTo: nil), expectedDrawn), 0, accuracy: 0.02,
                           "\(window.agentID) was not drawn turning with the turntable", file: file, line: line)
        }
    }

    private func openWorkspace(_ agentIDs: [String]) -> (SpatialTurntableController, TurntableWindowEntities) {
        let controller = SpatialTurntableController()
        let entities = TurntableWindowEntities()
        controller.arrangeAroundHead(agentIDs: agentIDs, headTransform: startHead)
        entities.sync(with: controller.windows, make: makeContainer)
        entities.apply(controller)
        return (controller, entities)
    }

    private func pickUp(_ controller: SpatialTurntableController, _ agentID: String, head: simd_float4x4) throws {
        let start = try world(controller, agentID)
        XCTAssertTrue(controller.beginCarry(
            agentID: agentID, flagSize: CGSize(width: 0.12, height: 0.03),
            grabOffset: .zero, hand: start
        ))
        // The hand brings it round in front.
        for step in 1...30 {
            let t = Float(step) / 30
            controller.moveCarry(agentID: agentID, hand: start + (handPoint(head) - start) * t)
            controller.step(deltaTime: 1.0 / 90)
        }
    }

    // MARK: - The Reported Window

    func testIndicatorCarryUsesTheDestinationRowsMeanHomeRadius() throws {
        let (controller, entities) = openWorkspace(["carry", "left", "right", "back", "upper"])
        let eye = controller.layoutEye
        for (id, offset) in [
            ("carry", SIMD3<Float>(-2.8, 0, 2.8)),
            ("left", SIMD3(-1, 0, 0)),
            ("right", SIMD3(2, 0, 0)),
            ("back", SIMD3(0, 0, 3.6)),
            ("upper", SIMD3(0, 0.9, -4)),
        ] {
            controller.moveWindow(agentID: id, toLocalPosition: eye + offset, headTransform: startHead)
        }
        settle(controller, head: startHead)
        let original = try XCTUnwrap(controller.window(for: "carry")).pose
        let hand = controller.turntableOrigin + eye + SIMD3<Float>(0.3, 0, -0.4)
        let flag = CGSize(width: 0.12, height: 0.03)
        let radius: Float = (1 + 2 + 3.6) / 3
        let destination = eye + SIMD3<Float>(0.6 * radius, 0, -0.8 * radius)
        for cancel in [true, false] {
            XCTAssertTrue(controller.beginCarry(agentID: "carry", flagSize: flag, grabOffset: .zero, hand: hand))
            settle(controller, head: startHead)
            let carried = try XCTUnwrap(controller.window(for: "carry"))
            XCTAssertEqual(carried.activity.carry?.morph.progress, 1)
            entities.apply(controller)
            let drawn = try XCTUnwrap(entities.containers["carry"]).position
            XCTAssertEqual(simd_distance(drawn, destination), 0, accuracy: 1e-3)
            if cancel {
                controller.cancelCarry(agentID: "carry")
                settle(controller, head: startHead)
                XCTAssertEqual(controller.window(for: "carry")?.pose, original)
                XCTAssertEqual(controller.takeCarryOutcomes(), [.returned(agentID: "carry")])
            } else {
                controller.releaseCarry(agentID: "carry")
                settle(controller, head: startHead)
                let saved = try XCTUnwrap(controller.savedCustomPlacements["carry"])
                XCTAssertEqual(simd_distance(saved, destination), 0, accuracy: 1e-3)
                XCTAssertEqual(controller.takeCarryOutcomes(), [.placed(agentID: "carry")])
            }
        }
    }

    func testIndicatorCarryWithNoRowPeersUsesTheDefaultRadius() throws {
        let (controller, _) = openWorkspace(["a"])
        let hand = handPoint(startHead, ahead: 0.4)
        XCTAssertTrue(controller.beginCarry(agentID: "a", flagSize: CGSize(width: 0.12, height: 0.03), grabOffset: .zero, hand: hand))
        controller.releaseCarry(agentID: "a")
        settle(controller, head: startHead)
        let saved = try XCTUnwrap(controller.savedCustomPlacements["a"]) - controller.layoutEye
        XCTAssertEqual(hypot(saved.x, saved.z), SpatialTurntableController.defaultArcRadius, accuracy: 1e-3)
    }

    func testAWindowCarriedOutOfItsIndicatorAndPlacedDragsAndTurnsWithTheTurntable() throws {
        let (controller, entities) = openWorkspace(["a", "b", "c"])
        try pickUp(controller, "c", head: startHead)
        XCTAssertNotNil(controller.carriedWindow)
        controller.releaseCarry(agentID: "c", hand: handPoint(startHead))
        settle(controller, head: startHead)
        XCTAssertEqual(try world(controller, "c").x, handPoint(startHead).x, accuracy: 1e-3, "put down where let go")
        try assertAllRestingDraggableAndTurning(controller, entities, head: startHead)
    }

    func testAWindowWhoseIndicatorGoesAwayMidCarryIsPutDownAndStaysOnTheTurntable() throws {
        // Reported: the pinch on the indicator never opens or cancels, because the indicator was
        // taken out of the scene while it was held. The window used to stay pinned where the hand
        // left it, ignoring drags and turns.
        let (controller, entities) = openWorkspace(["a", "b", "c"])
        try pickUp(controller, "b", head: startHead)
        controller.indicatorsRemoved(["b"])
        settle(controller, head: startHead)
        // Finished growing along the hand's bearing at row distance, as on explicit release.
        let point = try world(controller, "b")
        XCTAssertEqual(point.x, handPoint(startHead).x, accuracy: 1e-3)
        XCTAssertEqual(point.y, handPoint(startHead).y, accuracy: 1e-3)
        XCTAssertEqual(point.z, -SpatialTurntableController.defaultArcRadius, accuracy: 1e-3)
        try assertAllRestingDraggableAndTurning(controller, entities, head: startHead)
    }

    func testDraggingAWindowStillWaitingOnAPinchTakesItOver() throws {
        let (controller, entities) = openWorkspace(["a", "b"])
        try pickUp(controller, "b", head: startHead)
        // The pinch's end is lost and nothing else ends it; the user drags the window by its bar.
        XCTAssertTrue(controller.beginDrag(agentID: "b"))
        XCTAssertNil(controller.carriedWindow)
        let target = try XCTUnwrap(controller.window(for: "b")).localPosition + SIMD3(0.3, 0.1, 0)
        controller.moveWindow(agentID: "b", toLocalPosition: target, headTransform: startHead)
        settle(controller, seconds: 1, head: startHead)
        XCTAssertEqual(simd_distance(try XCTUnwrap(controller.window(for: "b")).localPosition, target), 0, accuracy: 1e-5)
        controller.endHandMoves()
        try assertAllRestingDraggableAndTurning(controller, entities, head: startHead)
    }

    func testTwoFistsPutDownAWindowStillWaitingOnAPinchAndTurnIt() throws {
        let (controller, entities) = openWorkspace(["a", "b"])
        try pickUp(controller, "a", head: startHead)
        XCTAssertFalse(controller.isHoldingWindowByHand, "a carried window does not hold off the fists")
        controller.beginTwoHandGrab(headTransform: startHead)
        let before = try world(controller, "a")
        controller.updateTwoHandGrab(rotation: 0, separationScale: 1, headTransform: startHead)
        settle(controller, seconds: 1, head: startHead)
        XCTAssertEqual(controller.window(for: "a")?.activity, .resting)
        XCTAssertEqual(simd_distance(try world(controller, "a"), before), 0, accuracy: 1e-3, "put down where it is")
        controller.updateTwoHandGrab(rotation: 0.6, separationScale: 1, headTransform: startHead)
        settle(controller, head: startHead)
        controller.endTwoHandGrab()
        settle(controller, head: startHead)
        let pivot = SIMD3<Float>(0, 0, 0)
        let expected = pivot + simd_quatf(angle: 0.6, axis: SIMD3(0, 1, 0)).act(before - pivot), now = try world(controller, "a")
        // Over the floor: the row then comes to the level.
        XCTAssertEqual(hypot(now.x - expected.x, now.z - expected.z), 0, accuracy: 1e-3, "turned with the others")
        try assertAllRestingDraggableAndTurning(controller, entities, head: startHead)
    }

    func testTheIndicatorHoldingACarryStaysInTheSceneUntilThePinchEnds() throws {
        let (controller, _) = openWorkspace(["a", "b", "c"])
        try pickUp(controller, "b", head: startHead)
        // The window's old spot comes into view, so its indicator and another fade from the layout.
        XCTAssertEqual(controller.indicatorsToRemove(["a", "b"]), ["a"], "the pinch on b's indicator can still end")
        controller.releaseCarry(agentID: "b", hand: handPoint(startHead))
        XCTAssertEqual(Set(controller.indicatorsToRemove(["a", "b"])), ["a", "b"])
    }

    func testADragTheSystemCancelsLetsTheWindowGoWhereItIs() throws {
        let (controller, entities) = openWorkspace(["a", "b"])
        controller.beginDrag(agentID: "a")
        XCTAssertTrue(controller.isHoldingWindowByHand, "the fists wait while a bar is held")
        let target = try XCTUnwrap(controller.window(for: "a")).localPosition + SIMD3(0.2, 0, 0)
        controller.moveWindow(agentID: "a", toLocalPosition: target, headTransform: startHead)
        // No onEnded: the workspace sees the drag's state reset and lets go the same way.
        controller.endHandMoves()
        XCTAssertFalse(controller.isHoldingWindowByHand)
        XCTAssertEqual(simd_distance(try XCTUnwrap(controller.window(for: "a")).localPosition, target), 0, accuracy: 1e-5)
        try assertAllRestingDraggableAndTurning(controller, entities, head: startHead)
    }

    func testADragWhoseEndNeverArrivesIsLetGoByTheNextDrag() throws {
        let (controller, entities) = openWorkspace(["a", "b"])
        controller.beginDrag(agentID: "a")
        let target = try XCTUnwrap(controller.window(for: "a")).localPosition + SIMD3(0.2, 0, 0)
        controller.moveWindow(agentID: "a", toLocalPosition: target, headTransform: startHead)
        // The drag of a ends with no end reaching the workspace: a is still held.
        XCTAssertTrue(controller.isHoldingWindowByHand)
        // The next drag, of another window, puts a down where it was left.
        controller.beginDrag(agentID: "b")
        XCTAssertEqual(try XCTUnwrap(controller.window(for: "a")).activity, .resting)
        XCTAssertEqual(simd_distance(try XCTUnwrap(controller.window(for: "a")).localPosition, target), 0, accuracy: 1e-5)
        controller.endHandMoves()
        try assertAllRestingDraggableAndTurning(controller, entities, head: startHead)
    }

    func testAResizeWhoseEndNeverArrivesIsLetGoWhenAnotherDragEnds() throws {
        let (controller, entities) = openWorkspace(["a", "b"])
        controller.beginResize(agentID: "a")
        // Its end is lost. Any later drag's end (here the search field's, which holds no window)
        // lets go of every held window, so the fists can take the turntable again.
        controller.endHandMoves()
        XCTAssertFalse(controller.isHoldingWindowByHand)
        try assertAllRestingDraggableAndTurning(controller, entities, head: startHead)
    }

    func testAWindowOpenedWhileTheFistsHoldTheTurntableIsPushedWithTheOthers() throws {
        let (controller, entities) = openWorkspace(["a"])
        let level = controller.levelPoint(around: SIMD3(0, 1.4, 0))
        controller.beginTwoHandGrab(headTransform: startHead)
        controller.updateTwoHandGrab(rotation: 0, separationScale: 1.5, headTransform: startHead)
        settle(controller, seconds: 2, head: startHead)
        controller.syncOpenWindows(agentIDs: ["a", "new"], headTransform: startHead)
        let opened = try world(controller, "new")
        controller.step(deltaTime: 1.0 / 90)
        XCTAssertEqual(simd_distance(try world(controller, "new"), opened), 0, accuracy: 1e-3, "no jump as it joins")
        controller.updateTwoHandGrab(rotation: 0, separationScale: 1.0, headTransform: startHead)
        settle(controller, seconds: 2, head: startHead)
        func across(_ point: SIMD3<Float>) -> Float { hypot(point.x - level.x, point.z - level.z) }
        XCTAssertEqual(across(try world(controller, "new")), across(opened) / 1.5, accuracy: 1e-3, "pulled in with the others")
        XCTAssertEqual(try world(controller, "new").y, opened.y, accuracy: 1e-3, "pulled in at its own height")
        controller.endTwoHandGrab()
        settle(controller, head: startHead)
        try assertAllRestingDraggableAndTurning(controller, entities, head: startHead)
    }

    // MARK: - Every Path

    func testEveryWayAWindowIsOpenedMovedAndClosedEndsOnTheTurntable() throws {
        let (controller, entities) = openWorkspace(["a", "b", "browser-1"])
        var head = startHead
        assertAllOnTurntable(controller, entities)
        try assertAllRestingDraggableAndTurning(controller, entities, head: head)

        // Opening and closing windows, and one coming back to where it was dragged.
        controller.syncOpenWindows(agentIDs: ["a", "b", "browser-1", "c"], headTransform: head)
        assertAllOnTurntable(controller, entities)
        controller.syncOpenWindows(agentIDs: ["a", "browser-1", "c"], headTransform: head)
        assertAllOnTurntable(controller, entities)
        controller.syncOpenWindows(agentIDs: ["a", "browser-1", "c", "b"], headTransform: head)
        try assertAllRestingDraggableAndTurning(controller, entities, head: head)

        // A saved place from an earlier visit.
        let saved = controller.turntableWorldTransform.inverse * SIMD4(SIMD3<Float>(-1.2, 1.5, -0.4), 1)
        controller.moveWindow(agentID: "c", toLocalPosition: SIMD3(saved.x, saved.y, saved.z), headTransform: head)
        try assertAllRestingDraggableAndTurning(controller, entities, head: head)

        // Resizing by a corner.
        XCTAssertTrue(controller.beginResize(agentID: "a"))
        XCTAssertTrue(controller.isHoldingWindowByHand)
        assertAllOnTurntable(controller, entities)
        controller.endHandMoves()
        try assertAllRestingDraggableAndTurning(controller, entities, head: head)

        // Carried out of an indicator (or out of a fisting ring, which is the same pinch), and
        // cancelled back into it.
        try pickUp(controller, "browser-1", head: head)
        assertAllOnTurntable(controller, entities)
        controller.cancelCarry(agentID: "browser-1")
        settle(controller, head: head)
        try assertAllRestingDraggableAndTurning(controller, entities, head: head)

        // A window closed while it is carried, dragged or resized leaves with what it was doing.
        try pickUp(controller, "b", head: head)
        controller.syncOpenWindows(agentIDs: ["a", "browser-1", "c"], headTransform: head)
        XCTAssertNil(controller.carriedWindow)
        controller.beginDrag(agentID: "c")
        controller.syncOpenWindows(agentIDs: ["a", "browser-1"], headTransform: head)
        XCTAssertNil(controller.draggingWindowAgentID)
        controller.syncOpenWindows(agentIDs: ["a", "browser-1", "b", "c"], headTransform: head)
        try assertAllRestingDraggableAndTurning(controller, entities, head: head)

        // Swinging to the front after the user moves.
        head = self.head(SIMD3(0.5, 1.35, 0.3), yaw: 1.0)
        controller.focusWindow(agentID: "b", headTransform: head)
        settle(controller, head: head)
        try assertAllRestingDraggableAndTurning(controller, entities, head: head)

        // Two-fist turn, push and coast.
        controller.beginTwoHandGrab(headTransform: head)
        for step in 1...40 {
            controller.updateTwoHandGrab(rotation: Float(step) * 0.03, separationScale: 1 + Float(step) * 0.01, headTransform: head)
            controller.step(deltaTime: 1.0 / 90)
        }
        assertAllOnTurntable(controller, entities)
        controller.endTwoHandGrab()
        settle(controller, head: head)
        try assertAllRestingDraggableAndTurning(controller, entities, head: head)

        // Leaving the Immersive Space and coming back.
        controller.windows = []
        entities.removeAll()
        XCTAssertNil(controller.draggingWindowAgentID)
        controller.arrangeAroundHead(agentIDs: ["c", "a"], headTransform: head)
        try assertAllRestingDraggableAndTurning(controller, entities, head: head)
    }

    // MARK: - Randomized

    /// Deterministic random numbers, so a failure can be replayed from its seed.
    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    func testRandomSequencesNeverLeaveAWindowOffTheTurntable() throws {
        for seed: UInt64 in [1, 7, 42, 2026] {
            try runRandomSequence(seed: seed, operations: 500)
        }
    }

    private func runRandomSequence(seed: UInt64, operations: Int) throws {
        var rng = SeededGenerator(state: seed)
        let pool = ["a", "b", "c", "d", "browser-1", "browser-2"]
        let (controller, entities) = openWorkspace(["a", "b"])
        var head = startHead
        // What the test's hands are doing. One drag at a time holds a window by its bar or a corner.
        var held: String?
        // A window whose drag ended without its end reaching the workspace.
        var lost: String?
        var pinching: String?
        var grabbing = false
        var grabRotation: Float = 0

        func open() -> [String] { controller.windows.map(\.agentID) }
        func any() -> String? { open().randomElement(using: &rng) }
        func forget(_ closed: Set<String>) {
            if let id = held, closed.contains(id) { held = nil }
            if let id = lost, closed.contains(id) { lost = nil }
            if let id = pinching, closed.contains(id) { pinching = nil }
        }

        for operation in 0..<operations {
            let context = "seed \(seed), operation \(operation)"
            switch Int.random(in: 0..<18, using: &rng) {
            case 0:
                // Open and close windows.
                let next = pool.filter { _ in Bool.random(using: &rng) }
                forget(Set(open()).subtracting(next))
                controller.syncOpenWindows(agentIDs: next, headTransform: head)
            case 1, 4:
                if held == nil, let id = any() {
                    if Bool.random(using: &rng) { controller.beginDrag(agentID: id) } else { controller.beginResize(agentID: id) }
                    if pinching == id { pinching = nil }
                    held = id
                    lost = nil
                }
            case 2:
                if let id = held, let window = controller.window(for: id), window.activity == .dragging {
                    let offset = SIMD3<Float>(.random(in: -0.2...0.2, using: &rng), .random(in: -0.2...0.2, using: &rng), .random(in: -0.2...0.2, using: &rng))
                    controller.moveWindow(agentID: id, toLocalPosition: window.localPosition + offset, headTransform: head)
                }
            case 3:
                if held != nil { controller.endHandMoves(); held = nil; lost = nil }
            case 5:
                // The drag ends but its end never reaches the workspace.
                if let id = held { lost = id; held = nil }
            case 6:
                if pinching == nil, !grabbing, let id = any(), let window = controller.window(for: id) {
                    let began = controller.beginCarry(
                        agentID: id, flagSize: CGSize(width: 0.1, height: 0.03),
                        grabOffset: .zero, hand: controller.worldPosition(for: window)
                    )
                    if began { pinching = id }
                }
            case 7:
                if let id = pinching { controller.moveCarry(agentID: id, hand: handPoint(head, ahead: .random(in: 0.5...1.2, using: &rng), side: .random(in: -0.5...0.5, using: &rng))) }
            case 8:
                if let id = pinching { controller.releaseCarry(agentID: id, hand: handPoint(head)); pinching = nil }
            case 9:
                if let id = pinching { controller.cancelCarry(agentID: id); pinching = nil }
            case 10:
                // Indicators fade from the layout, some of them mid-pinch.
                let gone = open().filter { _ in Int.random(in: 0..<3, using: &rng) == 0 }
                controller.indicatorsRemoved(gone)
                if let id = pinching, gone.contains(id) { pinching = nil }
            case 11:
                if let id = any() { controller.focusWindow(agentID: id, headTransform: head) }
            case 12:
                controller.applyManualTurntableDelta(.random(in: -1...1, using: &rng), headTransform: head)
            case 13:
                // Two fists need both hands free of the bar and corners; a pinching hand is not a fist.
                if !grabbing, !controller.isHoldingWindowByHand {
                    controller.beginTwoHandGrab(headTransform: head)
                    pinching = nil
                    grabbing = true
                    grabRotation = 0
                }
            case 14:
                if grabbing {
                    grabRotation += .random(in: -0.3...0.3, using: &rng)
                    controller.updateTwoHandGrab(rotation: grabRotation, separationScale: .random(in: 0.6...1.6, using: &rng), headTransform: head)
                }
            case 15:
                if grabbing { controller.endTwoHandGrab(); grabbing = false }
            case 16:
                head = self.head(
                    SIMD3(.random(in: -1...1, using: &rng), .random(in: 1.2...1.6, using: &rng), .random(in: -1...1, using: &rng)),
                    yaw: .random(in: -.pi ... .pi, using: &rng)
                )
            default:
                if Int.random(in: 0..<20, using: &rng) == 0 {
                    // Leave the Immersive Space and come back.
                    if grabbing { controller.endTwoHandGrab(); grabbing = false }
                    controller.windows = []
                    entities.removeAll()
                    held = nil; lost = nil; pinching = nil
                    controller.arrangeAroundHead(agentIDs: Array(pool.prefix(Int.random(in: 0...pool.count, using: &rng))), headTransform: head)
                }
            }
            for _ in 0..<Int.random(in: 0...6, using: &rng) {
                controller.step(deltaTime: 1.0 / 90, headTransform: head)
            }

            // Always: on the turntable, at most one window held by hand, and held only by a hand
            // that is holding it or by a drag whose end was lost.
            assertAllOnTurntable(controller, entities)
            XCTAssertLessThanOrEqual(controller.windows.filter { $0.activity.isHeldByHand }.count, 1, context)
            for window in controller.windows {
                switch window.activity {
                case .resting: break
                case .dragging, .resizing:
                    XCTAssertTrue(held == window.agentID || lost == window.agentID, context)
                case .carried(let carry):
                    if carry.phase == .carrying { XCTAssertEqual(pinching, window.agentID, context) }
                }
            }
        }

        // Once every hand lets go and things settle, everything rests on the turntable.
        // A later drag lets go of a lost one; its own end lets go of it.
        if held != nil || lost != nil {
            if held == nil, let id = any() { controller.beginDrag(agentID: id) }
            controller.endHandMoves()
        }
        if let id = pinching { controller.releaseCarry(agentID: id) }
        if grabbing { controller.endTwoHandGrab() }
        settle(controller, head: head)
        try assertAllRestingDraggableAndTurning(controller, entities, head: head)
    }
}

private extension simd_float4x4 {
    func withTranslation(_ translation: SIMD3<Float>) -> simd_float4x4 {
        var matrix = self
        matrix.columns.3 = SIMD4(translation, 1)
        return matrix
    }
}
