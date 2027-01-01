# Scenes in Tuner

A scene is one React Three Fiber JSX file. Publish it at an HTTP or HTTPS address that Vision Pro can reach, then put the link in your chat reply.

```markdown
[Bezier](tuner://scene?url=https://example.com/bezier.jsx)
```

Everything after `url=` is the file's address, including any query string. Tuner uses that address to identify the scene. A finished reply in an open Immersive chat can show the scene. Tap an older link to show it, or open the same URL from another app. Hold your left hand open with its palm toward your face to see **3D Scenes**. Tap a scene to show or hide it, or tap its trash button to remove it. Tuner remembers room placement and the changes you make inside a scene across launches.

Export `const draggable = true` to show a white grab bar below the scene. Pinch and drag the bar to move the entire scene in the room. The drawing and its authored handles use scene-local coordinates and move together. Authored `DragControls` work with or without the bar. Adding or removing the declaration in a live edit preserves the saved room placement.

## Command links

Agents send these links only when Mike asks. A command runs from a fresh finished reply in an open Immersive chat, or when you explicitly open the link. Use the scene's exact display name from the left-arm 3D Scenes list. Percent-encode spaces and special characters, for example `name=Solar%20System`. If several rows share a name, the first row in list order is used. A missing scene has no effect.

| Link | Effect |
| --- | --- |
| `tuner://scene/close?name=Orrery` | Hide Orrery and keep its saved state. |
| `tuner://scene/hide?name=Orrery` | Same as close. |
| `tuner://scene/show?name=Orrery` | Show the existing Orrery. |
| `tuner://scene/remove?name=Orrery` | Remove Orrery and forget its saved state, like the list's trash button. |
| `tuner://scene/move?name=Orrery&position=front&distance=1.2` | Place Orrery 1.2 meters in front of you. |
| `tuner://scene/move?name=Orrery&position=left` | Place Orrery 0.8 meters to your left. |
| `tuner://scene/resize?name=Orrery&scale=0.75` | Set Orrery to 75% of its authored size. Use `scale=1` to restore the original size. |
| `tuner://scene/close-all` | Hide all playground scenes and keep their saved state. Windows stay as they are. |

Move uses your current heading and the usual scene height below eye level. Both directions default to 0.8 meters. Move preserves an existing scene's rotation and scale. Resize sets an absolute uniform scale and preserves the room position and rotation. Both changes persist across launches.

## Open an agent chat

Use `tuner://agent/open?session=<percent-encoded-session-key>` with the agent's canonical session key. For example, the key `agent:demo assistant` becomes `tuner://agent/open?session=agent%3Ademo%20assistant`.

Open the link from another app on iPhone, iPad, or Vision Pro. In Vision Pro Immersive, you can also type or paste agent and scene links into **Search agents or URL**, then submit the address or select its **Open in Tuner** result. An agent link opens its chat or brings its existing Immersive window forward. Scene links use the separate syntax above and open scenes on Vision Pro.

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

### Move, rotate, and scale a model

Import `ManipulationControls` from `@react-three/drei` and wrap the parts you want to move together. In Vision Pro Immersive, pinch the model to move it and twist your wrist to rotate it. Pinch with both hands to rotate and scale it. The model stays in its new pose when released.

```jsx
import { ManipulationControls } from '@react-three/drei'

export default function Scene() {
  return <ManipulationControls name="model" position={[0, 0.1, 0]}>
    <mesh position={[-0.06, 0, 0]}>
      <sphereGeometry args={[0.04]} />
      <meshBasicMaterial color="orange" />
    </mesh>
    <mesh position={[0.06, 0, 0]}>
      <sphereGeometry args={[0.03]} />
      <meshBasicMaterial color="cyan" />
    </mesh>
  </ManipulationControls>
}
```

`name` is unique among scene controls. Keep it stable across live edits to keep the model's pose. Optional `position`, `rotation`, and `scale` are standard Three.js group transforms in the authored parent's coordinates, with positions in meters and Euler rotations in radians. The group's origin is the model's pivot. Place the model outside other controls and billboards. It can contain billboards and named `DragControls`. Pinching a child handle translates that handle with its existing callbacks and replay. Pinching the model's other geometry moves the model as one piece.

