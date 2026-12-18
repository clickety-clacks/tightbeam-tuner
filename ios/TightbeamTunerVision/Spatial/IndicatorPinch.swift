import SwiftUI

/// The pinch on an off-screen indicator of any look, and the hover over it.
private struct IndicatorPinchModifier<Outline: Shape>: ViewModifier {
    let outline: Outline
    let indicator: PeripheralIndicatorModel
    let onPinch: (IndicatorPinchEvent) -> Void

    @GestureState private var isPinching = false
    @State private var pinchEnded = false
    @State private var flagSize: CGSize = .zero

    private func fromCenter(_ point: Point3D) -> SIMD3<Float> {
        SIMD3(
            Float(point.x - flagSize.width / 2),
            Float(point.y - flagSize.height / 2),
            Float(point.z)
        )
    }

    private var pinch: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isPinching) { _, pinching, _ in pinching = true }
            .onChanged { value in
                pinchEnded = false
                onPinch(.changed(location: fromCenter(value.location3D), flagSize: flagSize))
            }
            .onEnded { value in
                pinchEnded = true
                onPinch(.ended(location: fromCenter(value.location3D), flagSize: flagSize))
            }
    }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: {
                flagSize = $0
                indicator.flagSize = $0
            }
            .contentShape(outline)
            .contentShape(.hoverEffect, outline)
            .hoverEffect()
            .gesture(pinch)
            .onChange(of: isPinching) { _, pinching in
                // The pinch ended without `onEnded`: the system took it away.
                if !pinching && !pinchEnded { onPinch(.cancelled) }
            }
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

    func indicatorAccessibility(
        name: String,
        side: PeripheralEdgeSide,
        hint: String,
        onTap: @escaping () -> Void
    ) -> some View {
        accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onTap() }
            .accessibilityLabel("\(name), off-screen \(side.rawValue)")
            .accessibilityHint(hint)
    }
}
