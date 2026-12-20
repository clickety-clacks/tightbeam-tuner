import SwiftUI

/// The pinch on an off-screen indicator of any look, and the hover over it.
private struct IndicatorPinchModifier<Outline: Shape>: ViewModifier {
    let outline: Outline
    let indicator: PeripheralIndicatorModel
    let onPinch: (IndicatorPinchEvent) -> Void

    @GestureState private var isPinching = false
    @State private var pinchID: UUID?
    @State private var viewSize: CGSize = .zero

    private func fromCenter(_ point: Point3D) -> SIMD3<Float> {
        SIMD3(
            Float(point.x - viewSize.width / 2),
            Float(point.y - viewSize.height / 2),
            Float(point.z)
        )
    }

    private var pinch: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isPinching) { _, pinching, _ in pinching = true }
            .onChanged { value in
                let location = fromCenter(value.location3D)
                if let pinchID {
                    onPinch(IndicatorPinchEvent(id: pinchID, phase: .changed(location: location, flagSize: viewSize)))
                } else {
                    let id = UUID()
                    pinchID = id
                    onPinch(IndicatorPinchEvent(id: id, phase: .began(location: location, flagSize: viewSize)))
                }
            }
            .onEnded { value in
                finishPinch(.ended(location: fromCenter(value.location3D)))
            }
    }

    private func finishPinch(_ phase: IndicatorPinchEvent.Phase) {
        guard let id = pinchID else { return }
        pinchID = nil
        onPinch(IndicatorPinchEvent(id: id, phase: phase))
    }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: {
                viewSize = $0
                indicator.viewSize = $0
            }
            .contentShape(outline)
            .contentShape(.hoverEffect, outline)
            .hoverEffect()
            .gesture(pinch)
            .onChange(of: isPinching) { _, pinching in
                // The pinch ended without `onEnded`: the system took it away.
                if !pinching { finishPinch(.cancelled) }
            }
            .onDisappear { finishPinch(.cancelled) }
    }
}

extension View {
    /// Reports the indicator's size and the pinches on its `outline`.
    func indicatorPinch(
        on outline: some Shape,
        indicator: PeripheralIndicatorModel,
        onPinch: @escaping (IndicatorPinchEvent) -> Void
    ) -> some View {
        modifier(IndicatorPinchModifier(outline: outline, indicator: indicator, onPinch: onPinch))
    }

    /// `direction` is the way to the window, +X right and +Y up.
    func indicatorAccessibility(
        name: String,
        direction: SIMD2<Float>,
        hint: String,
        onTap: @escaping () -> Void
    ) -> some View {
        accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onTap() }
            .accessibilityLabel("\(name), off-screen \(IndicatorPoint.name(of: direction))")
            .accessibilityHint(hint)
    }
}
