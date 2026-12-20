# Lines3D

Lines3D draws 3D lines in RealityKit. Add the `Lines3D` library product to your target, then add a `LineEntity` to a RealityKit scene.

```swift
import Lines3D
import RealityKit

let curve = LineCurve.bezier([
    CubicBezier([-0.25, 0, 0], [-0.1, 0.2, 0], [0.1, -0.2, 0], [0.25, 0, 0])
])
let line = LineEntity(
    curve: curve,
    style: LineStyle(color: [0.1, 0.7, 1], thickness: .meters(0.004),
                     softness: 0.25, glow: 0.3)
)
line.position = [0, 1.3, -0.7]
root.addChild(line)
```

A curve can be a connected chain of straight segments, an arc or circle, one or more cubic Bézier spans, or a smooth spline through points. Its coordinates are in the entity’s local space. Set `line.curve` and `line.style` on the main actor as the curve or appearance changes. The material is prepared asynchronously once and reused across lines.

`LineStyle` accepts linear RGB, opacity from 0 to 1, softness from 0 to 1, and glow strength. `.meters(0.004)` gives a 4 mm width. `.angle(0.004)` gives a width of 4 milliradians, so the line stays roughly the same apparent size as you move.

Use `curve.path()` to measure the same piecewise path the renderer uses. `path.length` is in meters. `path.at(distance)` returns a position and unit direction in the line’s local space. Closed paths wrap and open paths extrapolate along their end segments.

The direction follows the current straight piece. For a label or another object that spans several pieces, take the direction between `path.at(distance - width / 2).position` and `path.at(distance + width / 2).position`.

## Rendering and depth

A shader measures each pixel’s view ray against nearby curve pieces and filters the edge over a pixel. Camera-facing canvases supply depth at the front of each stroke piece. The fully covered core writes depth. Subpixel lines, soft edges, reduced opacity and glow use RealityKit’s transparent pass, where ordering follows RealityKit’s object sorting. Translucent spans can look denser where a curve overlaps itself or is viewed along its length. Glow intentionally builds up where more of the line falls along a viewing ray.

Angle-width culling bounds cover the canvas reach at 10 m. The package declares deployment targets of visionOS 2, iOS 18, and macOS 15. Runtime verification covered the visionOS 26 simulator, including occlusion against an immersive SwiftUI attachment. Stereo presentation and depth ordering during head motion require a headset check.
