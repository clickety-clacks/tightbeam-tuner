import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { Worker } from 'node:worker_threads'
import vm from 'node:vm'

const runtime = await readFile(new URL('../../../ios/TightbeamTunerVision/Playground/scene-runtime.js', import.meta.url), 'utf8')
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
const first = drag(original, end, [0, 0.1, 0])
const second = drag(original, middle, [0, 0, 0.06])
const edited = await load(source.replace('0.14, -0.06', '0.24, -0.06'), [first, second])
close(at(edited, end), at(original, end))
close(at(edited, middle), at(original, middle))
close(at(edited, 'tangent 3 in'), [0.24, -0.06, -0.02])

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
