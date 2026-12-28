import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { Worker } from 'node:worker_threads'
import vm from 'node:vm'

const shippedRuntime = new URL('../../../ios/TightbeamTunerVision/Playground/scene-runtime.js', import.meta.url)
const runtime = await readFile(process.argv[2] ?? shippedRuntime, 'utf8')
console.log(`Testing scene runtime: ${process.argv[2] ?? 'visionOS bundle'}`)
const source = await readFile(new URL('../bezier.jsx', import.meta.url), 'utf8')
const context = () => {
  const scope = vm.createContext({ setTimeout, clearTimeout, performance, queueMicrotask, console: { ...console, error() {} } })
  vm.runInContext(runtime, scope)
  return scope.Tuner
}
const load = (text, moves = [], honorReset = false) => context().openScene(text, moves, honorReset)
const frame = scene => JSON.parse(JSON.stringify(scene.snapshot()))
const at = (scene, name) => frame(scene).positions[name]
const close = (actual, expected) => {
  assert.equal(actual.length, expected.length)
  actual.forEach((value, i) => assert.ok(Math.abs(value - expected[i]) < 1e-9, `${actual} ≠ ${expected}`))
}
function drag(scene, name, delta) {
  scene.input({ kind: 'begin', name })
  const move = scene.input({ kind: 'move', name, delta })
  scene.input({ kind: 'end', name })
  return move
}

const original = await load(source)
assert.equal(frame(original).parts.filter(({ kind }) => kind === 'line').length, 4)
assert.equal(Object.keys(frame(original).positions).length, 9)
const end = 'tangent 1 in', middle = 'tangent 1 middle'
const curve = scene => frame(scene).parts.find(part => part.kind === 'line' && part.points.length > 2)
const initialStart = curve(original).points[0]
const first = drag(original, end, [0, 0.1, 0])
const second = drag(original, middle, [0, 0, 0.06])
const edited = await load(source.replace('0.14, -0.06', '0.24, -0.06'), [first, second])
close(at(edited, end), at(original, end))
close(at(edited, middle), at(original, middle))
close(at(edited, 'tangent 3 in'), [0.24, -0.06, -0.02])
// The first endpoint follows both the half-tangent drag and the midpoint drag.
const movedStart = [initialStart[0], initialStart[1] + 0.05, initialStart[2] + 0.06]
close(curve(original).points[0], movedStart)
close(curve(edited).points[0], movedStart)
close(curve(edited).points.at(-1), at(edited, 'tangent 3 middle'))
console.log('Bezier journey passed: drag handles, edit JSX, reopen with saved moves, inspect redrawn curve')

const group = (props, child, controlled = false) => `
  import { useState } from 'react'
  import { Matrix4 } from 'three'
  import { DragControls } from '@react-three/drei'
  export default function Scene() {
    const [pos, setPos] = useState([0, 0, 0])
    return <group ${props}><DragControls name="point" ${controlled
      ? 'autoTransform={false} matrix={new Matrix4().makeTranslation(...pos)} onDrag={m => setPos(m.elements.slice(12, 15))}'
      : ''}>${child}</DragControls></group>
  }
`
const dot = '<mesh><sphereGeometry args={[0.01]} /><meshBasicMaterial /></mesh>'
// Exercise the wire format Swift requests during a drag. Compare every
// reconstructed drawing with a second runtime returning complete snapshots.
const changing = group('', dot, true).replace('</DragControls>', `</DragControls>
  <group position={pos}>
    <mesh><sphereGeometry args={[0.01]} /><meshBasicMaterial color={pos[0] > 2 ? 'blue' : 'red'} /></mesh>
    {pos[0] > 3 && ${dot}}
  </group>`)
const compact = await load(changing), complete = await load(changing)
const readMove = scene => JSON.parse(JSON.stringify(scene.snapshot('move')))
for (const scene of [compact, complete]) scene.input({ kind: 'begin', name: 'point' })
let drawing = compact.snapshot('begin').parts
for (const [x, count] of [[0, 0], [1, 1], [1, 0], [3, null], [4, null], [3, null], [2, null], [1, 1]]) {
  for (const scene of [compact, complete]) scene.input({ kind: 'move', name: 'point', delta: [x, 0, 0] })
  const { parts, transforms, ...state } = readMove(compact)
  assert.equal(transforms ? Object.keys(transforms).length : null, count)
  drawing = transforms ? drawing.map(part => part.handle
    ? parts.find(p => p.id === part.id) : { ...part, matrix: transforms[part.id] ?? part.matrix }) : parts
  assert.deepEqual(JSON.parse(JSON.stringify({ ...state, parts: drawing })), frame(complete))
}
compact.advance(1)
assert.equal(readMove(compact).transforms, undefined)
assert.equal((await load(changing)).snapshot('move').transforms, undefined)
assert.equal(compact.snapshot('end').transforms, undefined)
console.log('Gesture drawing trial passed')

