// One continuous skinned surface — two wings and the body between them — drawn with a lit
// MeshStandardMaterial. Its normals are smooth across every joint and bend with the bones.
// Set LIT to false to draw the same surface unlit for comparison.
import { useMemo } from 'react'
import { useFrame } from '@react-three/fiber'
import {
  Bone, BufferGeometry, Float32BufferAttribute, MeshBasicMaterial, MeshStandardMaterial,
  SkinnedMesh, Skeleton, Uint16BufferAttribute,
} from 'three'

const LIT = true
const SPAN = 0.16
const JOINTS = [0.04, 0.08, 0.12]
const COLUMNS = 24            // per wing
const ROWS = 12
const PERIOD = 1.6
const LAG = 0.7
const SWING = [0.5, 0.3, 0.3]

const smoothstep = (a, b, x) => {
  const t = Math.min(1, Math.max(0, (x - a) / (b - a)))
  return t * t * (3 - 2 * t)
}
const leading = u => -0.03 - 0.1 * u ** 1.2
const trailing = u => 0.1 * (1 - u) - 0.11 * u * u

function influences(x) {
  const s = Math.abs(x)
  const first = x < 0 ? 1 : 4
  const chain = [0, first, first + 1, first + 2]
  const half = (JOINTS[1] - JOINTS[0]) / 2
  for (let k = 0; k < JOINTS.length; k++) {
    if (s < JOINTS[k] + half) {
      const outer = smoothstep(JOINTS[k] - half, JOINTS[k] + half, s)
      return [[chain[k], chain[k + 1], 0, 0], [1 - outer, outer, 0, 0]]
    }
  }
  return [[chain[3], 0, 0, 0], [1, 0, 0, 0]]
}

// A gentle camber gives the lighting something to show before the wings bend.
function membrane() {
  const positions = [], joints = [], weights = [], index = []
  const width = 2 * COLUMNS + 1
  for (let r = 0; r <= ROWS; r++) {
    const v = r / ROWS
    for (let c = 0; c < width; c++) {
      const x = SPAN * (c - COLUMNS) / COLUMNS
      const u = Math.abs(x) / SPAN
      positions.push(x, 0.012 * Math.sin(Math.PI * v) * (1 - 0.5 * u), leading(u) + (trailing(u) - leading(u)) * v)
      const [j, w] = influences(x)
      joints.push(...j)
      weights.push(...w)
    }
  }
  for (let r = 0; r < ROWS; r++) {
    for (let c = 0; c < width - 1; c++) {
      const a = r * width + c, b = a + 1, d = a + width, e = d + 1
      index.push(a, d, b, b, d, e)
    }
  }
  const geometry = new BufferGeometry()
  geometry.setAttribute('position', new Float32BufferAttribute(positions, 3))
  geometry.setAttribute('skinIndex', new Uint16BufferAttribute(joints, 4))
  geometry.setAttribute('skinWeight', new Float32BufferAttribute(weights, 4))
  geometry.setIndex(index)
  geometry.computeVertexNormals()
  return geometry
}

function makeWing() {
  const body = new Bone()
  const bones = [body]
  for (const side of [-1, 1]) {
    let parent = body, at = 0
    for (const joint of JOINTS) {
      const bone = new Bone()
      bone.position.x = side * (joint - at)
      parent.add(bone)
      bones.push(bone)
      parent = bone
      at = joint
    }
  }
  const material = LIT
    ? new MeshStandardMaterial({ color: '#4fb8d8', roughness: 0.45, metalness: 0.1 })
    : new MeshBasicMaterial({ color: '#4fb8d8' })
  const mesh = new SkinnedMesh(membrane(), material)
  mesh.add(body)
  mesh.bind(new Skeleton(bones))
  return { mesh, bones }
}

export default function Scene() {
  const { mesh, bones } = useMemo(makeWing, [])
  useFrame(({ clock }) => {
    const phase = 2 * Math.PI * clock.elapsedTime / PERIOD
    bones[0].position.y = 0.008 * Math.sin(phase - Math.PI / 2)
    for (let k = 0; k < 3; k++) {
      const angle = SWING[k] * Math.sin(phase - LAG * k)
      bones[1 + k].rotation.z = -angle
      bones[4 + k].rotation.z = angle
    }
  })
  return <primitive object={mesh} rotation={[0.35, 0, 0]} />
}