RealityKit applies the model pose after JavaScript draws the scene. `ManipulationControls` has no drag callbacks and does not change Three.js matrices or the scene's room placement. The model pose lasts while the scene is loaded. Scene state reports the model origin and its child handle positions in scene-local meters, including native movement. Scene telemetry and the optional whole-scene grab bar continue to use the scene's room placement.


Tuner checks a visible scene's file about once a second. It runs each edited version separately and replays the person's moves in their original order. A new version appears when it is ready and the person's hands are free. A broken edit leaves the last working scene in place. Export `const reset = true` to start fresh when the file changes. Removing a scene also removes its saved moves.

## Static triangle meshes

Pass a Three.js `BufferGeometry` to `<mesh geometry={geometry}>`. Supply an XYZ `position` attribute and optional XYZ `normal` attribute with one normal per vertex. Use `setIndex` for shared vertices or supply three consecutive positions per triangle. Tuner draws all triangles in the buffers with the mesh's material; see [Lit materials](#lit-materials) for lit shading. Positions use local meters and follow the mesh's position, rotation and scale. Animate those transforms or the material and keep the geometry static.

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

## Skinned meshes

Use a Three.js `SkinnedMesh` to bend one continuous surface, such as a wing, with bones. Give its `BufferGeometry` positions and optional normals as for a static mesh, plus a `skinIndex` and `skinWeight` attribute with four components per vertex. Build `Bone` objects into a hierarchy, make a `Skeleton` from them and bind it with `mesh.bind(skeleton)` in the pose the geometry was built in. The bones must be in the scene, usually as children of the mesh. Several meshes can bind the same skeleton; pass the first mesh's `bindMatrix` to the others.

Move, rotate or scale the bones from `useFrame`. Tuner follows Three.js linear blend skinning, including `bindMatrix`, `bindMatrixInverse` and the attached or detached bind mode. RealityKit reuses the bind-pose mesh and deforms its positions and normals on the GPU as the joint poses change. The runtime still includes the geometry and skin attributes in its scene frame data. Use weights that sum to one per vertex, or call `mesh.normalizeSkinWeights()`. Influences with zero weight are ignored.

```jsx
import { useMemo } from 'react'
import { useFrame } from '@react-three/fiber'
import { Bone, BufferGeometry, Float32BufferAttribute, MeshBasicMaterial,
  Skeleton, SkinnedMesh, Uint16BufferAttribute } from 'three'

// A strip 0.2 m long whose outer half hangs on a second bone.
function makeStrip() {
  const positions = [], skinIndex = [], skinWeight = [], index = []
  for (let i = 0; i <= 10; i++) {
    const x = i * 0.02, outer = Math.min(1, Math.max(0, (x - 0.05) / 0.1))
    positions.push(x, 0, -0.02, x, 0, 0.02)
    for (let k = 0; k < 2; k++) { skinIndex.push(0, 1, 0, 0); skinWeight.push(1 - outer, outer, 0, 0) }
    if (i < 10) index.push(2 * i, 2 * i + 1, 2 * i + 2, 2 * i + 1, 2 * i + 3, 2 * i + 2)
  }
  const geometry = new BufferGeometry()
  geometry.setAttribute('position', new Float32BufferAttribute(positions, 3))
  geometry.setAttribute('skinIndex', new Uint16BufferAttribute(skinIndex, 4))
  geometry.setAttribute('skinWeight', new Float32BufferAttribute(skinWeight, 4))
  geometry.setIndex(index)
  const root = new Bone(), tip = new Bone()
  tip.position.x = 0.1
  root.add(tip)
  const mesh = new SkinnedMesh(geometry, new MeshBasicMaterial({ color: 'cyan' }))
  mesh.add(root)
  mesh.bind(new Skeleton([root, tip]))
  return { mesh, tip }
}

export default function Scene() {
  const { mesh, tip } = useMemo(makeStrip, [])
  useFrame(({ clock }) => { tip.rotation.z = 0.6 * Math.sin(2 * clock.elapsedTime) })
  return <primitive object={mesh} />
}
```

A JSX `<skinnedMesh geometry={geometry}>` with its root bone as a `<primitive object={root} />` child works the same way; bind it in `useLayoutEffect`. The [skinned wings demo](../tools/playground/skinned-wings.jsx) bends two wings and the body between them as one surface, with each bone trailing its parent. Bones need translation, rotation and scale relative to the mesh that RealityKit can represent, so avoid shear from nonuniform scale on a rotated parent. Morph targets and imported animation clips are not available.

