// The same smooth sheet drawn unlit (left) and lit (right), and a row of lit spheres
// showing roughness, metalness, opacity and emission. The room lights the lit meshes.
import { BufferGeometry, Float32BufferAttribute } from 'three'

const COLUMNS = 12, ROWS = 8
const WIDTH = 0.16, HEIGHT = 0.11

// One indexed grid with shared vertices, so computeVertexNormals gives smooth normals.
function sheet() {
  const positions = [], index = []
  for (let r = 0; r <= ROWS; r++) {
    for (let c = 0; c <= COLUMNS; c++) {
      const u = c / COLUMNS, v = r / ROWS
      const x = (u - 0.5) * WIDTH, y = (v - 0.5) * HEIGHT
      positions.push(x, y, 0.018 * Math.sin(2.4 * Math.PI * u) * Math.cos(1.6 * Math.PI * (v - 0.5)) + 0.02 * Math.cos(Math.PI * (u - 0.5)))
    }
  }
  for (let r = 0; r < ROWS; r++) {
    for (let c = 0; c < COLUMNS; c++) {
      const a = r * (COLUMNS + 1) + c, b = a + 1, d = a + COLUMNS + 1, e = d + 1
      index.push(a, b, d, b, e, d)
    }
  }
  const geometry = new BufferGeometry()
  geometry.setAttribute('position', new Float32BufferAttribute(positions, 3))
  geometry.setIndex(index)
  geometry.computeVertexNormals()
  return geometry
}

const SHEET = sheet()
const COLOR = '#3f9fd8'
const SPHERES = [
  { label: 'rough', props: { roughness: 0.9, metalness: 0 } },
  { label: 'glossy', props: { roughness: 0.15, metalness: 0 } },
  { label: 'metal', props: { roughness: 0.25, metalness: 1, color: '#e8c27a' } },
  { label: 'half opaque', props: { roughness: 0.4, metalness: 0, opacity: 0.5, transparent: true } },
  { label: 'emissive', props: { roughness: 0.6, metalness: 0, color: '#331a08', emissive: '#ff7a1a', emissiveIntensity: 1.5 } },
]

export default function Scene() {
  return <group rotation={[-0.25, 0, 0]}>
    <mesh geometry={SHEET} position={[-0.095, 0.06, 0]}>
      <meshBasicMaterial color={COLOR} />
    </mesh>
    <mesh geometry={SHEET} position={[0.095, 0.06, 0]}>
      <meshStandardMaterial color={COLOR} roughness={0.35} metalness={0} />
    </mesh>
    {SPHERES.map(({ label, props }, i) =>
      <mesh key={label} position={[(i - 2) * 0.055, -0.045, 0]}>
        <sphereGeometry args={[0.02, 32, 24]} />
        <meshStandardMaterial color="#d8dde6" {...props} />
      </mesh>)}
  </group>
}
