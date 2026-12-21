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
        if var pinch = pinches[event.id] {
            // Handedness can be absent. Keep the first side supplied for this native event ID.
            if case .hand(nil) = pinch.source, let side = handSide(of: event) { pinch.source = .hand(side) }
            let phase: IndicatorPinchEvent.Phase
            if event.phase == .active {
                pinches[event.id] = pinch
                phase = .changed(location: location, flagSize: viewSize)
            } else {
                pinches[event.id] = nil
                phase = event.phase == .ended ? .ended(location: location) : .cancelled
            }
            onPinch(IndicatorPinchEvent(id: pinch.id, source: pinch.source, phase: phase))
        } else if event.phase == .active {
            let source: IndicatorPinchEvent.Source
            switch event.kind {
            case .directPinch, .indirectPinch: source = .hand(handSide(of: event))
            default: source = .other
            }
            let id = UUID()
            pinches[event.id] = (id, source)
            onPinch(IndicatorPinchEvent(id: id, source: source, phase: .began(location: location, flagSize: viewSize)))
        }
    }

    private func handSide(of event: SpatialEventCollection.Event) -> HandSide? {
        switch event.chirality {
        case .left: return .left
        case .right: return .right
        default: return nil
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
