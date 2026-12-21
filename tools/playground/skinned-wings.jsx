// A moth whose wings are one continuous skinned surface. Each wing hangs on a chain of
// three bones, and each bone swings a little later than the one before it, so the tips
// trail the root and the membrane bends smoothly instead of hinging.
import { useMemo } from 'react'
import { useFrame } from '@react-three/fiber'
import {
  Bone, BufferGeometry, Float32BufferAttribute, Group, Mesh, MeshBasicMaterial,
  SkinnedMesh, Skeleton, SphereGeometry, Uint16BufferAttribute,
} from 'three'

export const draggable = true

const SPAN = 0.16             // root to tip, meters
const JOINTS = [0.04, 0.08, 0.12]
const COLUMNS = 24            // per wing
const ROWS = 12               // leading edge to trailing edge
const PERIOD = 1.6            // seconds per wingbeat
const LAG = 0.7               // radians each bone trails its parent
const SWING = [0.5, 0.3, 0.3] // radians at the shoulder, middle and outer joints

// Leading-edge bands first, as in the enamel moth.
const BANDS = [
  { rows: 1, color: '#ffc66a' }, { rows: 2, color: '#a1ffea' }, { rows: 2, color: '#2acfd7' },
  { rows: 2, color: '#048eb6' }, { rows: 2, color: '#06669e' }, { rows: 2, color: '#0e3161' },
  { rows: 1, color: '#07162e' },
]

const smoothstep = (a, b, x) => {
  const t = Math.min(1, Math.max(0, (x - a) / (b - a)))
  return t * t * (3 - 2 * t)
}

// The chord at a span fraction u: swept forward and narrowing to a rounded point.
const leading = u => -0.03 - 0.1 * u ** 1.2
const trailing = u => 0.1 * (1 - u) - 0.11 * u * u

// Bones: 0 is the body, 1–3 the left wing, 4–6 the right wing.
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

// One band runs from the left tip across the body to the right tip, so it crosses every joint.
function band(first, rows) {
  const positions = [], joints = [], weights = [], index = []
  const width = 2 * COLUMNS + 1
  for (let r = 0; r <= rows; r++) {
    const v = (first + r) / ROWS
    for (let c = 0; c < width; c++) {
      const x = SPAN * (c - COLUMNS) / COLUMNS
      const u = Math.abs(x) / SPAN
      positions.push(x, 0, leading(u) + (trailing(u) - leading(u)) * v)
      const [j, w] = influences(x)
      joints.push(...j)
      weights.push(...w)
    }
  }
  for (let r = 0; r < rows; r++) {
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
  return geometry
}

function makeMoth() {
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
  const skeleton = new Skeleton(bones)
  const moth = new Group()
  let row = 0
  const meshes = BANDS.map(({ rows, color }) => {
    const mesh = new SkinnedMesh(band(row, rows), new MeshBasicMaterial({ color }))
    row += rows
    moth.add(mesh)
    return mesh
  })
  // Bind every band to the same skeleton in the pose built above.
  meshes[0].add(body)
  meshes[0].bind(skeleton)
  for (const mesh of meshes.slice(1)) mesh.bind(skeleton, meshes[0].bindMatrix)
  // The thorax and head are rigid parts carried by the body bone.
  for (const [z, radius, color] of [[0.012, 0.014, '#ffb14e'], [-0.02, 0.011, '#ffe483'], [0.05, 0.01, '#ff7134']]) {
    const part = new Mesh(new SphereGeometry(radius, 16, 12), new MeshBasicMaterial({ color }))
    part.position.z = z
    part.scale.set(0.8, 0.8, z > 0.03 ? 2.6 : 1.2)
    body.add(part)
  }
  return { moth, bones }
}

export default function Scene() {
  const { moth, bones } = useMemo(makeMoth, [])
  useFrame(({ clock }) => {
    const phase = 2 * Math.PI * clock.elapsedTime / PERIOD
    bones[0].position.y = 0.008 * Math.sin(phase - Math.PI / 2)
    for (let k = 0; k < 3; k++) {
      const angle = SWING[k] * Math.sin(phase - LAG * k)
      bones[1 + k].rotation.z = -angle
      bones[4 + k].rotation.z = angle
    }
  })
  return <primitive object={moth} rotation={[0.35, 0, 0]} />
}
