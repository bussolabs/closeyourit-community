import { terrainHeight, roadZ } from "coworker_office/world"
export function plantForest({
  T,
  V,
  cos,
  sin,
  TAU,
  shape,
  needles,
  jitter,
  crowns,
  softSphere,
  choose,
  cover,
  grassForms,
  rand,
  group,
  plot,
  swayPlant,
  world,
  thickets,
  flowers,
  slab,
  mesh,
  pebbles,
}) {
  {
    // Match the triangles of the one-unit terrain grid, including at the edges of tiles.
    const height = (x, z) => {
      const a = Math.floor(x),
        b = Math.floor(z),
        u = x - a,
        v = z - b
      const p = terrainHeight(a + 1, b),
        q = terrainHeight(a, b + 1)
      return u + v <= 1
        ? terrainHeight(a, b) * (1 - u - v) + p * u + q * v
        : terrainHeight(a + 1, b + 1) * (u + v - 1) + p * (1 - v) + q * (1 - u)
    }
    const shade = new T.Color(),
      local = new V()
    function append(g, geo, x, y, z, w, h, d, angle = 0, factor = 1) {
      const pos = geo.attributes.position,
        col = geo.attributes.color
      const c = cos(angle),
        s = sin(angle)
      const point = (i) => {
        const dx = pos.getX(i) * w,
          dz = pos.getZ(i) * d
        return [x + c * dx + s * dz, y + pos.getY(i) * h, z + c * dz - s * dx]
      }
      for (let i = 0; i < pos.count; i += 3) {
        shade.fromBufferAttribute(col, i).multiplyScalar(factor)
        g.face(point(i), point(i + 1), point(i + 2), shade)
      }
    }
    function beam(g, a, b, r, t, paint, sides = 8) {
      const dir = new V(...b).sub(new V(...a)).normalize()
      const u = new V(0.02, 0.01, 1).cross(dir).normalize(),
        v = dir.clone().cross(u)
      function ring(p, rad, i) {
        const f = (i / sides) * TAU
        return local
          .fromArray(p)
          .addScaledVector(u, rad * cos(f))
          .addScaledVector(v, rad * sin(f))
          .toArray()
      }
      for (let k = 0; k < sides; k++) {
        const l = ring(a, r, k),
          m = ring(a, r, k + 1),
          n = ring(b, t, k),
          o = ring(b, t, k + 1)
        shade.set(paint).multiplyScalar(1 + 0.102 * sin(3 * k))
        g.face(l, m, n, shade)
        g.face(m, o, n, shade)
      }
    }
    function specimen(n) {
      const wood = shape(),
        leaves = shape(),
        far = shape()
      const barkColor = n === 3 ? 0x70412a : 0x874c30
      beam(wood, [0, -0.31, 0], [0, 0.44, 0], 0.279, 0.193, barkColor, 10)
      beam(wood, [0, 0.44, 0], [0, n === 3 ? 4.7 : 3.37, 0], 0.193, 0.084, barkColor, 10)
      for (let j = 0; j < 7; j++) {
        const a = j * 2.399
        beam(wood, [0, 0.39, 0], [0.602 * sin(a), -0.24, 0.602 * cos(a)], 0.097, 0.022, barkColor, 6)
      }
      if (n === 3) {
        for (let j = 0; j < 4; j++) {
          const r = 1.46 - j * 0.258,
            y = 1.48 + j * 0.911 - 2.1
          append(leaves, needles[j], 0, y, 0, r, 1.19, r, j * 0.562)
          append(far, needles[j], 0, y, 0, r, 1.19, r, j * 0.562)
        }
      } else {
        const palette = [
          [0x357239, 0x569141, 0x8db748],
          [0x265f50, 0x337f61, 0x74a845],
          [0xbb6258, 0xe6887f, 0xffbbaf],
          [],
          [0xa04d22, 0xc86c23, 0xffbc38],
        ][n]
        const count = n === 2 ? 6 : 5
        for (let j = 0; j <= count; j++) {
          const a = (TAU * j) / count + jitter(0.149),
            r = j === count ? 0 : 0.896 + jitter(0.179)
          const dx = r * sin(a),
            dz = r * cos(a),
            h = j === count ? 3.53 : 2.545 + jitter(0.294),
            s = j === count ? 1.316 : 1.04 + jitter(0.175)
          if (r) beam(wood, [0, 1.22 + j * 0.106, 0], [dx, h, dz], 0.101, 0.049, barkColor)
          append(leaves, crowns[n], dx, h - 2.1, dz, s, s * (n === 1 ? 1.089 : 0.98), s, a, 0.94 + 0.051 * j)
          far.oval(dx, h - 2.1, dz, s * 1.07, s * 0.922, s * 1.084, palette[j === count ? 2 : j % 2], a, 0, softSphere)
          for (let k = 0; k < 5; k++)
            far.oval(
              dx + 0.672 * s * sin(k * 1.26),
              h - 1.727,
              dz + 0.672 * s * cos(k * 1.26),
              s * 0.55,
              s * 0.625,
              s * 0.55,
              palette[1 + (k % 2)],
            )
        }
      }
      const canopy = leaves.done()
      canopy.simple = far.done()
      return { wood: wood.done(), canopy }
    }
    const species = Array.from({ length: 5 }, (_, i) => specimen(i))
    const shrubs = Array.from({ length: 4 }, (_, j) => {
      const g = shape(),
        simple = shape()
      for (let k = 0; k < 4; k++) {
        const s = k === 3 ? 0.658 : 0.499,
          a = (k * TAU) / 3,
          r = k === 3 ? 0 : 0.487
        const x = r * sin(a),
          z = r * cos(a),
          y = k === 3 ? 0.614 : 0.301
        const pigment = [0x336944, 0x609340, 0x86ab48, 0x527c36][j]
        g.oval(x, y, z, s, s * 0.737, s, pigment, a, 0, softSphere)
        simple.oval(x, y, z, s, s * 0.837, s, pigment, a)
        for (let q = 0; q < 14; q++) {
          const b = q * 2.4,
            dx = sin(b) * s,
            dz = cos(b) * s
          g.blade(x + 0.767 * dx, y + s * 0.246, z + 0.767 * dz, b, 0.192, 0.15 + jitter(0.11), 0.144, choose(cover))
          if (j % 2 === 0 && q % 3 === 0)
            g.oval(x + 0.78 * dx, y + s * 0.461, z + 0.78 * dz, 0.065, 0.069, 0.061, j ? 0xffdb9c : 0xdb4531)
        }
      }
      const clump = g.done()
      clump.simple = simple.done()
      return clump
    })
    const grasses = Array.from({ length: 3 }, (_, j) => {
      const g = shape()
      for (let i = 0; i < 6; i++)
        append(g, grassForms[i], jitter(0.437), -0.041, jitter(0.433), 0.84, 0.687 + j * 0.169, 0.989, rand() * TAU)
      const form = g.done()
      form.simple = grassForms[j]
      return form
    })
    const field = group(0, 0, 0)
    const up = new V(0, 1, 0)
    function place(form, x, z, s, turn, move = false, dy = 0) {
      const y = height(x, z),
        g = group(x, y + dy, z, field)
      const o = plot(form, 0, 0, 0, s, turn, g)
      const normal = new V(height(x - 0.38, z) - height(x + 0.38, z), 0.76, height(x, z - 0.38) - height(x, z + 0.38)).normalize()
      o.quaternion.premultiply(new T.Quaternion().setFromUnitVectors(up, normal))
      o.groundCover = true
      if (move) swayPlant(o, g, 14)
      else o.skipPick = true
      return o
    }
    function woody(x, z, s, n, turn) {
      const y = height(x, z),
        root = group(x, y, z, field)
      root.rotation.y = turn
      root.scale.set(s, s * (1 + jitter(0.143)), s)
      const kind = species[n]
      plot(kind.wood, 0, 0, 0, 1, 0, root)
      const pivot = group(0, 2.1, 0, root)
      const crown = plot(kind.canopy, 0, 0, 0, 1, 0, pivot)
      swayPlant(crown, pivot, 23)
    }
    function allowed(x, z, padding) {
      if (Math.abs(x) > 127 - padding || Math.abs(z) > 127 - padding) return false
      if (Math.abs(z - roadZ(x)) < 4.53 + padding) return false
      if (Math.abs(x + 30) < 1.17 + padding && z >= 18 && z < 34) return false
      return Math.abs(x) > 34.87 + padding || z < -35.41 - padding || z > 28.96 + padding
    }
    // Tint ground vertices around the roots so contact shading follows the slope.
    const terrainTiles = new Map()
    for (const tile of world.group.children) {
      const geom = tile.children[0].geometry
      const p = geom.attributes.position
      terrainTiles.set([Math.round(p.getX(0) / 64), Math.round(p.getZ(0) / 64)].join(), geom)
    }
    function rootShadow(x, z, size) {
      const reach = 2.28 * size
      for (let px = Math.ceil(x - reach); px <= x + reach; px++)
        for (let pz = Math.ceil(z - reach); pz <= z + reach; pz++) {
          const d = Math.hypot(px - x, pz - z) / reach
          if (d >= 1) continue
          for (const a of px % 64 ? [Math.floor(px / 64)] : [px / 64, px / 64 - 1])
            for (const b of pz % 64 ? [Math.floor(pz / 64)] : [pz / 64, pz / 64 - 1]) {
              const colors = terrainTiles.get([a, b].join())?.attributes.color
              if (!colors) continue
              const i = px - 64 * a + 65 * (pz - 64 * b)
              shade.fromBufferAttribute(colors, i).multiplyScalar(1 - 0.55 * (1 - d * d) ** 2)
              colors.setXYZ(i, shade.r, shade.g, shade.b)
            }
        }
    }
    const treesByCell = new Map()
    function plantTree(x, z, kind, size) {
      if (!allowed(x, z, 1.7 * size)) return
      const a = Math.floor(x / 5),
        b = Math.floor(z / 5)
      for (let i = a - 1; i <= a + 1; i++)
        for (let j = b - 1; j <= b + 1; j++) {
          const others = treesByCell.get(i + "," + j) || []
          if (others.some((t) => Math.hypot(t.x - x, t.z - z) < (t.size + size) * 1.99)) return
        }
      const key = a + "," + b
      if (!treesByCell.has(key)) treesByCell.set(key, [])
      treesByCell.get(key).push({ x, z, size })
      woody(x, z, size, kind, rand() * TAU)
      rootShadow(x, z, size)
      for (let k = 0; k < 6; k++) {
        const a = rand() * TAU,
          r = (0.68 + rand() * 1.25) * size,
          xx = x + r * sin(a),
          zz = z + r * cos(a)
        if (!allowed(xx, zz, 0.52)) continue
        if (k === 0) place(choose(shrubs), xx, zz, 0.447 + rand() * 0.453, a, true)
        else if (k === 1) place(choose(thickets), xx, zz, 0.924, a, true)
        else place(choose(grasses), xx, zz, 0.57 + rand() * 0.371, a)
      }
    }
    // Keep a sunlit glade opposite the orchard gate.
    for (const args of [
      [-37.32, 1.48, 1, 0.95],
      [-37.67, 11.91, 0, 0.931],
      [-41.17, 4.12, 3, 0.872],
      [-41.627, 13.32, 4, 0.936],
      [-36.73, 18.614, 3, 0.923],
      [-38.97, -4.839, 0, 1.147],
    ])
      plantTree(...args)
    for (let x = -124; x <= 124; x += 4.367)
      for (let z = -124; z <= 124; z += 4.367) {
        const xx = x + jitter(1.477),
          zz = z + jitter(1.477)
        if (xx > -47 && xx < -35 && zz > -0.4 && zz < 15.24) continue
        const wave = sin(xx * 0.213 + cos(zz * 0.11)) + cos(zz * 0.246 + sin(xx * 0.158))
        if (rand() > 0.618 + wave * 0.213) continue
        const n = rand() < 0.248 ? 3 : choose([0, 0, 0, 1, 1, 1, 1, 4, 2])
        plantTree(xx, zz, n, 0.702 + rand() * 0.591)
      }
    function driftAt(x, z, kind, count) {
      for (let j = 0; j < count; j++) {
        const theta = j * 2.4,
          r = Math.sqrt(rand()) * 1.726
        const xx = x + r * sin(theta),
          zz = z + r * cos(theta) * 0.641
        if (!allowed(xx, zz, 0.412)) continue
        if (j === 0) place(choose(shrubs), xx, zz, 0.414 + rand() * 0.421, theta, true)
        else if (j % 4 === 0) place(choose(thickets), xx, zz, 0.477 + rand() * 0.493, theta, true)
        else if (j % 3 === 0) place(choose(grasses), xx, zz, 0.856, theta)
        else place(flowers[kind], xx, zz, 0.59 + rand() * 0.584, theta, true)
      }
    }
    for (let i = 0; i < 1100; i++) {
      const x = jitter(126),
        z = jitter(126)
      if (allowed(x, z, 0.426)) driftAt(x, z, i % 6, 8)
    }
    for (let i = 0; i < 8200; i++) {
      const x = jitter(126),
        z = jitter(126)
      if (!allowed(x, z, 0.396)) continue
      place(choose(grasses), x, z, 0.44 + rand() * 0.872, rand() * TAU)
    }
    for (let i = 0; i < 7; i++) {
      const x = -35.95 - jitter(0.47),
        z = -20.54 + i * 5.442
      driftAt(x, z, i % 6, 13)
    }
    for (const [x, z, n] of [
      [-37.559, 5.63, 4],
      [-39.19, 9.37, 0],
      [-36.03, 8.53, 1],
      [-40.913, 7.12, 2],
      [-38.71, 14.18, 4],
      [-37.27, -1.31, 0],
    ])
      driftAt(x, z, n, 16)
    for (let i = 0; i < 130; i++) {
      const x = -35.583 - 7.369 * rand(),
        z = -2.73 + rand() * 18.433
      place(choose(grasses), x, z, 0.436 + rand() * 0.63, rand() * TAU)
    }
    for (let i = 0; i < 1320; i++) {
      const x = jitter(125),
        z = jitter(125)
      if (!allowed(x, z, 1)) continue
      const stone = choose(slab)
      for (let j = 0; j < 3; j++) {
        const dx = x + jitter(0.462),
          dz = z + jitter(0.462),
          s = 0.094 + rand() * 0.354
        const o = mesh(pebbles, stone, dx, height(dx, dz) + 0.063 * s, dz, field)
        o.scale.set(s, s * (0.516 + jitter(0.152)), s * 0.833)
        o.rotation.y = rand() * TAU
        o.skipPick = true
      }
    }
    field.traverse((o) => (o.woodland = true))
    for (let n = 0; n < flowers.length; n++) flowers[n].simple = thickets[n]
  }
}