for (const [props, mesh, controlled] of [
  ['rotation={[0, 0, Math.PI / 2]}', dot, true],
  ['scale={2}', dot, true],
  ['', dot.replace('<mesh>', '<mesh position={[0.05, 0, 0]}>'), false],
]) {
  const text = group(props, mesh, controlled)
  const scene = await load(text)
  const entry = drag(scene, 'point', [0.10, 0.05, 0.02])
  close(at(await load(text, [entry]), 'point'), at(scene, 'point'))
}
for (const [shape, args] of [
  ['circleGeometry', '[0.01, 32, 0, Math.PI]'],
  ['sphereGeometry', '[0.01, 32, 24, 0, Math.PI]'],
]) {
  await assert.rejects(() => load(group('', dot.replace('<sphereGeometry args={[0.01]}', `<${shape} args={${args}}`))),
    /Partial (CircleGeometry|SphereGeometry)/)
}
const active = await load(source)
active.input({ kind: 'begin', name: end })
const candidate = await load(source.replace('0.14, -0.06', '0.24, -0.06'))
const late = active.input({ kind: 'move', name: end, delta: [0, 0.08, 0] })
active.input({ kind: 'end', name: end })
candidate.replay([late])
close(at(candidate, end), at(active, end))

const broken = group('', dot, true).replace('return <group', 'if (pos[1] > 0.05) throw new Error("bad move"); return <group')
const recoverable = await load(broken)
const valid = drag(recoverable, 'point', [0, 0.01, 0])
const before = frame(recoverable)
recoverable.input({ kind: 'begin', name: 'point' })
assert.throws(() => recoverable.input({ kind: 'move', name: 'point', delta: [0, 0.1, 0] }), /bad move/)
assert.deepEqual(frame(await load(broken, [valid])), before)
const animated = `import { useRef } from 'react'
  import { useFrame } from '@react-three/fiber'
  import { DragControls } from '@react-three/drei'
  export default function Scene() {
    const dot = useRef(null)
    useFrame((state, delta) => { dot.current.position.x += delta })
    return <DragControls name="moving dot"><mesh ref={dot}>
      <sphereGeometry args={[0.01]} /><meshBasicMaterial />
    </mesh></DragControls>
  }`
const moving = await load(animated)
assert.equal(frame(moving).hasFrames, true)
moving.advance(0.125)
moving.advance(0.25)
close(at(moving, 'moving dot'), [0.25, 0, 0])
assert.equal(frame(original).hasFrames, false)
const reset = source + '\nexport const reset = true'
const resetScene = await load(reset, [first], true)
assert.equal(frame(resetScene).resetsMoves, true)
close(at(resetScene, end), [-0.24, -0.07, 0.02])
close(at(await load(reset, [first]), end), [-0.24, 0.03, 0.02])
const labeled = source.replace('{ DragControls, Line }', '{ DragControls, Line, Billboard, Text, TextAlongCurve, Icon }')
  .replace('return <>', `return <>
    <Billboard><Text fontSize={0.02}>Bézier</Text></Billboard>
    <TextAlongCurve curve={curve} fontSize={0.015}>Tangent</TextAlongCurve>
    <Icon name="star.fill" size={0.025} />`)
const labels = frame(await load(labeled)).parts
assert.equal(labels.find(part => part.kind === 'text').text, 'Bézier')
assert.equal(labels.find(part => part.kind === 'icon').icon, 'star.fill')
assert.ok(labels.find(part => part.kind === 'curveText').points.length > 20)

