import { useRef } from 'react'
import { useFrame } from '@react-three/fiber'
import { Billboard, Line, Text } from '@react-three/drei'

const TURN = 2 * Math.PI

// Sizes, distances and periods are compressed for tabletop viewing.
const PLANETS = [
  { name: 'Mercury', orbit: 0.076, size: 0.008, period: 7,  phase: 0.9, color: '#b8b1a8' },
  { name: 'Venus',   orbit: 0.118, size: 0.012, period: 11, phase: 2.8, color: '#efbe74' },
  { name: 'Earth',   orbit: 0.164, size: 0.013, period: 15, phase: 5.5, color: '#5baaff' },
  { name: 'Mars',    orbit: 0.209, size: 0.010, period: 20, phase: 1.7, color: '#f1805e' },
  { name: 'Jupiter', orbit: 0.266, size: 0.026, period: 29, phase: 3.6, color: '#e3ab89' },
  { name: 'Saturn',  orbit: 0.323, size: 0.022, period: 39, phase: 0.35, color: '#efcf8b' },
  { name: 'Uranus',  orbit: 0.377, size: 0.016, period: 52, phase: 4.6, color: '#7edbd7' },
  { name: 'Neptune', orbit: 0.430, size: 0.016, period: 66, phase: 2.4, color: '#829aff' },
]

const SEGMENTS = 64
const ORBITS = PLANETS.map(({ orbit }) => {
  const points = Array.from({ length: SEGMENTS }, (_, i) => {
    const angle = TURN * i / SEGMENTS
    return [orbit * Math.cos(angle), 0, orbit * Math.sin(angle)]
  })
  return [...points, points[0]]
})

function Body({ name, size, color }) {
  return <>
    <mesh>
      <sphereGeometry args={[size, 16, 12]} />
      <meshBasicMaterial color={color} />
    </mesh>
    <Billboard position={[0, size + 0.012, 0]}>
      <Text fontSize={0.016} color="#f4f7ff">{name}</Text>
    </Billboard>
  </>
}

function Planet({ planet }) {
  const { orbit, period, phase } = planet
  const body = useRef(null)

  useFrame(({ clock }) => {
    const angle = phase + TURN * clock.elapsedTime / period
    body.current.position.set(orbit * Math.cos(angle), 0, orbit * Math.sin(angle))
  })

  return <group ref={body} position={[orbit * Math.cos(phase), 0, orbit * Math.sin(phase)]}>
    <Body name={planet.name} size={planet.size} color={planet.color} />
  </group>
}

export const draggable = true

export default function Scene() {
  return <group position={[0, 0.12, 0]} rotation={[0.60, 0, 0]}>
    <Body name="Sun" size={0.041} color="#ffcc57" />
    {PLANETS.map((planet, i) => (
      <group key={planet.name}>
        <Line points={ORBITS[i]} color="#718aa6" opacity={0.55} lineWidth={0.0016} worldUnits />
        <Planet planet={planet} />
      </group>
    ))}
  </group>
}
