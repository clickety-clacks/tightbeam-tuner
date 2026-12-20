# Scenes in Tuner

A scene is one React Three Fiber JSX file. Publish it at an HTTP or HTTPS address that Vision Pro can reach, then put the link in your chat reply.

```markdown
[Bezier](tuner://scene?url=https://example.com/bezier.jsx)
```

Everything after `url=` is the file's address, including any query string. Tuner uses that address to identify the scene. A finished reply in an open Immersive chat can show the scene. Tap an older link to show it, or open the same URL from another app. The Immersive menu lets you show, hide, and remove scenes. Pinch and drag the white bar below a scene to move the whole scene in the room. You can still pinch and move any handles inside the scene. Tuner remembers both its room placement and the changes you make inside it across launches.

## Write a scene

Export one default React component. Use meters, with +Y up. Use a small sphere mesh for a point. Use `circleGeometry` or `planeGeometry` in a `Billboard` for a circle or rectangle facing the viewer. Draw curves with `Line` and a list of sampled points, or use `CubicBezierLine`, `QuadraticBezierLine`, or `CatmullRomLine`. Set `worldUnits` to give a line a width in meters. Lines also take `softness` and `glow`. Use React and three.js for scene state and math.

```jsx
import { useState } from 'react'
import { Matrix4, Vector3 } from 'three'
import { DragControls, Line } from '@react-three/drei'

export default function Scene() {
  const [point, setPoint] = useState(new Vector3(0.1, 0, 0))
  return <>
    <Line points={[[0, 0, 0], point]} color="deepskyblue" lineWidth={0.003} worldUnits />
    <DragControls name="end" autoTransform={false}
      matrix={new Matrix4().setPosition(point)}
      onDrag={matrix => setPoint(new Vector3().setFromMatrixPosition(matrix))}>
      <mesh>
        <sphereGeometry args={[0.01]} />
        <meshBasicMaterial color="orange" />
      </mesh>
    </DragControls>
  </>
}
```

Give each `DragControls` a unique name and keep that name when you edit the file. In `onDrag`, set the position from the first argument, a matrix in the handle's parent space. Use `autoTransform={false}` when React owns the position. Pinching moves the object freely in three dimensions. The [three-tangent Bezier scene](../tools/playground/bezier.jsx) uses the same callback to move either endpoint of a tangent or both endpoints by grabbing its middle.

Tuner checks a visible scene's file about once a second. It runs each edited version separately and replays the person's moves in their original order. A new version appears when it is ready and the person's hands are free. A broken edit leaves the last working scene in place. Export `const reset = true` to start fresh when the file changes. Removing a scene also removes its saved moves.

## Labels and animation

Import these helpers from `@react-three/drei`:

- `<Billboard><Text fontSize={0.02}>Hello</Text></Billboard>` draws a label facing the viewer. `Text` accepts color, fill opacity, and horizontal and vertical anchors.
- `<TextAlongCurve curve={path} fontSize={0.015}>Three tangents</TextAlongCurve>` centers letters just above a three.js curve. It accepts an optional `offset` in meters along the curve. Open curves extend straight past their ends for longer labels.
- `<Icon name="star.fill" size={0.02} color="gold" />` draws an SF Symbol facing the viewer. An icon can sit inside `DragControls`.

Import `useFrame` from `@react-three/fiber` for animation. Time and frame deltas are in seconds. A scene with no frame callbacks updates after script activity such as a drag. Tuner reports unsupported objects and props by name. The scene has no browser DOM, Canvas, texture loaders, or custom fonts.

## Read scene state

If the person moves something or a scene reports an error, the next message they send in the associated chat can include a folded block.

````text
```tuner-scene-state Bezier
{"error":null,"positions":{"tangent 1 in":[-0.31,-0.02,0.1]},"url":"https://example.com/bezier.jsx"}
```
````

Each named position is the center of the handle's drawn contents in the scene's coordinate space. A reported error describes the latest script or fetch failure. Tuner only sends this state with a message the person sends.

## Bézier demo

The [three-tangent Bézier demo](../tools/playground/bezier.jsx) opens as a linked scene. The former built-in demo preferences (`immersiveCurve.shown`, `immersiveCurve.shape.v1`, `immersiveCurve.thickness`, `immersiveCurve.glow`, and `immersiveCurve.softness`) stay in local storage and are ignored. The file defines the stroke defaults. Tuner continues to restore linked scenes and their saved edits by file URL.

## Rebuild the bundled runtime

Run `npm ci` and `node build.mjs` in `tools/playground/r3f`. Copy the resulting `runtime.js` to `ios/TightbeamTunerVision/Playground/scene-runtime.js` and its notices file to the same directory. From `tools/playground/r3f`, run `node trial.mjs` to check the engine against the bundled scene, scene edits, transformed handles, and failing scripts. Tuner consumes the checked-in bundle during an Xcode build.
