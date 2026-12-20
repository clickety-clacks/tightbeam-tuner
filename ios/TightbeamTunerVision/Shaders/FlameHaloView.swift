import SwiftUI
import simd

/// Visual style mode passed to the Metal flame halo shaders.
private enum FlameHaloShape: Sendable {
    case roundedRect(cornerRadius: CGFloat)
    /// An off-screen indicator's flag, with its point going in `direction`, +X right and +Y up.
    case pointerFlag(direction: SIMD2<Float>)

    /// Chat windows catch fire when their flame turns on; indicator flags fade in.
    var catchesFire: Bool {
        if case .roundedRect = self { return true }
        return false
    }
}

/// Renders an animated GPU Metal flame halo around either a rounded rectangle or a pointer flag.
/// Smoothly fades out to transparent when `state == .none` and pauses `TimelineView(.animation)`
/// once faded so idle windows consume zero GPU.
private struct FlameHaloBackdrop: View {
    let state: ChatFlameState
    let shape: FlameHaloShape
    let haloWidth: CGFloat

    /// The flame's color: `0` is the yellow working flame, `1` the green answered flame.
    @State private var colorFrom: Float = 0
    @State private var colorTo: Float = 0
    @State private var colorStart: Date = .distantPast
    @State private var transitionStart: Date = .distantPast
    @State private var transitionFromIntensity: Float = 0
    @State private var transitionToIntensity: Float = 0
    @State private var isTimelineActive: Bool = false
    /// When the window last caught fire: its flame turned on from nothing.
    @State private var ignitionStart: Date = .distantPast

    private static let fadeInDuration: TimeInterval = 0.28
    private static let fadeOutDuration: TimeInterval = 0.36
    private static let colorChangeDuration: TimeInterval = 1.4
    /// How long the flame takes to spread all the way around a window that catches fire.
    private static let ignitionDuration: TimeInterval = 1.2

    @AppStorage(.speed) private var speed
    @AppStorage(.size) private var tongueSize
    @AppStorage(.flicker) private var flicker
    @AppStorage(.brightness) private var brightness
    /// Every flame moves by these, so a new one burns as the others do.
    private static var flow = FlameClock()
    private static var flickering = FlameClock()