## Lit materials

Meshes drawn with `meshBasicMaterial` are unlit: every pixel shows the material's color. Use `meshStandardMaterial` (or `MeshStandardMaterial` in code) for a mesh lit by the room. Tuner draws it with RealityKit's physically based material and the system's lighting. Three.js lights in the scene are ignored. The mesh is drawn from both sides, like an unlit mesh.

Tuner reads `color`, `roughness` (default 1), `metalness` (default 0), `opacity` (blended when below 1), and `emissive` with `emissiveIntensity`. Texture and environment maps are not drawn. Other materials stay unlit, as before. Spheres, planes and circles have their own normals. Give a `BufferGeometry` per-vertex normals, for example with `geometry.computeVertexNormals()` on indexed geometry, for smooth shading. A lit `SkinnedMesh` bends its normals with its bones. Basic and Standard meshes can share a scene, and a material's values can change while the scene runs.

```jsx
export default function Scene() {
  return <>
    <mesh position={[-0.05, 0, 0]}>
      <sphereGeometry args={[0.03, 32, 24]} />
      <meshStandardMaterial color="#d8dde6" roughness={0.2} metalness={0} />
    </mesh>
    <mesh position={[0.05, 0, 0]}>
      <sphereGeometry args={[0.03, 32, 24]} />
      <meshStandardMaterial color="#e8c27a" roughness={0.25} metalness={1} />
    </mesh>
  </>
}
```

The [lit materials scene](../tools/playground/lit-materials.jsx) draws one smooth indexed sheet unlit beside the same sheet lit, above spheres that vary roughness, metalness, opacity and emission. The [lit skinned wing](../tools/playground/lit-skinned-wing.jsx) flexes one lit skinned surface.

## Labels and animation

Import these helpers from `@react-three/drei`:

- `<Billboard><Text fontSize={0.02}>Hello</Text></Billboard>` draws a label facing the viewer. `Text` accepts color, fill opacity, and horizontal and vertical anchors.
- `<TextAlongCurve curve={path} fontSize={0.015}>Three tangents</TextAlongCurve>` centers letters just above a three.js curve. It accepts an optional `offset` in meters along the curve. Open curves extend straight past their ends for longer labels.
- `<Icon name="star.fill" size={0.02} color="gold" />` draws an SF Symbol facing the viewer. An icon can sit inside `DragControls`.

Import `useFrame` from `@react-three/fiber` for animation. Time and frame deltas are in seconds. A scene with no frame callbacks updates after script activity such as a drag. Tuner reports unsupported objects and props by name. The scene has no browser DOM, Canvas, texture loaders, or custom fonts.

## Follow live room state

A scene can declare the read-only Tuner sources it uses and read them together in its existing `useFrame` callback. This example draws a dot at the room position of the first window.

```jsx
import { useRef } from 'react'
import { Matrix4 } from 'three'
import { useFrame } from '@react-three/fiber'

export const subscribe = ['windows']
export default function Scene({ getTunerFrame }) {
  const dot = useRef(null)
  const fromRoom = useRef(new Matrix4())
  useFrame(() => {
    const frame = getTunerFrame()
    const window = frame?.sources.windows[0]
    dot.current.visible = Boolean(window)
    if (window) {
      fromRoom.current.fromArray(frame.sceneFromRoom)
      dot.current.position.fromArray(window.centerM).applyMatrix4(fromRoom.current)
    }
  })
  return <mesh ref={dot} visible={false}>
    <sphereGeometry args={[0.01]} />
    <meshBasicMaterial color="cyan" />
  </mesh>
}
```

`getTunerFrame()` returns `null` before the first live sample. Each callback pass sees one immutable `{ sources, sceneFromRoom }` value. `sources` contains only the names in `subscribe`. Add or remove names by editing the scene file. The same declaration path reads `draggable` and `subscribe` on load and reload.

