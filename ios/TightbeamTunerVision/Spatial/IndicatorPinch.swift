import SwiftUI

/// The pinch on an off-screen indicator of any look, and the hover over it.
private struct IndicatorPinchModifier<Outline: Shape>: ViewModifier {
    let outline: Outline
    let indicator: PeripheralIndicatorModel
    let onPinch: (IndicatorPinchEvent) -> Void

    @GestureState private var isPinching = false
    @State private var pinches: [SpatialEventCollection.Event.ID: (id: UUID, source: IndicatorPinchEvent.Source)] = [:]
    @State private var viewSize: CGSize = .zero

    private func fromCenter(_ point: Point3D) -> SIMD3<Float> {
        SIMD3(
            Float(point.x - viewSize.width / 2),
            Float(point.y - viewSize.height / 2),
            Float(point.z)
        )
    }

    private var pinch: some Gesture {
        SpatialEventGesture()
            .updating($isPinching) { _, pinching, _ in pinching = true }
            .onChanged { events in
                for event in events { updatePinch(event) }
            }
            .onEnded { events in
                for event in events where event.phase != .active { updatePinch(event) }
                cancelPinches()
            }
    }

    private func updatePinch(_ event: SpatialEventCollection.Event) {
        let location = fromCenter(event.location3D)
        if event.phase == .active {
            if let pinch = pinches[event.id] {
                onPinch(IndicatorPinchEvent(
                    id: pinch.id, source: pinch.source, phase: .changed(location: location, flagSize: viewSize)
                ))
            } else {
                let source: IndicatorPinchEvent.Source
                switch event.kind {
                case .directPinch, .indirectPinch:
                    switch event.chirality {
                    case .left: source = .hand(.left)
                    case .right: source = .hand(.right)
                    default: source = .hand(nil)
                    }
                default:
                    source = .other
                }
                let id = UUID()
                pinches[event.id] = (id, source)
                onPinch(IndicatorPinchEvent(id: id, source: source, phase: .began(location: location, flagSize: viewSize)))
            }
        } else if let pinch = pinches.removeValue(forKey: event.id) {
            let phase: IndicatorPinchEvent.Phase = event.phase == .ended ? .ended(location: location) : .cancelled
            onPinch(IndicatorPinchEvent(id: pinch.id, source: pinch.source, phase: phase))
        }
    }

    private func cancelPinches() {
        let remaining = pinches
        pinches.removeAll()
        for pinch in remaining.values {
            onPinch(IndicatorPinchEvent(id: pinch.id, source: pinch.source, phase: .cancelled))
        }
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
                if !pinching { cancelPinches() }
            }
            .onDisappear { cancelPinches() }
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
