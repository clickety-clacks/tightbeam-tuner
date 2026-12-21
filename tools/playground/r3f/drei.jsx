// The Drei helpers scenes use, with Drei's own props, drawing nothing themselves:
// they leave plain three.js objects for the host to read.
import * as React from 'react'
import * as THREE from 'three'
import { useFrame, useThree } from '@react-three/fiber'
const v = p => p?.isVector3 ? p : p?.isVector2 ? new THREE.Vector3(p.x, p.y, 0) : new THREE.Vector3(...(Array.isArray(p) ? p : [p.x, p.y, p.z]))
const mark = (kind, data) => ({ userData: { tuner: { kind, ...data } } })
const groupProps = new Set([
  'name', 'position', 'rotation', 'quaternion', 'scale', 'matrix', 'matrixAutoUpdate', 'visible',
])
function checkProps(component, props) {
  for (const name of Object.keys(props)) {
    if (!groupProps.has(name)) throw new Error(`${component} does not support ${name}`)
  }
}

export const Line = React.forwardRef(function Line({ points, color = 'white', lineWidth = 1, linewidth, worldUnits, opacity = 1, transparent, segments, dashed, vertexColors, softness = 0, glow = 0, children, ...rest }, ref) {
  checkProps('Line', { ...rest, ...(dashed ? { dashed } : {}), ...(vertexColors ? { vertexColors } : {}) })
  return <group ref={ref} {...rest} {...mark('line', { points: points.map(v), color, width: linewidth ?? lineWidth, worldUnits: !!worldUnits, opacity, softness, glow })}>{children}</group>
})
export const CubicBezierLine = React.forwardRef(function CubicBezierLine({ start, end, midA, midB, segments = 20, ...rest }, ref) {
  return <Line ref={ref} {...rest} points={new THREE.CubicBezierCurve3(v(start), v(midA), v(midB), v(end)).getPoints(segments)} />
})
export const QuadraticBezierLine = React.forwardRef(function QuadraticBezierLine({ start, end, mid, segments = 20, ...rest }, ref) {
  const a = v(start), b = v(end), m = mid ? v(mid) : a.clone().lerp(b, .5).add(new THREE.Vector3(0, a.y - b.y, 0))
  return <Line ref={ref} {...rest} points={new THREE.QuadraticBezierCurve3(a, m, b).getPoints(segments)} />
})
export const CatmullRomLine = React.forwardRef(function CatmullRomLine({ points, closed = false, curveType = 'centripetal', tension = .5, segments = 20, ...rest }, ref) {
  return <Line ref={ref} {...rest} points={new THREE.CatmullRomCurve3(points.map(v), closed, curveType, tension).getPoints(points.length * segments)} />
})
export const Billboard = React.forwardRef(function Billboard({ children, follow = true, lockX, lockY, lockZ, ...props }, ref) {
  checkProps('Billboard', { ...props, ...(lockX ? { lockX } : {}), ...(lockY ? { lockY } : {}), ...(lockZ ? { lockZ } : {}) })
  return <group ref={ref} {...props} {...(follow && mark('billboard', {}))}>{children}</group>
})
const textOf = c => React.Children.toArray(c).filter(x => typeof x === 'string' || typeof x === 'number').join('')
export const Text = React.forwardRef(function Text({
  children, text, color = 'white', fontSize = .1, fillOpacity = 1, anchorX = 'center', anchorY = 'middle', ...props
}, ref) {
  checkProps('Text', props)
  return <group ref={ref} {...props} {...mark('text', {
    text: text ?? textOf(children), color, size: fontSize, opacity: fillOpacity,
    anchorX: typeof anchorX === 'string' ? anchorX : undefined,
    anchorY: typeof anchorY === 'string' ? anchorY : undefined,
    anchorXOffset: typeof anchorX === 'number' ? anchorX : undefined,
    anchorYOffset: typeof anchorY === 'number' ? anchorY : undefined,
  })} />
})
export const Icon = React.forwardRef(function Icon({ name, color = 'white', size = .02, opacity = 1, ...props }, ref) {
  checkProps('Icon', props)
  return <group ref={ref} {...props} {...mark('icon', { icon: name, color, size, opacity })} />
})
export const TextAlongCurve = React.forwardRef(function TextAlongCurve({
  curve, children, text, color = 'white', fontSize = .1, opacity = 1, offset = 0, ...props
}, ref) {
  checkProps('TextAlongCurve', props)
  return <group ref={ref} {...props} {...mark('curveText', {
    text: text ?? textOf(children), points: curve.getPoints(60).map(v), color, size: fontSize, opacity, offset,
  })} />
})
export function ManipulationControls({ name, position, rotation, scale, children, ...rest }) {
  checkProps('ManipulationControls', rest)
  return <group name={name} position={position} rotation={rotation} scale={scale}
    userData={{ tuner: { kind: 'manipulation' } }}>{children}</group>
}

// Same callbacks and matrices as Drei's, with the hand's 3D movement in place of the mouse on a plane.
export const DragControls = React.forwardRef(function DragControls({ autoTransform = true, matrix, axisLock, dragLimits, onHover, onDragStart, onDrag, onDragEnd, dragConfig, children, name, ...rest }, fRef) {
  checkProps('DragControls', { ...rest, ...(onHover ? { onHover } : {}), ...(dragConfig ? { dragConfig } : {}) })
  const ref = React.useRef(null), live = React.useRef({})
  live.current = { autoTransform, axisLock, dragLimits, onDragStart, onDrag, onDragEnd }
  React.useImperativeHandle(fRef, () => ref.current, [])
  React.useLayoutEffect(() => { if (matrix) ref.current.matrix = matrix }, [matrix])
  const grab = React.useMemo(() => {
    const start = new THREE.Vector3()
    return {
      begin() { const g = ref.current; g.matrix.decompose(start, new THREE.Quaternion(), new THREE.Vector3()); live.current.onDragStart?.(start) },
      move(total) { const g = ref.current, p = live.current, to = start.clone().add(total)
        if (p.axisLock) to[p.axisLock] = start[p.axisLock]
        if (p.dragLimits) ['x', 'y', 'z'].forEach((k, i) => { const l = p.dragLimits[i]; if (l) to[k] = Math.max(Math.min(to[k], l[1]), l[0]) })
        const was = g.matrix.clone(), wasW = g.matrixWorld.clone(), m = p.autoTransform ? g.matrix : g.matrix.clone()
        m.setPosition(to)
        p.onDrag?.(m, m.clone().multiply(was.invert()), g.matrixWorld, m.clone().multiply(wasW.invert())) },
      end() { live.current.onDragEnd?.() } } }, [])
  return <group ref={ref} {...rest} name={name} matrix={matrix} matrixAutoUpdate={false} userData={{ tuner: { kind: 'grab', grab } }}>{children}</group>
})
