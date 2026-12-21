import { useState } from 'react'
import { Color, Vector3, Matrix4, CurvePath, CubicBezierCurve3 } from 'three'
import { DragControls, Line } from '@react-three/drei'

// Each tangent is two free points. The curve passes through their midpoint.
const START = [
  { in: new Vector3(-0.24, -0.07, 0.02), out: new Vector3(-0.14, 0.05, -0.02) },
  { in: new Vector3(-0.06, 0.07, 0.04), out: new Vector3(0.06, -0.03, -0.04) },
  { in: new Vector3(0.14, -0.06, -0.02), out: new Vector3(0.22, 0.06, 0.03) },
]

const CURVE_STYLE = {
  color: new Color().setRGB(1, 0.95, 0.85),
  lineWidth: 0.005,
  worldUnits: true,
  softness: 0.2,
  glow: 0.4,
}

const middle = t => t.in.clone().add(t.out).multiplyScalar(0.5)

function buildCurve(tangents) {
  const path = new CurvePath()
  for (let i = 0; i < tangents.length - 1; i++) {
    const from = tangents[i]
    const to = tangents[i + 1]
    path.add(new CubicBezierCurve3(middle(from), from.out.clone(), to.in.clone(), middle(to)))
  }
  return path
}

function Handle({ name, position, onMove, children }) {
  return (
    <DragControls name={name} autoTransform={false} matrix={new Matrix4().setPosition(position)}
      onDrag={m => onMove(new Vector3().setFromMatrixPosition(m))}>
      {children}
    </DragControls>
  )
}

function Dot({ radius, color }) {
  return <mesh><sphereGeometry args={[radius, 32, 24]} /><meshBasicMaterial color={color} /></mesh>
}

export default function Scene() {
  const [tangents, setTangents] = useState(START)

  const change = (index, update) =>
    setTangents(all => all.map((t, i) => (i === index ? update(t) : t)))

  const moveWhole = (index, target) => change(index, t => {
    const delta = target.clone().sub(middle(t))
    return { in: t.in.clone().add(delta), out: t.out.clone().add(delta) }
  })

  const curve = buildCurve(tangents)

  return <>
    <Line points={curve.getPoints(64)} {...CURVE_STYLE} />
    {tangents.map((t, i) => (
      <group key={i}>
        <Line points={[t.in, t.out]} color="lightgray" lineWidth={0.0015} worldUnits />
        <Handle name={`tangent ${i + 1} in`} position={t.in} onMove={p => change(i, old => ({ ...old, in: p }))}>
          <Dot radius={0.01} color="orange" />
        </Handle>
        <Handle name={`tangent ${i + 1} out`} position={t.out} onMove={p => change(i, old => ({ ...old, out: p }))}>
          <Dot radius={0.01} color="hotpink" />
        </Handle>
        <Handle name={`tangent ${i + 1} middle`} position={middle(t)} onMove={p => moveWhole(i, p)}>
          <Dot radius={0.009} color="white" />
        </Handle>
      </group>
    ))}
  </>
}