// The wedged candidate runs in a separate worker, just as it runs on a separate VM queue in Tuner.
const worker = new Worker(`
  const { parentPort, workerData } = require('node:worker_threads')
  const scope = require('node:vm').createContext({ setTimeout, clearTimeout, performance, queueMicrotask, console: { ...console, error() {} } })
  require('node:vm').runInContext(workerData, scope)
  parentPort.postMessage('started')
  scope.Tuner.openScene('while (true) {}')
`, { eval: true, workerData: runtime })
try {
  const started = await new Promise((resolve, reject) => {
    worker.once('message', resolve)
    worker.once('error', reject)
  })
  assert.equal(started, 'started')
  drag(original, 'tangent 3 out', [0.07, 0, 0])
  close(at(original, 'tangent 3 out'), [0.29, 0.06, 0.03])
} finally {
  await worker.terminate()
}
console.log('Playground engine trial passed')

// Run a linked component against the same immutable sample for all of its callbacks.
const telemetry = `
  import { useRef } from 'react'
  import { useFrame } from '@react-three/fiber'
  import { DragControls } from '@react-three/drei'
  import { Matrix4, Vector3 } from 'three'
  export const draggable = true
  export const subscribe = ['windows', 'head', 'hands', 'head']
  export default function Scene({ getTunerFrame }) {
    if (getTunerFrame() !== null) throw new Error('frame before the first tick')
    const mesh = useRef(null)
    const first = useRef(null)
    useFrame(() => { first.current = getTunerFrame() })
    useFrame(() => {
      const data = getTunerFrame()
      if (data === null) return
      if (data !== first.current || !Object.isFrozen(data.sources.windows[0].centerM)) {
        throw new Error('callbacks did not receive one immutable sample')
      }
      const { windows, head, hands } = data.sources
      const place = new Vector3(...windows[0].centerM).applyMatrix4(new Matrix4().fromArray(data.sceneFromRoom))
      mesh.current.position.set(place.x, head == null ? -1 : Number(head.tracked), hands.left?.jointsM.indexTip[2] ?? 0)
    })
    return <DragControls name="live"><mesh ref={mesh}>
      <sphereGeometry args={[0.01]} /><meshBasicMaterial />
    </mesh></DragControls>
  }`
const live = await load(telemetry)
assert.deepEqual(frame(live).subscribe, ['windows', 'head', 'hands'])
assert.equal(frame(live).draggable, true)
const input = (centerM, head, left) => JSON.stringify({
  sources: { windows: [{ centerM }], head, hands: { left, right: null } },
  sceneFromRoom: [2, 0, 0, 0, 0, 2, 0, 0, 0, 0, 2, 0, -4, 0, 0, 1],
})
live.advance(0.1, input([3, 1, 0], null, null))
close(at(live, 'live'), [2, -1, 0])
live.advance(0.2, input([3.5, 1, 0], { tracked: true }, { jointsM: { indexTip: [0, 0, -0.5] } }))
close(at(live, 'live'), [3, 1, -0.5])
live.advance(0.3, input([4, 1, 0], { tracked: false }, null))
close(at(live, 'live'), [4, 0, 0])
await assert.rejects(() => load(telemetry.replace("['windows', 'head', 'hands', 'head']", "'head'")), /subscribe must be an array/)
console.log('Live scene frame trial passed')

const activityFixture = `
  import { useRef } from 'react'
  import { useFrame } from '@react-three/fiber'
  import { DragControls } from '@react-three/drei'
  export const subscribe = ['windows']
  export default function Scene({ getTunerFrame }) {
    const dot = useRef(null)
    const previous = useRef(null)
    useFrame(() => {
      const windows = getTunerFrame()?.sources.windows
      if (!windows) return
      const { centerM, activity } = windows[0]
      if (activity && !Object.isFrozen(activity)) throw new Error('mutable activity')
      dot.current.position.set(centerM[0], activity?.replySequence ?? 0, activity === previous.current ? 1 : 0)
      previous.current = activity
    })
    return <DragControls name="activity"><mesh ref={dot}>
      <sphereGeometry args={[0.01]} /><meshBasicMaterial />
    </mesh></DragControls>
  }`
const pose = x => JSON.stringify({ sources: { windows: [{ id: 'chat', centerM: [x, 0, 0] }] } })
const delta = seq => JSON.stringify({ chat: { kind: 'chat', mode: 'idle', unread: false, replySequence: seq } })
const activityLive = await load(activityFixture)
activityLive.advance(1, pose(1), delta(12))
close(at(activityLive, 'activity'), [1, 12, 0])
activityLive.advance(2, pose(2))
close(at(activityLive, 'activity'), [2, 12, 1])
activityLive.advance(3, pose(3), JSON.stringify({ other: { kind: 'browser', mode: 'loading' } }))
close(at(activityLive, 'activity'), [3, 12, 1])
activityLive.advance(4, pose(4), delta(15))
close(at(activityLive, 'activity'), [4, 15, 0])
const reloaded = await load(activityFixture)
reloaded.advance(1, pose(4), delta(15))
close(at(reloaded, 'activity'), [4, 15, 0])
activityLive.advance(5, pose(5), JSON.stringify({ chat: null }))
close(at(activityLive, 'activity'), [5, 0, 0])
console.log('Window activity delta trial passed')


