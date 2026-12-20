import Lines3D
import RealityKit
import SwiftUI
import simd

/// A curve floating in the Immersive Space that the user shapes by moving the points of its
/// tangents. It isn't a window: it stays where it is in the room, has no off-screen indicator, and
/// no window makes way for it.
@MainActor
final class ImmersiveCurve {
    /// Holds the curve, its tangents and the buttons under them, facing the user.
    let root = Entity()

    private let line = LineEntity(curve: .bezier([]))
    private let buttons = Entity()
    private(set) var tangents: [TangentEntity] = []
    /// The tangent touched last, which the minus button removes.
    private var selected: TangentEntity?
    private var isPlaced = false
    private var drags: [AnyHashable: Drag] = [:]
    #if DEBUG
    private let uiTest = UITestCurve()
    #endif

    private struct Drag {
        let tangent: TangentEntity
        let part: TangentHandle.Part
        var hand: SIMD3<Float>
    }

    /// Whether a hand holds one of the handles.
    var isHeld: Bool { !drags.isEmpty }

    /// The line as drawn.
    var spans: [CubicBezier] {
        if case .bezier(let spans) = line.curve { spans } else { [] }
    }

    func setUp() {
        root.name = "curve"
        // Until the head is found, and it has a place in front of the user.
        root.isEnabled = false
        isPlaced = false
        root.addChild(line)
        buttons.components.set(ViewAttachmentComponent(rootView: CurveButtons(
            onAdd: { [weak self] in self?.addTangent() },
            onRemove: { [weak self] in self?.removeTangent() }
        )))
        root.addChild(buttons)
        tangents = CurveSettings.shape.map(TangentEntity.init)
        for tangent in tangents { root.addChild(tangent) }
        redraw()
        placeButtons()
    }

    /// The scene lets go of everything in `root` when the visit ends.
    func tearDown() {
        drags = [:]
        selected = nil
        tangents = []
    }

    /// Called every frame once the head has been found. `opacity` is how far the scene has faded.
    func step(deltaTime: Float, head: simd_float4x4, opacity: Float) {
        if !isPlaced {
            isPlaced = true
            root.transform = Self.place(head: head)
        }
        let isShown = CurveSettings.isShown
        if root.isEnabled != isShown {
            root.isEnabled = isShown
            if !isShown { endAllDrags() }
        }
        if line.style != CurveSettings.style { line.style = CurveSettings.style }
        if opacity < 1 {
            root.components.set(OpacityComponent(opacity: opacity))
        } else if root.components.has(OpacityComponent.self) {
            root.components.remove(OpacityComponent.self)
        }
        #if DEBUG
        uiTest.step(deltaTime: deltaTime, curve: self, head: head)
        #endif
    }

    /// Within reach straight ahead, and low enough to be clear of the windows and the search field,
    /// tilted up to face the user.
    private static func place(head: simd_float4x4) -> Transform {
        let yaw = atan2(head.columns.2.x, head.columns.2.z)
        let turn = simd_quatf(angle: yaw, axis: [0, 1, 0]) * simd_quatf(angle: -35 * .pi / 180, axis: [1, 0, 0])
        let eye = SIMD3(head.columns.3.x, head.columns.3.y, head.columns.3.z)
        return Transform(rotation: turn, translation: eye + turn.act([0, 0, -0.58]))
    }

    // MARK: - Dragging

    /// Moves a handle as far as the hand has moved since the last call, so it never jumps when it is
    /// grabbed. Each hand has its own `id`, so both can hold a handle. `hand` is in `root`'s space.
    func drag(_ id: AnyHashable, handle: TangentHandle?, hand: SIMD3<Float>) {
        if var drag = drags[id] {
            drag.tangent.move(drag.part, by: hand - drag.hand)
            drag.hand = hand
            drags[id] = drag
            redraw()
        } else if let handle, let tangent = handle.parent as? TangentEntity {
            drags[id] = Drag(tangent: tangent, part: handle.part, hand: hand)
            select(tangent)
        }
    }

    func endDrag(_ id: AnyHashable) {
        guard drags.removeValue(forKey: id) != nil else { return }
        shapeChanged()
    }

    func endAllDrags() {
        for id in drags.keys { endDrag(id) }
    }

    // MARK: - Adding and removing

    /// Adds a tangent on the curve, in the middle of its longest span.
    func addTangent() {
        var shape = tangents.map(\.tangent)
        let index = shape.addTangent()
        let added = TangentEntity(shape[index])
        tangents.insert(added, at: index)
        root.addChild(added)
        select(added)
        shapeChanged()
    }

    /// Removes the tangent touched last, or the curve's last one.
    func removeTangent() {
        guard let gone = selected ?? tangents.last else { return }
        drags = drags.filter { $0.value.tangent !== gone }
        tangents.removeAll { $0 === gone }
        gone.removeFromParent()
        select(nil)
        shapeChanged()
    }

    private func select(_ tangent: TangentEntity?) {
        selected = tangent
        for each in tangents { each.isSelected = each === tangent }
    }

    private func shapeChanged() {
        redraw()
        // Not while a hand is moving the points.
        if !isHeld { placeButtons() }
        CurveSettings.shape = tangents.map(\.tangent)
    }

    private func redraw() {
        line.curve = .bezier(tangents.map(\.tangent).spans)
    }

    /// Under the lowest point, so they never cover the curve.
    private func placeButtons() {
        let lowest = tangents.map { min($0.tangent.a.y, $0.tangent.b.y) }.min() ?? 0
        buttons.position = [0, lowest - 0.05, 0]
    }
}

/// Adds and removes a tangent.
private struct CurveButtons: View {
    let onAdd: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            HUDIconButton(systemImage: "minus", label: "Remove Tangent", action: onRemove)
            HUDIconButton(systemImage: "plus", label: "Add Tangent", action: onAdd)
        }
        .foregroundStyle(.white)
    }
}

/// Lets hands move the curve's handles. It reports every hand on its own, so two can move two points
/// at once, and answers only to the handles.
struct CurveHandleGesture: ViewModifier {
    let curve: ImmersiveCurve
    /// Resets however the pinches end, including when the system cancels them.
    @GestureState private var isPinching = false

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(
                SpatialEventGesture()
                    .targetedToEntity(where: .has(CurveHandleComponent.self))
                    .updating($isPinching) { _, pinching, _ in pinching = true }
                    .onChanged { value in
                        for event in value.gestureValue {
                            if event.phase == .active {
                                let hand = value.convert(event.location3D, from: .local, to: curve.root)
                                curve.drag(event.id, handle: event.targetedEntity as? TangentHandle, hand: hand)
                            } else {
                                curve.endDrag(event.id)
                            }
                        }
                    }
                    .onEnded { _ in curve.endAllDrags() }
            )
            .onChange(of: isPinching) { _, pinching in
                if !pinching { curve.endAllDrags() }
            }
    }
}

/// Marks a handle, so the gesture answers only to those.
struct CurveHandleComponent: Component {}
