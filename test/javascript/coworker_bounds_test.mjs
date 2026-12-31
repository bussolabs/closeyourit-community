import assert from "node:assert/strict"
import { readFile } from "node:fs/promises"
import test from "node:test"

const load = async (path) =>
  import(`data:text/javascript;base64,${Buffer.from(await readFile(new URL(path, import.meta.url))).toString("base64")}`)
const T = await load("../../vendor/javascript/three.js")
const { createWorld } = await load("../../app/javascript/coworker_office/world.js")
const { viewBounds } = await load("../../app/javascript/coworker_office/bounds.js")

test("all four view corners stay inside the hills at maximum zoom out and pan", () => {
  const world = createWorld(T, { landscaped: true })
  world.update(0, 0)
  const bounds = new T.Box3().setFromObject(world.group)
  const limit = 124
  assert.ok(bounds.min.x <= -limit && bounds.max.x >= limit)
  assert.ok(bounds.min.z <= -limit && bounds.max.z >= limit)
  for (const aspect of [390 / 744, 1484 / 703, 3.2]) {
    for (const angle of [1.11, -1.32, ...Array.from({ length: 36 }, (_, i) => (i * Math.PI) / 18)]) {
      for (const elevation of [0.19, 0.252, 0.477, 0.887, 1.399]) {
        const eye = new T.Vector3().setFromSphericalCoords(1, Math.PI / 2 - elevation, angle)
        const right = new T.Vector3().crossVectors(new T.Vector3(0, 1, 0), eye).normalize()
        const up = new T.Vector3().crossVectors(eye, right)
        const { maxSpan, widthX, widthZ, extentX, extentZ } = viewBounds(
          eye,
          aspect,
          limit,
          bounds,
          1.08,
          Math.max(51.7, 75 / aspect),
        )
        assert.ok(maxSpan > 0)
        for (const x of [-1, 1])
          for (const y of [-1, 1])
            for (const plane of [bounds.min.y, bounds.max.y]) {
              const corner = right
                .clone()
                .multiplyScalar((x * aspect * maxSpan) / 2)
                .addScaledVector(up, (y * maxSpan) / 2)
              corner.addScaledVector(eye, (plane - 1.08 - corner.y) / eye.y)
              assert.ok(Math.abs(corner.x) + widthX - maxSpan * extentX <= limit + 1e-8)
              assert.ok(Math.abs(corner.z) + widthZ - maxSpan * extentZ <= limit + 1e-8)
            }
      }
    }
  }
  world.dispose()
})