const strip = `
  import { BufferAttribute, BufferGeometry } from 'three'
  const geometry = new BufferGeometry()
  geometry.setAttribute('position', new BufferAttribute(new Float32Array([
    -0.125, -0.125, 0, 0, -0.125, 0.0625, 0.125, -0.125, 0,
    -0.125,  0.125, 0, 0,  0.125, 0.0625, 0.125,  0.125, 0,
  ]), 3))
  geometry.setAttribute('normal', new BufferAttribute(new Float32Array([
    -0.6, 0, 0.8, 0, 0, 1, 0.6, 0, 0.8,
    -0.6, 0, 0.8, 0, 0, 1, 0.6, 0, 0.8,
  ]), 3))
  geometry.setIndex([0, 1, 3, 1, 4, 3, 1, 2, 4, 2, 5, 4])
  export default function Scene() {
    return <group position={[1, 2, 3]}>
      <mesh geometry={geometry} position={[0.25, 0, 0]}><meshBasicMaterial color="cyan" /></mesh>
      <mesh><sphereGeometry args={[0.125]} /><meshBasicMaterial /></mesh>
    </group>
  }`
const stripFrame = frame(await load(strip))
const [mesh, primitive] = stripFrame.parts
assert.equal(mesh.kind, 'BufferGeometry')
assert.deepEqual(mesh.triangles.positions, [
  [-0.125, -0.125, 0], [0, -0.125, 0.0625], [0.125, -0.125, 0],
  [-0.125, 0.125, 0], [0, 0.125, 0.0625], [0.125, 0.125, 0],
])
assert.deepEqual(mesh.triangles.indices, [0, 1, 3, 1, 4, 3, 1, 2, 4, 2, 5, 4])
assert.deepEqual(mesh.triangles.normals, [
  [-0.6, 0, 0.8], [0, 0, 1], [0.6, 0, 0.8],
  [-0.6, 0, 0.8], [0, 0, 1], [0.6, 0, 0.8],
].map(vector => vector.map(Math.fround)))
assert.deepEqual(mesh.matrix.slice(12, 15), [1.25, 2, 3])
assert.equal(primitive.kind, 'SphereGeometry')
assert.equal(primitive.triangles, undefined)
const plain = strip.replace(/  geometry.setAttribute\('normal'[\s\S]*?\n  export default/, '\n  export default')
assert.deepEqual(frame(await load(plain)).parts[0].triangles, { positions: mesh.triangles.positions })
await assert.rejects(() => load(strip.replace('0, 1, 3,', '0, 1, 99,')), /index outside its positions/)
await assert.rejects(() => load(strip.replace('2, 5, 4]', '2, 5]')), /complete triangles/)
await assert.rejects(() => load(strip.replace("geometry.setIndex", "geometry.getAttribute('normal').count = 4; geometry.setIndex")),
  /one normal per position/)
console.log('Static BufferGeometry trial passed')

// Rebuild a skinned vertex the way RealityKit does: Σ weight · joint · inverse bind pose, then the entity.
const THREE = await import('three')
function skinned(part, i) {
  const { positions, skin } = part.triangles
  const local = new THREE.Vector3()
  skin.joints[i].forEach((joint, c) => {
    const weight = skin.weights[i][c]
    if (weight === 0) return
    const matrix = new THREE.Matrix4().fromArray(part.joints[joint])
      .multiply(new THREE.Matrix4().fromArray(skin.inverseBindPoses[joint]))
    local.addScaledVector(new THREE.Vector3(...positions[i]).applyMatrix4(matrix), weight)
  })
  return local.applyMatrix4(new THREE.Matrix4().fromArray(part.matrix)).toArray()
}
const near = (actual, expected, tolerance = 1e-6) => actual.forEach((value, i) =>
  assert.ok(Math.abs(value - expected[i]) < tolerance, `${actual} ≠ ${expected}`))

const hinge = `
  import { useLayoutEffect, useMemo, useRef } from 'react'
  import { useFrame } from '@react-three/fiber'
  import { DragControls } from '@react-three/drei'
  import { Bone, BufferGeometry, Float32BufferAttribute, Skeleton, Uint16BufferAttribute, Vector3 } from 'three'
  const geometry = new BufferGeometry()
  geometry.setAttribute('position', new Float32BufferAttribute([0, 0, 0, 0.1, 0, 0, 0.2, 0, 0, 0, 0.05, 0, 0.1, 0.05, 0, 0.2, 0.05, 0], 3))
  geometry.setAttribute('normal', new Float32BufferAttribute([0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1], 3))
  geometry.setAttribute('skinIndex', new Uint16BufferAttribute([0, 0, 0, 0, 0, 1, 0, 0, 1, 7, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 1, 0, 0, 0], 4))
  geometry.setAttribute('skinWeight', new Float32BufferAttribute([1, 0, 0, 0, 0.5, 0.5, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0.5, 0.5, 0, 0, 1, 0, 0, 0], 4))
  geometry.setIndex([0, 1, 3, 1, 4, 3, 1, 2, 4, 2, 5, 4])
  export default function Scene() {
    const mesh = useRef(null), probe = useRef(null)
    const [root, tip, skeleton] = useMemo(() => {
      const root = new Bone(), tip = new Bone()
      tip.position.x = 0.1
      root.add(tip)
      return [root, tip, new Skeleton([root, tip])]
    }, [])
    useLayoutEffect(() => { mesh.current.bind(skeleton) }, [])
    useFrame(({ clock }) => {
      tip.rotation.set(0, 0.3 * clock.elapsedTime, clock.elapsedTime)
      root.position.y = 0.01 * clock.elapsedTime
      mesh.current.updateMatrixWorld(true)
      probe.current.position.copy(mesh.current.localToWorld(mesh.current.getVertexPosition(5, new Vector3())))
    })
    return <>
      <group position={[1, 2, 3]} rotation={[0, 0.4, 0]} scale={2}>
        <skinnedMesh ref={mesh} geometry={geometry} position={[0.1, 0, 0]}>
          <meshBasicMaterial color="orange" />
          <primitive object={root} />
        </skinnedMesh>
      </group>
      <DragControls name="probe"><mesh ref={probe}><sphereGeometry args={[0.001]} /><meshBasicMaterial /></mesh></DragControls>
    </>
  }`
const hinged = await load(hinge)
const bindFrame = frame(hinged)
const hingePart = bindFrame.parts.find(part => part.triangles?.skin)
assert.equal(hingePart.kind, 'BufferGeometry')
assert.deepEqual(hingePart.triangles.indices, [0, 1, 3, 1, 4, 3, 1, 2, 4, 2, 5, 4])
assert.equal(hingePart.triangles.normals.length, 6)
assert.deepEqual(hingePart.triangles.skin.joints[2], [1, 0, 0, 0], 'a zero weight keeps a safe index')
assert.equal(hingePart.joints.length, 2)
// In the bind pose every vertex is where the static mesh would put it.
near(skinned(hingePart, 5), new THREE.Vector3(...hingePart.triangles.positions[5])
  .applyMatrix4(new THREE.Matrix4().fromArray(hingePart.matrix)).toArray())
for (const t of [0.5, 1.25, 2]) {
  hinged.advance(t)
  const now = frame(hinged)
  const part = now.parts.find(part => part.triangles?.skin)
  assert.deepEqual(part.triangles, hingePart.triangles, 'skinned geometry stays static')
  near(skinned(part, 5), now.positions.probe)
  assert.notDeepEqual(part.joints, hingePart.joints)
}
await assert.rejects(() => load(hinge.replace('0, 1, 0, 0, 1, 0, 0, 0], 4)', '0, 1, 0, 0, 2, 0, 0, 0], 4)')), /skinIndex outside its skeleton/)
await assert.rejects(() => load(hinge.replace(/  geometry.setAttribute\('skinWeight'.*\n/, '')), /four skinIndex and skinWeight/)
await assert.rejects(() => load(hinge.replace("useLayoutEffect(() => { mesh.current.bind(skeleton) }, [])", '')), /Skeleton with bones/)

const wings = await readFile(new URL('../skinned-wings.jsx', import.meta.url), 'utf8')
const moth = await load(wings)
const bands = () => frame(moth).parts.filter(part => part.triangles?.skin)
const rest = bands()
assert.equal(rest.length, 7)
for (const part of rest) {
  assert.equal(part.joints.length, 7)
  assert.deepEqual(part.triangles.skin.inverseBindPoses, rest[0].triangles.skin.inverseBindPoses)
}
const width = 2 * 24 + 1
const lastRow = part => part.triangles.positions.length - width
const tipHeights = [], shoulderHeights = []
for (let step = 1; step <= 32; step++) {
  const t = step * 1.6 / 32
  moth.advance(t)
  const now = bands()
  now.forEach((part, b) => assert.deepEqual(part.triangles, rest[b].triangles))
  // Neighbouring bands share their boundary vertices, so any seam would show here.
  for (let b = 0; b + 1 < now.length; b++) {
    for (let c = 0; c < width; c++) near(skinned(now[b], lastRow(now[b]) + c), skinned(now[b + 1], c), 1e-6)
  }
  // Heights above the body centre, so the body's bob does not move the peaks.
  const centre = skinned(now[3], 24)[1]
  tipHeights.push(skinned(now[3], width - 1)[1] - centre)
  shoulderHeights.push(skinned(now[3], 24 + 8)[1] - centre)
}
const peak = values => values.indexOf(Math.max(...values))
assert.ok(peak(tipHeights) > peak(shoulderHeights), `tip peak ${peak(tipHeights)} should trail ${peak(shoulderHeights)}`)
console.log(`Wing peaks: shoulder step ${peak(shoulderHeights)}, tip step ${peak(tipHeights)} of 32`)
console.log('Skinned mesh trial passed')

// Lit materials: MeshStandardMaterial adds flat values; Basic frames are unchanged.
const litSource = await readFile(new URL('../lit-materials.jsx', import.meta.url), 'utf8')
const litParts = frame(await load(litSource)).parts
const [unlitSheet, litSheet] = litParts.filter(part => part.kind === 'BufferGeometry')
for (const key of ['material', 'roughness', 'metalness', 'emissive', 'emissiveIntensity']) assert.ok(!(key in unlitSheet), key)
assert.equal(litSheet.material, 'standard')
assert.equal(litSheet.roughness, 0.35)
assert.equal(litSheet.metalness, 0)
assert.deepEqual(litSheet.color, unlitSheet.color)
assert.deepEqual(litSheet.triangles, unlitSheet.triangles, 'lit and unlit sheets share one smooth indexed geometry')
assert.equal(litSheet.triangles.normals.length, litSheet.triangles.positions.length)
assert.ok(litSheet.triangles.normals.some(n => Math.abs(n[0]) > 0.1), 'the normals follow the curved sheet')
const spheres = litParts.filter(part => part.kind === 'SphereGeometry')
assert.deepEqual(spheres.map(s => [s.material, s.roughness, s.metalness]), [
  ['standard', 0.9, 0], ['standard', 0.15, 0], ['standard', 0.25, 1], ['standard', 0.4, 0], ['standard', 0.6, 0]])
assert.equal(spheres[3].opacity, 0.5)
assert.deepEqual(spheres.map(s => s.emissiveIntensity), [undefined, undefined, undefined, undefined, 1.5])
assert.ok(spheres[4].emissive[0] > 0.9 && spheres[4].emissive[2] < 0.02)
const litWing = frame(await load(await readFile(new URL('../lit-skinned-wing.jsx', import.meta.url), 'utf8'))).parts
  .find(part => part.triangles?.skin)
assert.equal(litWing.material, 'standard')
assert.equal(litWing.triangles.normals.length, litWing.triangles.positions.length)
assert.equal(litWing.joints.length, 7)

// An unchanged lit material keeps a drag on the compact transform path; a material change sends a full drawing.
const litChanging = changing.replace(
  "<meshBasicMaterial color={pos[0] > 2 ? 'blue' : 'red'} />",
  "<meshStandardMaterial color=\"red\" roughness={pos[0] > 2 ? 0.2 : 0.7} metalness={0.5} />")
assert.notEqual(litChanging, changing)
const litDrag = await load(litChanging)
litDrag.input({ kind: 'begin', name: 'point' })
litDrag.snapshot('begin')
for (const [x, count] of [[1, 1], [1, 0], [3, null]]) {
  litDrag.input({ kind: 'move', name: 'point', delta: [x, 0, 0] })
  const { transforms } = readMove(litDrag)
  assert.equal(transforms ? Object.keys(transforms).length : null, count)
}
console.log('Lit material trial passed')
