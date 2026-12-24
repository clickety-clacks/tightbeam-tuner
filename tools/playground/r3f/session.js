import * as THREE from 'three'
import { load } from './runtime.jsx'

const marker = object => object.userData.tuner
const matrixPosition = object => new THREE.Vector3().setFromMatrixPosition(object.matrix)

function triangleMesh(geometry) {
  function vectors(attribute, name) {
    if (!attribute || attribute.itemSize !== 3) {
      throw new Error(`BufferGeometry needs three components per ${name}`)
    }
    return Array.from({ length: attribute.count }, (_, i) => {
      const vector = [attribute.getX(i), attribute.getY(i), attribute.getZ(i)]
      if (!vector.every(Number.isFinite)) throw new Error(`BufferGeometry has a nonfinite ${name}`)
      return vector
    })
  }

  const positions = vectors(geometry.getAttribute('position'), 'position')
  const normal = geometry.getAttribute('normal')
  const normals = normal ? vectors(normal, 'normal') : undefined
  if (normals && normals.length !== positions.length) {
    throw new Error('BufferGeometry needs one normal per position')
  }
  const index = geometry.getIndex()
  if (index && index.itemSize !== 1) throw new Error('BufferGeometry needs one value per index')
  const indices = index ? Array.from(index.array) : undefined
  const count = indices?.length ?? positions.length
  if (count < 3 || count % 3 !== 0) throw new Error('BufferGeometry needs complete triangles')
  if (indices?.some(i => !Number.isInteger(i) || i < 0 || i >= positions.length)) {
    throw new Error('BufferGeometry has an index outside its positions')
  }
  return { positions, normals, indices }
}

// Three.js skins a vertex as bindMatrixInverse · Σ weight · bone.matrixWorld · boneInverse · bindMatrix.
// The static half goes to RealityKit as each joint's inverse bind pose and the moving half as
// its transform relative to the mesh. RealityKit reuses the native mesh between joint updates.
function skin(mesh, count) {
  const { geometry, skeleton } = mesh
  if (!skeleton?.bones.length) throw new Error('SkinnedMesh needs a Skeleton with bones')
  const index = geometry.getAttribute('skinIndex')
  const weight = geometry.getAttribute('skinWeight')
  if (index?.itemSize !== 4 || weight?.itemSize !== 4) {
    throw new Error('SkinnedMesh needs four skinIndex and skinWeight components per vertex')
  }
  if (index.count !== count || weight.count !== count) {
    throw new Error('SkinnedMesh needs one skinIndex and skinWeight per position')
  }
  const bones = skeleton.bones.length
  const joints = [], weights = []
  for (let i = 0; i < count; i++) {
    const vertexJoints = [], vertexWeights = []
    for (let c = 0; c < 4; c++) {
      const w = weight.getComponent(i, c)
      let j = index.getComponent(i, c)
      if (!Number.isFinite(w)) throw new Error('SkinnedMesh has a nonfinite skinWeight')
      // Three.js skips an influence with no weight, whatever its index.
      if (w === 0) j = 0
      else if (!Number.isInteger(j) || j < 0 || j >= bones) throw new Error('SkinnedMesh has a skinIndex outside its skeleton')
      vertexJoints.push(j)
      vertexWeights.push(w)
    }
    joints.push(vertexJoints)
    weights.push(vertexWeights)
  }
  const inverseBindPoses = skeleton.bones.map((_, i) =>
    new THREE.Matrix4().multiplyMatrices(skeleton.boneInverses[i], mesh.bindMatrix).toArray())
  return { joints, weights, inverseBindPoses }
}

const jointPoses = mesh => mesh.skeleton.bones.map(bone =>
  new THREE.Matrix4().multiplyMatrices(mesh.bindMatrixInverse, bone?.matrixWorld ?? new THREE.Matrix4()).toArray())

// A MeshStandardMaterial draws with RealityKit's physically based material. Its values stay
// flat numbers and arrays so an unchanged material still compares equal during a drag.
function standard(material, part) {
  part.material = 'standard'
  part.roughness = material.roughness
  part.metalness = material.metalness
  if (material.emissive.r || material.emissive.g || material.emissive.b) {
    part.emissive = material.emissive.toArray()
    part.emissiveIntensity = material.emissiveIntensity
  }
}