    var body: some View {
        Group {
            if isTimelineActive || state != .none {
                TimelineView(.animation(paused: !isTimelineActive)) { timeline in
                    let now = timeline.date
                    let intensity = currentIntensity(at: now)
                    let flow = Float(Self.flow.time(at: now, rate: speed).truncatingRemainder(dividingBy: 3_600))
                    let flickering = Float(Self.flickering.time(at: now, rate: flicker).truncatingRemainder(dividingBy: 3_600))
                    let mode = currentColor(at: now)
                    let ignition = currentIgnition(at: now)

                    GeometryReader { proxy in
                        let size = proxy.size
                        if intensity > 0.001, size.width > 1, size.height > 1 {
                            // The shader replaces every pixel, but it only runs on pixels that
                            // something has drawn: a clear color would leave nothing to shade.
                            Rectangle()
                                .fill(.white)
                                .colorEffect(
                                    makeShader(
                                        size: size,
                                        flow: flow,
                                        flickering: flickering,
                                        intensity: intensity,
                                        mode: mode,
                                        ignition: ignition
                                    )
                                )
                        }
                    }
                    .onChange(of: now) { _, date in
                        if state == .none && currentIntensity(at: date) <= 0.001 {
                            isTimelineActive = false
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            configureInitialState()
        }
        .onChange(of: state) { _, newState in
            beginTransition(to: newState)
        }
    }

    private func configureInitialState() {
        switch state {
        case .none:
            transitionFromIntensity = 0
            transitionToIntensity = 0
            transitionStart = .distantPast
            isTimelineActive = false
        case .working, .answered:
            colorFrom = Self.color(of: state)
            colorTo = colorFrom
            colorStart = .distantPast
            transitionFromIntensity = 1
            transitionToIntensity = 1
            transitionStart = .distantPast
            isTimelineActive = true
        }
    }

    private func beginTransition(to newState: ChatFlameState) {
        let now = Date()
        let current = currentIntensity(at: now)
        transitionFromIntensity = current
        transitionStart = now

        switch newState {
        case .none:
            transitionToIntensity = 0
            isTimelineActive = current > 0.001
        case .working, .answered:
            // A burning flame changes color gradually; a new one starts in its own color.
            colorFrom = current > 0.001 ? currentColor(at: now) : Self.color(of: newState)
            colorTo = Self.color(of: newState)
            colorStart = now
            transitionToIntensity = 1
            if current <= 0.001 && shape.catchesFire {
                // Nothing was burning: the window catches fire instead of fading in.
                transitionFromIntensity = 1
                ignitionStart = now
            }
            isTimelineActive = true
        }
    }

    private static func color(of state: ChatFlameState) -> Float {
        state == .answered ? 1 : 0
    }

    private func currentColor(at date: Date) -> Float {
        let elapsed = max(0, date.timeIntervalSince(colorStart))
        let progress = Float(min(1, elapsed / Self.colorChangeDuration))
        return colorFrom + (colorTo - colorFrom) * progress
    }

    /// How far a window catching fire has burned around, `1` once the flame is all the way round.
    private func currentIgnition(at date: Date) -> Float {
        let elapsed = date.timeIntervalSince(ignitionStart)
        guard elapsed < Self.ignitionDuration else { return 1 }
        let progress = Float(max(0, elapsed / Self.ignitionDuration))
        // Takes hold slowly, then races round, then closes over the top.
        return progress * progress * (3.0 - 2.0 * progress)
    }

    private func currentIntensity(at date: Date) -> Float {
        if transitionStart == .distantPast {
            return transitionToIntensity
        }
        let duration = transitionToIntensity > transitionFromIntensity
            ? Self.fadeInDuration
            : Self.fadeOutDuration
        let elapsed = max(0, date.timeIntervalSince(transitionStart))
        let progress = Float(min(1.0, elapsed / duration))
        let eased = progress * progress * (3.0 - 2.0 * progress)
        return transitionFromIntensity + (transitionToIntensity - transitionFromIntensity) * eased
    }

    private func makeShader(size: CGSize, flow: Float, flickering: Float, intensity: Float, mode: Float, ignition: Float) -> Shader {
        let look = Shader.Argument.float4(flow, flickering, Float(flicker), Float(tongueSize))
        switch shape {
        case .roundedRect(let cornerRadius):
            return ShaderLibrary.flameHaloRect(
                .float2(Float(size.width), Float(size.height)),
                .float(Float(cornerRadius)),
                .float(Float(haloWidth)),
                look,
                .float(Float(brightness)),
                .float(intensity),
                .float(mode),
                .float(ignition)
            )
        case .pointerFlag(let direction):
            let room = Float(haloWidth + IndicatorPoint.length)
            let half = simd_max(SIMD2(Float(size.width), Float(size.height)) / 2 - room, SIMD2(repeating: 2))
            let point = IndicatorPoint(toward: direction, body: RoundedBox(half: half, radius: min(half.x, half.y)))
            return ShaderLibrary.flameHaloPointerFlag(
                .float2(Float(size.width), Float(size.height)),
                .float2(half.x, half.y),
                .float2(point.root.x, point.root.y),
                .float(point.radius),
                .float2(point.tip.x, point.tip.y),
                .float(Float(haloWidth)),
                look,
                .float(Float(brightness)),
                .float(intensity),
                .float(mode)
            )
        }
    }
}

/// The flame around an Immersive Space chat window of `windowSize`. It is only a picture, in a panel
/// of its own behind the window's: a panel cuts off what is drawn past its edge, and the window's own
/// stays the size of the window however far the flame reaches, so it takes no pinch or look meant for
/// something else.
struct ChatWindowFlame: View {
    let state: ChatFlameState
    let windowSize: CGSize
    let cornerRadius: CGFloat
    /// How far from the window's edge the flame can reach. It is gone by there.
    @AppStorage(.distance) private var reach

    var body: some View {
        FlameHaloBackdrop(state: state, shape: .roundedRect(cornerRadius: cornerRadius), haloWidth: reach)
            .frame(width: windowSize.width + 2 * reach, height: windowSize.height + 2 * reach)
    }
}

/// Surrounds an off-screen indicator's pointer flag with the active Metal flame halo.
struct FlameHaloPointerFlagModifier: ViewModifier {
    let state: ChatFlameState
    let direction: SIMD2<Float>
    let haloWidth: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(haloWidth)
            .background {
                FlameHaloBackdrop(
                    state: state,
                    shape: .pointerFlag(direction: direction),
                    haloWidth: haloWidth
                )
            }
    }
}

extension View {
    /// Surrounds a pointer-flag indicator with the active Metal flame halo, following its outline. The
    /// view has `IndicatorPoint.length` of room round the flag's body.
    func flameHaloPointerFlag(
        state: ChatFlameState,
        direction: SIMD2<Float>,
        haloWidth: CGFloat = 18
    ) -> some View {
        modifier(FlameHaloPointerFlagModifier(state: state, direction: direction, haloWidth: haloWidth))
    }
}
