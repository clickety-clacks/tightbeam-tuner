import * as React from 'react'
import * as jsxRuntime from 'react/jsx-runtime'
import * as THREE from 'three'
import * as Fiber from '@react-three/fiber'
import * as Drei from './drei.jsx'
import { transform } from 'sucrase'
Fiber.extend(THREE)
const named = (mod, name) => new Proxy(mod, { get(t, k) { if (k in t || typeof k === 'symbol' || k === '__esModule' || k === 'default') return k === 'default' ? (t.default ?? t) : t[k]
  throw new Error(`${name} has no "${String(k)}" here. It has: ${Object.keys(t).join(', ')}`) } })
const mods = { react: React, three: THREE, '@react-three/fiber': named({ useFrame: Fiber.useFrame, useThree: Fiber.useThree, extend: Fiber.extend }, '@react-three/fiber'), '@react-three/drei': named(Drei, '@react-three/drei'), 'react/jsx-runtime': jsxRuntime }
const req = n => { if (n in mods) return mods[n]; throw new Error(`cannot import "${n}". Scenes can import: ${Object.keys(mods).slice(0, 4).join(', ')}`) }
const gl = { render() {}, setPixelRatio() {}, setSize() {}, dispose() {}, shadowMap: {}, xr: { addEventListener() {}, removeEventListener() {} }, domElement: {} }
export async function load(source) {
  const code = transform(source, { transforms: ['jsx', 'typescript', 'imports'], jsxRuntime: 'classic', production: true }).code
  const m = { exports: {} }
  new Function('require', 'module', 'exports', 'React', 'THREE', code)(req, m, m.exports, React, THREE)
  const { default: Scene, reset, draggable, subscribe = [] } = m.exports
  if (!Scene) throw new Error('the file must export default a component')
  if (!Array.isArray(subscribe) || subscribe.some(name => typeof name !== 'string')) {
    throw new Error('subscribe must be an array of Tuner source names')
  }
  const declaration = { reset: reset === true, draggable: draggable === true, subscribe: [...new Set(subscribe)] }
  let tunerFrame = null
  const windowActivity = Object.create(null)
  const getTunerFrame = () => tunerFrame
  let error = null
  const root = Fiber.createRoot({ width: 1, height: 1, style: {}, addEventListener() {}, removeEventListener() {} })
  await root.configure({ gl, frameloop: 'never', size: { width: 1000, height: 1000, top: 0, left: 0 }, dpr: 1, camera: { position: [0, 0, .6] } })
  class Catch extends React.Component { state = {}; static getDerivedStateFromError(e) { return { e } } componentDidCatch(e) { error = e } render() { return this.state.e ? null : this.props.children } }
  let store
  Fiber.flushSync(() => { store = root.render(React.createElement(Catch, null, React.createElement(Scene, { getTunerFrame }))) })
  const s = { get error() { return error }, get scene() { return store.getState().scene }, get hasFrames() { return store.getState().internal.subscribers.length > 0 }, declaration, flush(f) { Fiber.flushSync(f) }, frame(t, input, activityDelta) {
    if (input !== undefined) {
      if (activityDelta !== undefined) {
        for (const [id, activity] of Object.entries(JSON.parse(activityDelta))) {
          if (activity === null) delete windowActivity[id]
          else windowActivity[id] = freeze(activity)
        }
      }
      const sample = JSON.parse(input)
      for (const window of sample.sources.windows ?? []) {
        const activity = windowActivity[window.id]
        if (activity !== undefined) window.activity = activity
      }
      tunerFrame = freeze(sample)
    }
    Fiber.advance(t)
  } }
  return s
}
function freeze(value) {
  if (value !== null && typeof value === 'object' && !Object.isFrozen(value)) {
    for (const child of Object.values(value)) freeze(child)
    Object.freeze(value)
  }
  return value
}
export { THREE }
