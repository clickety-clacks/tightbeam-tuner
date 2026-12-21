# Scenes in Tuner

A scene is one React Three Fiber JSX file. Publish it at an HTTP or HTTPS address that Vision Pro can reach, then put the link in your chat reply.

```markdown
[Bezier](tuner://scene?url=https://example.com/bezier.jsx)
```

Everything after `url=` is the file's address, including any query string. Tuner uses that address to identify the scene. A finished reply in an open Immersive chat can show the scene. Tap an older link to show it, or open the same URL from another app. The Immersive menu lets you show, hide, and remove scenes. Pinch and drag the white bar below a scene to move the whole scene in the room. You can still pinch and move any handles inside the scene. Tuner remembers both its room placement and the changes you make inside it across launches.

## Command links

Agents send these links only when Mike asks. A command runs from a fresh finished reply in an open Immersive chat, or when you explicitly open the link. Use the scene's exact display name from the Immersive menu. Percent-encode spaces and special characters, for example `name=Solar%20System`. If several rows share a name, the first row in menu order is used. A missing scene has no effect.

| Link | Effect |
| --- | --- |
| `tuner://scene/close?name=Orrery` | Hide Orrery and keep its saved state. |
| `tuner://scene/hide?name=Orrery` | Same as close. |
| `tuner://scene/show?name=Orrery` | Show the existing Orrery. |
| `tuner://scene/remove?name=Orrery` | Remove Orrery and forget its saved state, like the menu's trash button. |
| `tuner://scene/move?name=Orrery&position=front&distance=1.2` | Place Orrery 1.2 meters in front of you. |
| `tuner://scene/move?name=Orrery&position=left` | Place Orrery 0.8 meters to your left. |
| `tuner://scene/resize?name=Orrery&scale=0.75` | Set Orrery to 75% of its authored size. Use `scale=1` to restore the original size. |
| `tuner://scene/close-all` | Hide all playground scenes and keep their saved state. Windows and the built-in curve stay as they are. |

Move uses your current heading and the usual scene height below eye level. Both directions default to 0.8 meters. Move preserves an existing scene's rotation and scale. Resize sets an absolute uniform scale and preserves the room position and rotation. Both changes persist across launches.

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

## Static triangle meshes

Pass a Three.js `BufferGeometry` to `<mesh geometry={geometry}>`. Supply an XYZ `position` attribute and optional XYZ `normal` attribute with one normal per vertex. Use `setIndex` for shared vertices or supply three consecutive positions per triangle. Tuner draws all triangles in the buffers using the mesh's existing color and opacity material. Positions use local meters and follow the mesh's position, rotation and scale. Animate those transforms or the material and keep the geometry static.

This shallow curved strip uses four triangles with shared vertices and authored normals.

```jsx
import { BufferGeometry, Float32BufferAttribute } from 'three'

const strip = new BufferGeometry()
strip.setAttribute('position', new Float32BufferAttribute([
  -0.1, -0.08, 0,   0, -0.08, 0.05,   0.1, -0.08, 0,
  -0.1,  0.08, 0,   0,  0.08, 0.05,   0.1,  0.08, 0,
], 3))
strip.setIndex([0, 1, 3, 1, 4, 3, 1, 2, 4, 2, 5, 4])
strip.setAttribute('normal', new Float32BufferAttribute([
  -0.6, 0, 0.8,   0, 0, 1,   0.6, 0, 0.8,
  -0.6, 0, 0.8,   0, 0, 1,   0.6, 0, 0.8,
], 3))

export default function Scene() {
  return <mesh geometry={strip} rotation={[0, 0.35, 0]}>
    <meshBasicMaterial color="cyan" />
  </mesh>
}
```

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

## Rebuild the bundled runtime

Run `npm ci` and `node build.mjs` in `tools/playground/r3f`. Copy the resulting `runtime.js` to `ios/TightbeamTunerVision/Playground/scene-runtime.js` and its notices file to the same directory. From `tools/playground/r3f`, run `node trial.mjs` to check the engine against the bundled scene, scene edits, transformed handles, and failing scripts. Tuner consumes the checked-in bundle during an Xcode build.