function sameValues(a, b) {
  if (a === b) return true
  if (!Array.isArray(a) || !Array.isArray(b) || a.length !== b.length) return false
  for (let i = 0; i < a.length; i++) if (!sameValues(a[i], b[i])) return false
  return true
}

// A move can change anything. Only shorten a flat drawing when the same parts
// in the same slots still have identical appearance. Send handles in full so
// collision shapes and gesture state follow the usual path.
function transformChanges(before, parts) {
  if (before.length !== parts.length) return
  const transforms = Object.create(null)
  for (let i = 0; i < parts.length; i++) {
    const part = parts[i], old = before[i]
    if (part.id !== old.id || part.kind !== old.kind || part.handle !== old.handle ||
        part.kind === 'billboard' || part.kind === 'manipulation' || part.triangles) return
    if (part.handle) continue
    for (const key in part) {
      if (key !== 'matrix' && !sameValues(part[key], old[key])) return
    }
    for (const key in old) if (!(key in part)) return
    if (!sameValues(part.matrix, old.matrix)) transforms[part.id] = part.matrix
  }
  return transforms
}

export async function openScene(source, moves, honorReset = false) {
  const runtime = await load(source)
  const { scene, flush } = runtime
  const resetsMoves = honorReset && runtime.declaration.reset
  const active = new Map()

  function check() {
    if (runtime.error) throw runtime.error
    scene.updateMatrixWorld(true)
  }

  function handles() {
    check()
    const found = new Map()
    scene.traverse(object => {
      if (marker(object)?.kind !== 'grab') return
      if (!object.name.trim()) throw new Error('DragControls needs a name')
      if (found.has(object.name)) throw new Error(`Duplicate DragControls name: ${object.name}`)
      found.set(object.name, object)
    })
    return found
  }

  function replay(entries) {
    for (const { name, to } of entries) {
      const object = handles().get(name)
      if (!object) continue
      const grab = marker(object).grab
      const delta = new THREE.Vector3(...to).sub(matrixPosition(object))
      flush(() => grab.begin())
      check()
      flush(() => grab.move(delta))
      check()
      flush(() => grab.end())
      check()
    }
  }

  function input({ kind, name, delta }) {
    const object = handles().get(name)
    if (!object) {
      active.delete(name)
      return null
    }
    const grab = marker(object).grab
    switch (kind) {
    case 'begin':
      active.set(name, {
        start: matrixPosition(object),
        toParent: new THREE.Matrix3().setFromMatrix4(object.parent.matrixWorld.clone().invert()),
      })
      flush(() => grab.begin())
      break
    case 'move': {
      const hold = active.get(name)
      if (!hold) return null
      const movement = new THREE.Vector3(...delta).applyMatrix3(hold.toParent)
      flush(() => grab.move(movement))
      check()
      return { name, to: hold.start.clone().add(movement).toArray() }
    }
    case 'end':
      active.delete(name)
      flush(() => grab.end())
      break
    }
    check()
    return null
  }

  // Swift serializes inputs through application. A refresh, load or replay
  // breaks the chain and always returns a complete drawing.
  let previous
  function snapshot(gesture) {
    const positions = Object.create(null)
    const parts = []
    const bounds = new Map()
    const names = new Set()
    for (const [name, handle] of handles()) {
      names.add(name)
      positions[name] = handle.getWorldPosition(new THREE.Vector3()).toArray()
    }
    function visit(object, key, handle, billboard, manipulation) {
      if (!object.visible) return
      const mark = marker(object)
      let part
      const parentBillboard = billboard
      switch (mark?.kind) {
      case 'grab': handle = object.name; break
      case 'manipulation':
        if (!object.name.trim()) throw new Error('ManipulationControls needs a name')
        if (names.has(object.name)) throw new Error(`Duplicate scene control name: ${object.name}`)
        if (handle || billboard || manipulation) {
          throw new Error('Place ManipulationControls outside other controls and billboards')
        }
        names.add(object.name)
        manipulation = key
        parts.push({ id: key, kind: 'manipulation', name: object.name, matrix: object.matrixWorld.toArray() })
        break
      case 'billboard':
        billboard = key
        parts.push({ id: key, kind: 'billboard', billboard: parentBillboard, manipulation, matrix: object.matrixWorld.toArray() })
        break
      case 'line': {
        part = { kind: 'line', points: mark.points.map(p => p.toArray()), width: mark.width,
          worldUnits: mark.worldUnits, opacity: mark.opacity, color: mark.color, softness: mark.softness, glow: mark.glow }
        break
      }
      case 'text': case 'icon':
        part = { ...mark }
        break
      case 'curveText':
        part = { ...mark, points: mark.points.map(point => point.toArray()) }
        break
      default:
        if (object.isMesh) {
          const geometry = object.geometry
          const material = object.material
          if (!material.color || material.map || material.alphaMap) {
            throw new Error(`${material.type} with this material configuration is not available`)
          }
          const parameters = geometry.parameters
          if (!object.isSkinnedMesh && ['SphereGeometry', 'CircleGeometry', 'PlaneGeometry'].includes(geometry.type)) {
            if (geometry.type === 'CircleGeometry' && parameters.thetaLength < 2 * Math.PI) {
              throw new Error('Partial CircleGeometry is not available')
            }
            if (geometry.type === 'SphereGeometry' &&
                (parameters.phiLength < 2 * Math.PI || parameters.thetaStart !== 0 || parameters.thetaLength < Math.PI)) {
              throw new Error('Partial SphereGeometry is not available')
            }
            part = { kind: geometry.type, radius: parameters.radius, width: parameters.width, height: parameters.height }
          } else if (geometry.isBufferGeometry) {
            part = { kind: 'BufferGeometry', triangles: triangleMesh(geometry) }
            if (object.isSkinnedMesh) {
              part.triangles.skin = skin(object, part.triangles.positions.length)
              part.joints = jointPoses(object)
            }
          } else {
            throw new Error(`${geometry.type} is not available`)
          }
          part.opacity = material.opacity
          part.color = material.color
          if (material.type === 'MeshStandardMaterial') standard(material, part)
        } else if (!object.isScene && !object.isGroup && !object.isLight && !object.isBone && object.type !== 'Object3D') {
          throw new Error(`${object.type} is not available`)
        }
      }
      if (part) {
        const color = part.color?.isColor ? part.color : new THREE.Color(part.color)
        parts.push({ ...part, id: key, handle, billboard, manipulation, matrix: object.matrixWorld.toArray(),
          color: color.toArray() })
        if (handle) {
          const box = bounds.get(handle) ?? new THREE.Box3()
          if (object.isMesh) {
            if (!object.geometry.boundingBox) object.geometry.computeBoundingBox()
            box.union(object.geometry.boundingBox.clone().applyMatrix4(object.matrixWorld))
          } else if (mark.points) {
            for (const point of mark.points) box.expandByPoint(point.clone().applyMatrix4(object.matrixWorld))
          } else {
            box.expandByPoint(object.getWorldPosition(new THREE.Vector3()))
          }
          bounds.set(handle, box)
        }
      }
      object.children.forEach((child, index) => visit(child, `${key}/${index}`, handle, billboard, manipulation))
    }
    visit(scene, '', undefined, undefined)
    for (const [handle, box] of bounds) positions[handle] = box.getCenter(new THREE.Vector3()).toArray()
    const transforms = gesture === 'move' && previous ? transformChanges(previous, parts) : undefined
    previous = gesture === 'begin' || gesture === 'move' ? parts : undefined
    return {
      parts: transforms ? parts.filter(part => part.handle) : parts, transforms, positions,
      hasFrames: runtime.hasFrames, resetsMoves, draggable: runtime.declaration.draggable, subscribe: runtime.declaration.subscribe,
    }
  }

  if (!resetsMoves) replay(moves)
  // Validate drawing before this scene can replace the current one.
  snapshot()
  function advance(seconds, input, activityDelta) {
    if (seconds !== null && (runtime.hasFrames || input !== undefined)) flush(() => runtime.frame(seconds, input, activityDelta))
    return snapshot()
  }
  return { input, replay, snapshot, advance }
}