| Source | Value |
| --- | --- |
| `windows` | Open immersive chat, browser and settings panels as `{ id, centerM, rotation, sizeM: [width, height] }`. Size is the rendered panel outline, including scale and its shape during carry. Chat and browser panels can also have `activity`. |
| `rows` | Reckoned resting rows as `{ windowIDs, heightM }`, lowest first. Window IDs follow azimuth order starting at the rear seam, with IDs breaking ties. A held window can be drawn while it belongs to no row. |
| `turntable` | `{ originM, moving }`. Motion includes a grab, coast, row turn, page or focus swing. Rotation is reflected in the individual window poses. |
| `indicators` | Displayed peripheral indicators as `{ windowID, positionM }`. The window and indicator can both appear under the same key. |
| `head` | `{ positionM, rotation, tracked }` or `null` before a usable pose. During tracking loss the last pose has `tracked: false`. The orientation measures the head. |
| `hands` | `{ left, right, twoHandGrabEngaged, armListHand }`. Each hand is `{ anchorRotation, jointsM }` or `null` when unavailable or untracked. `armListHand` is `'left'`, `'right'` or `null`. |

`jointsM` contains `wrist`, `palmCenter`, `indexKnuckle`, `indexTip`, `middleKnuckle`, `middleTip`, `ringKnuckle`, `ringTip`, `littleKnuckle` and `littleTip`. These are the joints Tuner already samples. The app supplies its existing two-hand grab and arm-list state.

Source positions and dimensions are room meters, with +Y up and forward along −Z at identity. Rotations are quaternions in `[x, y, z, w]` order. Rotate `[0, 0, -1]` by the head quaternion for head-forward. `sceneFromRoom` is the inverse transform of the native drawing root, in Three.js column-major order. It accounts for scene placement, rotation and scale. To draw a room-aligned outline, put the room pose and dimensions under a Three group with this matrix and `matrixAutoUpdate={false}`. If you nest that group under an authored transform, compensate for that parent as well.

Tuner samples the sources requested by shown scenes once per native workspace tick, nominally 90 Hz on Vision Pro. It copies only each scene's selected sources into its script. Each scene runs one refresh at a time and uses the newest sample available when ready, so a busy scene may skip intermediate updates. Cost depends on the requested sources, number of scenes, and the work they do per refresh. Updating Three objects through refs avoids a React render per sample.


### Window activity

Read `window.activity` from the existing `windows` source. Pose fields are the same for scenes that ignore activity. Settings panels omit it. The existing workspace samples carry activity alongside pose, with no separate subscription.

A chat window has `{ kind: 'chat', mode, unread, submissionSequence?, promptSequence?, replySequence? }`. `mode` is `sending` while a native prompt is in flight, `awaitingReply` while an accepted prompt is awaiting an assistant message, or `unread` for a chat with a reply to read. Chat can also report `idle`, `connecting`, `reconnecting`, `disconnected`, `error`, or `unknown` before a page is attached. The transport or send state takes precedence. `unread` can remain true while another prompt is in flight. The bridge cannot distinguish active assistant execution, token streaming, or a reply that explicitly needs user input.

`submissionSequence` counts native Send attempts, including retries, within the current app connection. `promptSequence` and `replySequence` are the highest user and assistant message sequences known from the existing feed, including background chat. They can skip numbers and can be absent before Tuner observes an event. A native submission and its later prompt sequence can describe the same prompt. Compare the sequence fields with the previous sample for the same window ID. An increase stays visible even if the corresponding mode occurred between samples. Treat the first sample after a scene starts or a connection changes as a baseline. These fields carry no message content.

A browser window has `{ kind: 'browser', mode, progress? }`. The main WebKit navigation reports `idle`, `loading`, `loaded`, or `failed`. While loading, `progress` is WebKit’s existing estimated progress from 0 to 1. A cancelled navigation returns to the last settled mode. A web server’s error page can still count as `loaded` if WebKit successfully loads that document.

These subscriptions read internal Tuner state. Scene JavaScript has no `fetch`, `WebSocket` or `XMLHttpRequest`.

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

From the repository root, run the scene journey with Node.js 22 or later and npm.
```sh
npm ci --prefix tools/playground/r3f
npm --prefix tools/playground/r3f test
```

The test builds the working tree once and runs the same trial against that build and the bundle shipped with visionOS. It opens the Bézier example, drags two handles, reloads edited JSX with the saved moves, and checks the resulting curve in the drawing sent to the native renderer. The log identifies each runtime and each passing trial. A failed build or assertion exits nonzero.

To update the app bundle after testing, copy `runtime.js` and `scene-runtime-notices.txt` from `tools/playground/r3f` to `ios/TightbeamTunerVision/Playground`, naming the runtime `scene-runtime.js`. Xcode consumes the checked-in bundle.
