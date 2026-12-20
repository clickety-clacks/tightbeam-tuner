# Scenes in Tuner

A scene is one React Three Fiber JSX file. Publish it at an HTTP or HTTPS address that Vision Pro can reach, then put the link in your chat reply.

```markdown
[Bezier](tuner://scene?url=https://example.com/bezier.jsx)
```

Everything after `url=` is the file's address, including any query string. Tuner uses that address to identify the scene. A finished reply in an open Immersive chat can show the scene. Tap an older link to show it, or open the same URL from another app. The Immersive menu lets you show, hide, and remove scenes. A scene keeps its room placement and the changes made by hand across launches.

## Write a scene

Export one default React component. Use meters, with +Y up. Use a small sphere mesh for a point. A circle can face the viewer inside `Billboard`. Draw curves with `Line` and a list of sampled points, or use `CubicBezierLine`, `QuadraticBezierLine`, or `CatmullRomLine`. Set `worldUnits` to give a line a width in meters. Use React and three.js for scene state and math.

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

Tuner checks a visible scene's file about once a second. It runs each edited version separately and replays the person's moves in their original order. A new version appears when it is ready and the person's hands are free. A broken edit leaves the last working scene in place. Removing a scene also removes its saved moves.

The initial engine draws lines, spheres and circles. It reports unsupported objects such as `points`, unsupported features such as `useFrame`, and failed imports by name. The first build uses sampled curves and has no web DOM or Canvas.

## Read scene state

If the person moves something or a scene reports an error, the next message they send in the associated chat can include a folded block.

````text
```tuner-scene-state Bezier
{"error":null,"positions":{"tangent 1 in":[-0.31,-0.02,0.1]},"url":"https://example.com/bezier.jsx"}
```
````

Each named position is the center of the handle's drawn contents in the scene's coordinate space. A reported error describes the latest script or fetch failure. Tuner only sends this state with a message the person sends.

## Rebuild the bundled runtime

Run `npm ci` and `node build.mjs` in `tools/playground/r3f`. Copy the resulting `runtime.js` to `ios/TightbeamTunerVision/Playground/scene-runtime.js` and its notices file to the same directory. Run `node trial.mjs` there to check the engine against the bundled scene, scene edits, transformed handles, and failing scripts. Tuner consumes the checked-in bundle during an Xcode build.
