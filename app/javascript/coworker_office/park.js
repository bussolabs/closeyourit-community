import { plantForest } from "coworker_office/forest"
export function plantPark({
  active,
  pi,
  rand,
  mat,
  T,
  currentGroup,
  mesh,
  V,
  foliage,
  texture,
  group,
  timber,
  honey,
  bar,
  walnut,
  green,
  at,
  tube,
  ao,
  ivory,
  ball,
  red,
  paper,
  flat,
  brass,
  registerLamp,
  action,
  labels,
  feed,
  feedAt,
  scene,
  effects,
  motionPreference,
  box,
  floorMats,
  oak,
  torus,
  fuzz,
  seats,
  border,
  journal,
  navy,
  cup,
  mint,
  clay,
  dark,
  sync,
  stone,
  trees,
  sofa,
  table,
  blue,
  renderer,
  isNight,
  sign,
  visit,
  world,
  park,
}) {
  const ground = -0.08,
    TAU = 2 * pi,
    sin = Math.sin,
    cos = Math.cos,
    choose = (a) => a[Math.floor(rand() * a.length)],
    jitter = (r) => (rand() * 2 - 1) * r
  const sand = mat(0xe4c49a),
    edging = mat(0xb78b5c),
    earth = mat(0x744630),
    fir = mat(0x265d4f),
    bronze = mat(0x334640),
    pink = mat(0xde8f97),
    ginger = mat(0xd86935)
  const slab = [mat(0xd6c4ac), mat(0xc8ab94), mat(0xd9bf97), mat(0xa6a49a)]
  const sunGold = mat(0xffcb49),
    fruitRed = mat(0xe54121)
  const wild = new T.MeshStandardMaterial({ vertexColors: true, side: T.DoubleSide, roughness: 0.93 })
  const smallSphere = new T.IcosahedronGeometry(1, 0),
    softSphere = new T.IcosahedronGeometry(1, 1)
  function shape() {
    const vert = [],
      colors = []
    function face(a, b, c, tint) {
      vert.push(...a, ...b, ...c)
      for (let i = 0; i < 3; i++) colors.push(tint.r, tint.g, tint.b)
    }
    function oval(x, y, z, w, h, d, c, rot = 0, tilt = 0, geo = smallSphere) {
      const pos = geo.attributes.position,
        col = new T.Color(c)
      const point = (i) => {
        const dx = pos.getX(i) * w,
          dy = pos.getY(i) * h,
          dz = pos.getZ(i) * d
        const dz2 = dz * cos(tilt) - dy * sin(tilt)
        return [x + dx * cos(rot) - dz2 * sin(rot), y + dz * sin(tilt) + dy * cos(tilt), z + dz2 * cos(rot) + dx * sin(rot)]
      }
      for (let i = 0; i < pos.count; i += 3) face(point(i), point(i + 1), point(i + 2), col)
    }
    function blade(x, y, z, a, r, h, w, c) {
      const axis = (t, v, d) => [x + t * r * sin(a) + d * cos(a), y + v * h, z + t * r * cos(a) - d * sin(a)]
      const P = axis(0, 0, 0),
        L = axis(0.44, 0.67, -w),
        M = axis(0.44, 0.76, 0),
        R = axis(0.44, 0.67, w),
        H = axis(1, 1, 0)
      const col = new T.Color(c)
      face(P, L, M, col)
      face(L, H, M, col)
      col.multiplyScalar(0.79)
      face(M, H, R, col)
      face(M, R, P, col)
    }
    function done() {
      const g = new T.BufferGeometry()
      g.setAttribute("position", new T.Float32BufferAttribute(vert, 3))
      g.setAttribute("color", new T.Float32BufferAttribute(colors, 3))
      g.computeVertexNormals()
      return g
    }
    return { oval, face, blade, done }
  }
  const plot = (g, x, y, z, s = 1, a = 0, parent = currentGroup()) => {
    const o = mesh(g, wild, x, y, z, parent)
    o.scale.setScalar(s)
    o.rotation.y = a
    return o
  }
  function swayPlant(leaf, root, frequency = 16) {
    const stem = { leaf, root, plant: [], velocity: new V(), bend: new V(), lastHit: -Infinity, frequency }
    stem.plant = [stem]
    foliage.set(leaf, stem)
    return stem
  }
  const cover = [0x4d873f, 0x86ae47, 0x558539, 0x9ac45a, 0x468050, 0x256548]
  const trail = []
  function lane(points, width, loop = false, y = -0.044) {
    const curve = new T.CatmullRomCurve3(
      points.map(([x, z]) => new V(x, 0, z)),
      loop,
    )
    const steps = Math.ceil(curve.getLength() * 3),
      base = curve.getSpacedPoints(steps)
    const strips = [[], [], []],
      uv = [],
      inds = []
    for (let i = 0; i <= steps; i++) {
      const p = base[i],
        v = curve.getTangentAt(i / steps)
      trail.push([p.x, p.z, width * 0.5])
      for (let [n, a, b] of [
        [0, -0.5, 0.5],
        [1, -0.55, -0.5],
        [2, 0.5, 0.55],
      ]) {
        for (const t of [a, b]) strips[n].push(p.x + width * v.z * t, y - (n ? 0.003 : 0), p.z - width * v.x * t)
      }
      uv.push(0, i / 4, 1, i / 4)
      if (i) {
        const q = 2 * i
        inds.push(q - 2, q, q - 1, q, q + 1, q - 1)
      }
    }
    for (const [i, points] of strips.entries()) {
      const g = new T.BufferGeometry()
      g.setAttribute("position", new T.Float32BufferAttribute(points, 3))
      g.setAttribute("uv", new T.Float32BufferAttribute(uv, 2))
      g.setIndex(inds)
      g.computeVertexNormals()
      const o = mesh(g, i ? edging : sand, 0, 0, 0)
      o.castShadow = false
    }
  }
  sand.map = texture(256, 256, (g, w, h) => {
    g.fillStyle = "#fff5e3"
    g.fillRect(0, 0, w, h)
    for (let i = 0; i < 2700; i++) {
      g.fillStyle = choose(["#945c3521", "#bb81552e", "#ffffffad"])
      g.beginPath()
      g.ellipse(rand() * w, rand() * h, rand() * 2.9, 0.45 + rand(), rand() * pi, 0, TAU)
      g.fill()
    }
  })
  lane(
    [
      [-26.96, 10],
      [-27.46, 0],
      [-26.87, -12],
      [-27.52, -22.74],
      [-23.15, -29.89],
      [-10.03, -30.04],
      [2, -29.37],
      [18, -29.92],
      [26.63, -25.05],
      [27.43, -13],
      [26.81, -3],
      [27.53, 7.13],
      [26.46, 20.56],
      [22.3, 25.39],
      [8.52, 25.91],
      [-1.28, 25.54],
      [-14.28, 25.63],
      [-23.89, 24.81],
      [-27.66, 20],
    ],
    1.54,
    true,
  )
  let yl = -0.039
  for (const x of [-27.25, 27.23])
    for (const z of [-14.51, 1.75, 11.43])
      lane(
        [
          [Math.sign(x) * 21.891, z],
          [x, z],
        ],
        1.38,
        false,
        (yl += 0.0006),
      )
  lane(
    [
      [-17.8, 16.56],
      [-22.3, 16.6],
      [-24.9, 18.4],
      [-27.6, 19.1],
    ],
    1.34,
    false,
    -0.033,
  )
  lane(
    [
      [7.27, 19.54],
      [7.1, 23.25],
      [6.26, 25.94],
    ],
    1.61,
    false,
    -0.032,
  )
  lane(
    [
      [-11.26, 17.22],
      [-10.34, 18.61],
      [-8.75, 20.81],
      [-9.14, 23.69],
      [-11.54, 25.69],
    ],
    1.15,
    false,
    -0.031,
  )
  lane(
    [
      [-27.15, 11.41],
      [-29.74, 13.56],
      [-30.54, 21.31],
      [-30, 28.35],
    ],
    1.64,
    false,
    -0.03,
  )
  lane(
    [
      [27, -3.52],
      [29.24, -3.44],
      [30.4, -3.52],
    ],
    1.29,
    false,
    -0.029,
  )
  const clear = (x, z, r) =>
    !trail.some(([px, pz, d]) => Math.abs(x - px) < r + d + 0.2 && Math.hypot(x - px, z - pz) < r + d + 0.11)
  const grassForms = [],
    flowers = [],
    thickets = []
  for (let n = 0; n < 6; n++) {
    const a = shape(),
      b = shape(),
      c = shape()
    for (let j = 0; j < 12; j++) {
      const angle = j * 2.4
      a.blade(jitter(0.122), 0, jitter(0.122), angle, 0.09 + rand() * 0.19, 0.103 + rand() * 0.222, 0.029, choose(cover))
      c.blade(jitter(0.04), 0, jitter(0.04), angle, 0.143 + rand() * 0.33, 0.186 + rand() * 0.462, 0.114, choose(cover))
    }
    const color = [0xfaf2cc, 0xffbb27, 0xe44c2a, 0xd975a3, 0x957ad3, 0x7061b8][n]
    for (let j = 0; j < 3; j++) {
      const x = 0.176 * sin(2.4 * j),
        z = 0.176 * cos(2.4 * j),
        h = 0.325 + rand() * 0.217
      for (let k = 0; k < 4; k++) b.blade(x, 0, z, k * 1.57, 0.087 + rand() * 0.132, h * 0.61, 0.045, choose(cover))
      b.blade(x, 0, z, 0, 0.002, h, 0.014, 0x487442)
      b.blade(x, 0, z, pi / 2, 0.002, h, 0.014, 0x487442)
      if (n < 4) {
        for (let k = 0; k < 7; k++) {
          const t = (k * TAU) / 7
          b.oval(x - 0.065 * sin(t), h + 0.009, z + 0.065 * cos(t), 0.037, 0.024, 0.072, color, t, 0.24)
        }
        b.oval(x, h + 0.027, z, 0.051, 0.041, 0.051, n === 1 ? 0x783c13 : 0xe79512)
      } else
        for (let k = 0; k < 10; k++)
          b.oval(
            x + sin(k * 2.4) * 0.03,
            h - 0.156 + 0.028 * k,
            z + cos(k * 2.4) * 0.03,
            0.057 - 0.002 * k,
            0.053,
            0.056 - 0.002 * k,
            k % 3 ? color : 0xb49ee3,
          )
    }
    grassForms.push(a.done())
    flowers.push(b.done())
    thickets.push(c.done())
  }
  function bloom(x, z, n, s = 1, y = ground) {
    const root = group(x, y, z)
    const o = plot(flowers[n], 0, 0, 0, s, rand() * TAU, root)
    swayPlant(o, root, 12 + rand() * 5)
    return o
  }
  function frond(x, z, s = 1, y = ground) {
    const root = group(x, y, z)
    const o = plot(choose(thickets), 0, 0, 0, s, rand() * TAU, root)
    swayPlant(o, root)
  }
  function grass(x, z, s = 1) {
    const type = choose(grassForms),
      angle = rand() * TAU
    if ((x > -32.853 && x < -29.94 && z > -4.327 && z < -2.58) || (Math.abs(x + 30.494) < 0.792 && Math.abs(z - 6.759) < 0.646))
      return
    const o = plot(type, x, ground, z, s, angle)
    o.skipPick = true
  }
  const pebbles = new T.IcosahedronGeometry(1, 1)
  function rock(x, z, s, y = ground) {
    const o = mesh(pebbles, choose(slab), x, y + s * 0.23, z)
    o.scale.set(s, s * (0.42 + 0.38 * rand()), s * (0.68 + rand() * 0.4))
    o.rotation.y = rand() * pi
  }
  function drift(x, z, w, d, n, count) {
    for (let i = 0; i < count; i++) {
      const a = rand() * TAU,
        r = Math.sqrt(rand()),
        xx = x + w * r * sin(a),
        zz = z + d * r * cos(a)
      if (
        !clear(xx, zz, 0.29) ||
        Math.hypot(xx + 16.68, zz - 19.59) < 1.02 ||
        (xx > -15.12 && xx < -9.83 && zz > 13.211 && zz < 15.71)
      )
        continue
      if (i % 8 === 0) rock(xx, zz, 0.15 + rand() * 0.2)
      else if (i % 3 === 0) frond(xx, zz, 0.59 + rand() * 0.64)
      else bloom(xx, zz, i % 5 ? n : (n + 1) % 6, 0.72 + rand() * 0.38)
    }
  }
  const crowns = [
    [0x296141, 0x458644, 0x729f3e, 0x91b943],
    [0x286253, 0x328063, 0x589544, 0x83a953],
    [0xb65451, 0xd66c6e, 0xed9b92, 0xffc7b5],
    [0x104737, 0x235c49, 0x367b61, 0x5c9568],
    [0x7d4122, 0xbc5923, 0xe68c23, 0xffc641],
  ].map((tones, index) => {
    const g = shape()
    g.oval(0, 0, 0, 0.92, 0.72, 0.92, tones[1], 0, 0, softSphere)
    for (let i = 0; i < 32; i++) {
      const t = i * 2.39,
        y = 1 - (2 * i) / 32,
        r = Math.sqrt(1 - y * y),
        s = 0.265 + rand() * 0.162
      const x = r * sin(t) * 0.808,
        z = r * cos(t) * 0.808
      g.oval(
        x,
        y * 0.64,
        z,
        s,
        s * 0.886,
        s,
        tones[Math.max(0, Math.min(3, Math.floor(1.56 + y * 1.38 + jitter(0.84))))],
        t,
        0.03,
        softSphere,
      )
      for (let j = 0; j < 3; j++)
        g.blade(x * 1.29, y * 0.821, z * 1.29, t + j * 0.51, 0.21, 0.169, 0.087, tones[choose([1, 2, 3])])
    }
    return g.done()
  })
  const bark = mat(0x865434, { map: timber })
  function crown(x, y, z, s, n, fruit = false) {
    const pivot = group(x, y, z)
    const top = plot(crowns[n], 0, 0, 0, s, rand() * TAU, pivot)
    swayPlant(top, pivot, 16)
    if (fruit)
      for (let k = 0; k < 8; k++) {
        const a = k * 2.4,
          xx = sin(a) * 0.935 * s,
          zz = cos(a) * 0.935 * s,
          yy = (-0.52 + rand() * 0.14) * s
        const apple = mesh(softSphere, n === 0 ? fruitRed : honey, xx, yy, zz, pivot)
        apple.scale.set(0.108, 0.113, 0.11)
        foliage.set(apple, foliage.get(top))
        bar([xx, yy + 0.078, zz], [xx * 0.893, yy + 0.197, zz * 0.893], 0.012, walnut, pivot)
        const leaf = mesh(smallSphere, green, xx + 0.044, yy + 0.125, zz, pivot)
        leaf.scale.set(0.074, 0.022, 0.044)
        leaf.rotation.z = 0.39
      }
  }
  function tree(x, z, s = 1, n = 0, fruit = false) {
    at(
      x,
      ground,
      z,
      () => {
        tube(0, 1.31, 0, 0.22, 2.64, bark, currentGroup(), 0.119)
        for (let i = 0; i < 5; i++) {
          const a = 2.4 * i,
            r = 0.922,
            dx = r * sin(a),
            dz = r * cos(a),
            h = 2.43 + rand() * 0.55
          bar([0, 1.09 + i * 0.15, 0], [dx, h, dz], 0.092, bark)
          if (!(x === -20.5 && i === 0)) bar([0, 0.27, 0], [dx * 0.47, 0.004, dz * 0.47], 0.071, bark)
          crown(dx, h, dz, 0.923 + rand() * 0.24, n, fruit && i % 2 === 0)
        }
        crown(0, 3.54, 0, 1.304, n, fruit)
        ao(0, 0.005, 0, 4.27, 3.4, 0.74)
      },
      0,
      s,
    )
  }
  const needles = Array.from({ length: 4 }, (_, j) => {
    const sh = shape()
    const pigment = [0x1d5340, 0x23614d, 0x317456, 0x428666][j]
    for (let l = 0; l < 3; l++) {
      const h = l * 0.339 - 0.45,
        r = 1.124 - l * 0.213
      for (let k = 0; k < 18; k++) {
        const a = (k * TAU) / 18 + l * 0.76
        const c = new T.Color(pigment).multiplyScalar(0.79 + 0.16 * l + rand() * 0.237)
        const tip = [0, h + 0.985, 0],
          pt = (q, f, y) => [sin(a + q) * r * f, h + y, cos(a + q) * r * f]
        const left = pt(-pi / 18, 0.83, 0.082),
          right = pt(pi / 18, 0.83, 0.082),
          end = pt(0, 0.99 + jitter(0.08), jitter(0.089) - 0.113),
          fold = pt(0, 0.631, 0.455)
        sh.face(tip, left, fold, c)
        sh.face(fold, left, end, c)
        c.multiplyScalar(0.827)
        sh.face(tip, fold, right, c)
        sh.face(fold, end, right, c)
        sh.face(left, pt(0, 0.01, 0.038), end, c)
        sh.face(right, end, pt(0, 0.01, 0.038), c)
      }
    }
    return sh.done()
  })
  function pine(x, z, s) {
    at(
      x,
      ground,
      z,
      () => {
        tube(0, 1.996, 0, 0.185, 4, bark, currentGroup(), 0.074)
        for (let j = 0; j < 4; j++) {
          const y = 1.48 + j * 0.921,
            r = 1.41 - 0.25 * j
          const pivot = group(0, y, 0),
            b = plot(needles[j], 0, 0, 0, r, j * 0.562, pivot)
          b.scale.y = 1.176
          swayPlant(b, pivot, 19)
        }
        ao(0, 0.006, 0, 4.1, 3.6, 0.68)
      },
      0,
      s,
    )
  }
  for (const pos of [
    [-20.5, 22, 1, 1],
    [-20.84, 14.01, 0.917, 1],
    [-17.85, 13.97, 0.732, 0],
    [-9, 14.3, 0.915, 0],
    [0.244, 21.529, 1.016, 2],
    [2, 14.153, 0.867, 1],
    [-24.4, -7.22, 1.12, 0, true],
    [-24.11, -0.189, 1, 1, true],
    [24.36, -9.6, 1.066, 2],
    [24.52, 4.91, 0.956, 1],
    [24.42, 16.75, 1, 2],
    [-21, -27.45, 1.02, 1],
    [12.44, -27.65, 0.91, 0],
    [-21.525, 6.83, 0.945, 2],
    [-14.28, 5.977, 0.698, 1],
  ])
    tree(...pos)
  for (let i = 0; i < 9; i++) {
    const z = i * 4.847 - 21.74
    tree(-32.79 + jitter(0.15), z, 0.88 + rand() * 0.33, i % 2, true)
    if (i < 7 && i !== 5) tree(-29.741 + jitter(0.28), z - 1.715, 0.787 + rand() * 0.143, (i + 1) % 2, true)
    if (Math.abs(z + 3.7) > 5.11) tree(32.76, z, 0.841 + rand() * 0.326, i % 2 ? 2 : 1)
    if (Math.abs(z + 3.7) > 5.11) tree(29.576, z + (i === 5 ? 2.36 : 0.677), 0.714 + rand() * 0.271, i % 3 ? 2 : 4)
  }
  for (let i = 0; i < 18; i++) {
    const x = -32.31 + i * 3.823
    pine(x, -33.822 + jitter(0.57), 0.692 + rand() * 0.679)
    if (i % 3 === 0) tree(x + 2.189, -32.58, 0.785, i % 2 ? 4 : 1)
  }
  for (let x of [-16.41, -10.567, -5.7, 1.615, 7.14, 18.86, 23.18]) pine(x, -27.73, 0.52 + rand() * 0.226)
  for (const [x, z] of [
    [-24, -19],
    [-24.58, 4.14],
    [24.56, -20.3],
    [-25.3, 21.82],
    [24.37, 21.1],
    [-32.851, 23.24],
    [31.8, 23.7],
    [-34, -26],
    [31.183, -24.29],
  ])
    pine(x, z, 0.955)
  for (let i = 0; i < 3400; i++) {
    const x = jitter(34.85),
      z = -3.74 + jitter(30.93)
    if (
      (z > 22.03 && x > 7 && x < 22.55) ||
      (Math.abs(x) < 23.11 && z > -26.47 && z < 22.62) ||
      (z > 24.421 && x < -24) ||
      (x > 6.36 && x < 22.94 && z > 21.497 && z < 25.1) ||
      (Math.abs(x + 29.85) < 1.449 && z > 12)
    )
      continue
    if ((x > 28.04 && Math.abs(z + 3.6) < 3.05) || !clear(x, z, 0.11)) continue
    grass(x, z, 0.482 + rand() * 0.786)
    if (i % 17 === 0) bloom(x, z, i % 6, 0.839)
  }
  for (let i = 0; i < trail.length; i += 9) {
    const [x, z] = trail[i]
    if (
      (Math.abs(x) < 22.57 && z > -25.8 && z < 24.97) ||
      (z > 23.44 && x < -23.61) ||
      (Math.abs(x + 29.86) < 1 && z > 13) ||
      (x > 27.77 && Math.abs(z + 3.69) < 3.57)
    )
      continue
    for (let j = 0; j < 13; j++) {
      const xx = x + jitter(1.85),
        zz = z + jitter(1.85)
      if (
        (zz > 22.03 && xx > 7 && xx < 22.55) ||
        !clear(xx, zz, 0.087) ||
        (xx > -22.76 && xx < 22.76 && zz > -26 && zz < 22.5) ||
        (zz > 22.4 && xx > 6.1 && xx < 23.1 && zz < 24.7)
      )
        continue
      if (j === 0) rock(xx, zz, 0.275)
      else grass(xx, zz, 0.607 + rand() * 0.52)
    }
  }
  for (let side of [-1, 1]) {
    for (let i = 0; i < 9; i++) drift(side * (24.346 + jitter(0.4)), -23.53 + i * 5.62, 1.139, 1.853, (i + 2) % 6, 21)
    for (let j = 0; j < 7; j++) drift(side * (1.63 + j * 3.618), -27.396, 1.458, 0.79, j % 6, 16)
  }
  for (let [x, z, w, d, n, count] of [
    [-14.14, 20.775, 4.27, 2.593, 1, 69],
    [-17.48, 22.72, 1.718, 1.27, 3, 26],
    [-15.46, 18.75, 1.158, 0.694, 4, 19],
    [-18.79, 18.49, 0.62, 0.56, 2, 9],
    [-21.82, 20.764, 0.78, 1.532, 4, 15],
    [-12.27, 22.638, 1.23, 1.139, 2, 23],
    [-1.95, 14.06, 0.703, 0.926, 4, 9],
    [3.75, 14.248, 1.276, 0.749, 0, 16],
    [2.98, 20.456, 1.387, 2.2, 5, 45],
    [4.36, 23.74, 1.55, 0.635, 1, 18],
    [-18.992, 13.792, 1.991, 0.789, 3, 19],
    [-20.22, 9.562, 1.854, 0.58, 4, 14],
    [-15.431, 9.741, 1.231, 0.54, 0, 10],
    [-24.09, 13.873, 0.782, 0.516, 2, 8],
    [-14.304, 26.996, 4.67, 0.393, 0, 38],
    [10.49, 27.608, 8.489, 0.639, 4, 57],
    [-4.47, 27.71, 4.394, 0.521, 3, 36],
  ])
    drift(x, z, w, d, n, count)
  for (let i = 0; i < 410; i++) {
    const x = -18.512 + rand() * 11.233,
      z = 18.136 + rand() * 6.196
    if (!clear(x, z, 0.06) || Math.hypot(x + 16.8, z - 19.5) < 0.758) continue
    grass(x, z, 0.454 + rand() * 0.535)
  }
  for (const [x, z] of [
    [-16.912, 13.43],
    [-13.286, 13.226],
    [0.72, 19.213],
    [-6.231, 22.709],
    [-17.661, 19.112],
    [-20.67, 7.846],
    [-6.332, -32.17],
    [4.656, -32.1],
    [12.118, -32.325],
    [-29.216, 6.856],
  ]) {
    for (let j = 0; j < 3; j++) {
      const s = 0.767 + rand() * 0.448
      at(
        x + j * 0.204,
        ground,
        z + jitter(0.21),
        () => {
          tube(0, 0.112, 0, 0.061, 0.224, ivory, currentGroup(), 0.048)
          ball(0, 0.239, 0, 0.153, 0.106, 0.15, red)
          for (let k = 0; k < 6; k++) ball(0.087 * cos(k), 0.326, 0.087 * sin(k), 0.021, 0.013, 0.024, paper)
        },
        0,
        s,
      )
    }
  }
  function lantern(x, z, y = ground, s = 1) {
    at(
      x,
      y,
      z,
      () => {
        const shell = group(0, 0, 0),
          glow = flat(0xffdf96)
        tube(0, 0.068, 0, 0.197, 0.136, bronze, shell, 0.155)
        tube(0, 0.596, 0, 0.078, 1.076, bronze, shell, 0.052)
        for (const h of [0.207, 1.038]) tube(0, h, 0, 0.091, 0.053, brass, shell)
        tube(0, 1.17, 0, 0.204, 0.106, bronze, shell, 0.242)
        tube(0, 1.473, 0, 0.174, 0.521, glow, shell, 0.233)
        for (let k = 0; k < 6; k++) {
          let a = (k * pi) / 3
          bar([0.178 * sin(a), 1.2, 0.178 * cos(a)], [0.248 * sin(a), 1.744, 0.248 * cos(a)], 0.016, bronze, shell)
        }
        tube(0, 1.807, 0, 0.326, 0.191, bronze, shell, 0.085)
        ball(0, 1.953, 0, 0.056, 0.091, 0.056, brass, shell)
        registerLamp(shell, glow, 0, 1.378, 0, 0.009)
        ao(0, 0.005, 0, 0.945, 0.911, 0.61)
      },
      0,
      s,
    )
  }
  for (const [x, z] of [
    [-25.39, 9.996],
    [-25.93, -10.475],
    [25.62, -12.865],
    [25.649, 9.93],
    [-25.777, -23.43],
    [24.35, -25.438],
    [-18.59, -28.544],
    [-6.141, -28.44],
    [8.627, -28.52],
    [23.782, 23.179],
    [-22.61, 23.669],
    [-10.671, 24.45],
    [5.043, 24.713],
    [22.683, 24.222],
    [-16.529, 14.627],
    [-2.061, 14.482],
    [-9.258, 18.181],
    [5.212, 18.783],
    [-12.921, 9.449],
    [-22.03, 9.818],
    [-28.72, 22.857],
  ])
    lantern(x, z)
  function rope(x, z, x1, z1, y) {
    let prev = [x, y, z]
    for (let j = 1; j <= 10; j++) {
      const t = j / 10,
        next = [x + (x1 - x) * t, y - 0.254 * sin(t * pi), z + (z1 - z) * t]
      bar(prev, next, 0.023, ivory)
      prev = next
    }
  }
  const pool = tube(-3.5, -0.009, 21, 2.526, 0.112, mat(0x288e90))
  let splashStart = -10000
  action(pool, labels.fish, () => {
    splashStart = performance.now()
    feed(splashStart + 7200)
  })
  for (let j = 0; j < 52; j++) {
    const a = (j * TAU) / 52,
      x = -3.5 + 2.532 * sin(a),
      z = 21 + 2.532 * cos(a)
    if (x < -5.57 && Math.abs(z - 21) < 0.977) continue
    rock(x, z, 0.264 + rand() * 0.194, 0.056)
    if (j % 5 === 0) {
      const xx = x + 0.413 * sin(a),
        zz = z + 0.413 * cos(a)
      for (let k = 0; k < 5; k++) {
        const h = 0.456 + rand() * 0.55,
          dx = xx + jitter(0.238),
          dz = zz + jitter(0.201)
        tube(dx, h / 2 - 0.08, dz, 0.017, h, green)
        tube(dx, h - 0.064, dz, 0.043, 0.19, bark)
      }
      frond(xx, zz, 1.171)
    } else if (j % 2 === 0) frond(x + 0.365 * sin(a), z + 0.365 * cos(a), 0.88)
    if (j % 3 === 0) rock(x + 0.494 * sin(a), z + 0.494 * cos(a), 0.19)
  }
  for (let j = 0; j < 13; j++) {
    const a = 0.39 + (j * TAU) / 13,
      r = 1.838 + rand() * 0.348
    if (Math.sin(a) < -0.873) continue
    const x = -3.5 + r * sin(a),
      z = 21 + r * cos(a)
    const l = tube(x, 0.206, z, 0.194 + rand() * 0.074, 0.017, green)
    l.scale.z *= 0.856
    if (j % 3 !== 1) continue
    for (let k = 0; k < 11; k++) {
      const t = (TAU * k) / 11
      const petal = ball(x + 0.079 * sin(t), 0.262, z + 0.079 * cos(t), 0.036, 0.025, 0.089, j % 2 ? pink : ivory)
      petal.rotation.order = "YXZ"
      petal.rotation.y = t
      petal.rotation.x = -0.52
    }
    ball(x, 0.271, z, 0.062, 0.047, 0.061, honey)
  }
  for (let n = 0; n < 3; n++) {
    const ring = new T.Mesh(
      new T.RingGeometry(0.947, 1, 48),
      new T.MeshBasicMaterial({ color: 0xe9fff7, transparent: true, opacity: 0.8, depthWrite: false }),
    )
    ring.position.copy(feedAt)
    ring.position.y = 0.211
    ring.rotation.x = -pi / 2
    ring.renderOrder = 3
    scene.add(ring)
    effects.push((now) => {
      const t = (now - splashStart) / 1392 - n * 0.178
      ring.visible = t >= 0 && t < 1
      if (ring.visible) {
        ring.scale.setScalar(motionPreference.matches ? 0.316 : 0.05 + t * 1.07)
        ring.material.opacity = (1 - t) * 0.83
      }
    })
  }
  for (let j = 0; j < 15; j++) {
    const x = -8.761 + j * 0.231,
      y = 0.244 - Math.max(0, 5 - j) * 0.048
    const board = box(x, y, 21, 0.224, 0.117, 1.664, floorMats[j % 5], 0.015)
    if (j < 5) board.rotation.z = 0.203
    for (let s of [-1, 1]) tube(x, y + 0.059, 21 + s * 0.642, 0.02, 0.009, bronze)
  }
  for (let s of [-1, 1]) {
    const z = 21 + s * 0.762
    box(-6.679, 0.112, z, 2.491, 0.163, 0.111, walnut)
    for (let x of [-7.69, -6.571, -5.452]) {
      tube(x, 0.426, z, 0.093, 1.012, bark)
      tube(x, 0.938, z, 0.116, 0.061, oak)
      for (let i = 0; i < 3; i++) torus(x, 0.737 + i * 0.045, z, 0.094, 0.021, ivory).rotation.x = pi / 2
      if (x < -5.5) rope(x, z, x + 1.119, z, 0.793)
    }
  }
  lantern(-6.152, 20.56, 0.306, 0.492)
  for (let i = 0; i < 3; i++) {
    const r = 0.124 + 0.032 * i
    torus(-7.23, 0.336, 21.32, r, 0.023, ivory).rotation.x = pi / 2
  }
  for (const x of [-14.14, -4.41]) {
    for (let s of [-1, 1]) {
      const xx = x + s * 1.531
      box(xx, 0.724, 14.258, 0.144, 0.069, 1.078, walnut, 0.032)
      bar([xx, 0.463, 14.692], [xx, 0.703, 14.692], 0.035, bronze)
      for (let j = 0; j < 4; j++) ball(xx, 0.712 + 0.18 * j, 13.886, 0.027, 0.027, 0.019, brass)
    }
  }
  function picnic() {
    const gingham = texture(512, 512, (g, w, h) => {
      g.fillStyle = "#ffedcd"
      g.fillRect(0, 0, w, h)
      g.fillStyle = "#b93128a5"
      for (let k = 0; k < 8; k++) {
        g.fillRect(k * 64, 0, 32, h)
        g.fillRect(0, k * 64, w, 32)
      }
    })
    const cloth = mat(0xffffff, { map: gingham, bumpMap: fuzz, bumpScale: 0.001 })
    box(0, 0.021, 0, 3.966, 0.044, 2.773, cloth)
    for (let k = 0; k < 43; k++) for (let s of [-1, 1]) box(s * 2.016, 0.016, -1.34 + 0.064 * k, 0.119, 0.022, 0.031, ivory, 0)
    for (let x of [-1.257, 1.257])
      box(x, 0.156, 0.639, 0.917, 0.207, 0.772, x < 0 ? seats[0] : border, 0.101).rotation.y = 0.206 * x
    journal(0.648, 0.049, -0.193, navy, -0.22)
    cup(0.575, 0.047, 0.409, ivory)
    cup(-0.537, 0.047, 0.307, mint)
    tube(0, 0.079, -0.533, 0.36, 0.076, oak)
    for (let i = 0; i < 3; i++)
      ball(0.168 * sin(i * 2.1), 0.233, -0.533 + 0.175 * cos(i * 2.1), 0.133, 0.118, 0.139, i ? fruitRed : honey)
    for (let k = 0; k < 7; k++)
      box(-1.27, 0.086 + 0.071 * k, -0.541, 0.867 + k * 0.023, 0.069, 0.669 + k * 0.012, k % 2 ? walnut : oak, 0.031)
    for (let s of [-1, 1])
      for (let i = -2; i <= 2; i++) box(-1.27 + 0.191 * i, 0.296, -0.541 + 0.354 * s, 0.045, 0.466, 0.057, clay)
    mesh(new T.TorusGeometry(0.436, 0.031, 8, 24, pi), walnut, -1.27, 0.532, -0.541)
    for (let i = 0; i < 2; i++) {
      const bread = group(-1.492 + 0.412 * i, 0.612, -0.541)
      bread.rotation.z = i ? -0.306 : 0.306
      ball(0, 0, 0, 0.117, 0.354, 0.128, honey, bread)
      for (let j = 0; j < 3; j++)
        ball(0, 0.064 + 0.091 * j, 0.11 - j * 0.016, 0.083, 0.012, 0.026, ivory, bread).rotation.z = 0.247
    }
    tube(1.462, 0.414, -0.659, 0.162, 0.721, green)
    tube(1.462, 0.81, -0.659, 0.142, 0.091, brass)
    for (const h of [0.075, 0.654, 0.708]) tube(1.462, h, -0.659, 0.165, 0.029, brass)
    tube(1.462, 0.884, -0.659, 0.158, 0.112, ivory)
    torus(1.462, 0.938, -0.659, 0.149, 0.011, walnut).rotation.x = pi / 2
  }
  at(-17.846, ground, 7.805, picnic, -0.142)
  for (let x of [-18.885, -16.06])
    for (let s of [-1, 1]) {
      rock(x + 0.343 * s, 5.347, 0.241)
      frond(x + 0.49 * s, 5.661, 1.085)
    }
  function fence(x, z, x1, z1, n) {
    let prev
    for (let j = 0; j <= n; j++) {
      const xx = x + ((x1 - x) * j) / n,
        zz = z + ((z1 - z) * j) / n
      box(xx, 0.378, zz, 0.156, 0.916, 0.156, walnut, 0.014)
      tube(xx, 0.878, zz, 0.123, 0.093, oak, currentGroup(), 0.015)
      if (j) for (const y of [0.288, 0.626]) bar([prev[0], y, prev[1]], [xx, y, zz], 0.064, oak)
      prev = [xx, zz]
    }
  }
  fence(-34.479, -22, -34.479, 13.642, 16)
  fence(34.637, -21.04, 34.637, 17.574, 17)
  fence(-19.281, 26.847, -13.328, 26.847, 3)
  fence(7.87, 27.086, 19.575, 27.086, 6)
  function crate(x, z, n) {
    at(
      x,
      ground,
      z,
      () => {
        ao(0, 0.004, 0, 1.825, 1.469, 0.84)
        box(0, 0.055, 0, 1.07, 0.116, 0.81, walnut)
        for (let s of [-1, 1])
          for (let j = 0; j < 3; j++) {
            box(0, 0.162 + j * 0.157, 0.418 * s, 1.101, 0.132, 0.058, oak)
            box(0.526 * s, 0.162 + j * 0.157, 0, 0.058, 0.132, 0.801, oak)
            if (!j) for (let a of [-1, 1]) box(0.45 * s, 0.283, 0.35 * a, 0.09, 0.566, 0.091, walnut)
          }
        for (let i = 0; i < 12; i++) {
          const xx = (i % 4) * 0.232 - 0.349,
            zz = Math.floor(i / 4) * 0.223 - 0.219
          ball(xx, 0.468, zz, 0.114, 0.117, 0.111, n ? fruitRed : honey)
          bar([xx, 0.563, zz], [xx + 0.019, 0.624, zz], 0.012, walnut)
          ball(xx + 0.046, 0.594, zz, 0.054, 0.013, 0.028, green).rotation.z = 0.339
        }
      },
      jitter(0.164),
    )
  }
  crate(-30.742, -3.22, 1)
  crate(-32.012, -3.622, 0)
  crate(-30.494, 6.759, 0)
  crate(18.931, 23.71, 1)
  function birdhouse(x, z) {
    at(x, ground, z, () => {
      const post = group(0, 0, 0)
      box(0, 0.866, 0, 0.131, 1.779, 0.131, walnut, 0.011, post)
      box(0, 1.604, 0, 0.898, 0.098, 0.81, oak, 0.025, post)
      box(0, 1.991, -0.048, 0.621, 0.684, 0.503, green, 0.031, post)
      box(0, 2.284, -0.048, 0.436, 0.436, 0.494, green, 0.01, post).rotation.z = pi / 4
      for (let s of [-1, 1]) box(s * 0.238, 2.393, -0.041, 0.682, 0.086, 0.806, red, 0.023, post).rotation.z = (-s * pi) / 4
      tube(0, 2.045, 0.22, 0.141, 0.032, dark, post).rotation.x = pi / 2
      torus(0, 2.045, 0.246, 0.141, 0.016, oak, post)
      bar([0, 1.817, 0.209], [0, 1.817, 0.479], 0.028, brass, post)
      const bird = group(0, 2.03, 0.099)
      ball(0, 0, 0, 0.106, 0.114, 0.122, navy, bird)
      ball(0, -0.061, 0.074, 0.073, 0.039, 0.058, clay, bird)
      for (const s of [-1, 1]) {
        ball(0.056 * s, 0.019, 0.095, 0.023, 0.024, 0.024, ivory, bird)
        ball(0.056 * s, 0.019, 0.109, 0.016, 0.018, 0.016, dark, bird)
      }
      tube(0, -0.017, 0.143, 0.044, 0.111, honey, bird, 0.001).rotation.x = pi / 2
      let start = -10000
      action(post, labels.bird, () => (start = performance.now()))
      action(bird, labels.bird, () => (start = performance.now()))
      effects.push((now) => {
        let t = (now - start) / 4690
        if (t > 1.3) return
        const f = t > 1 ? 0 : motionPreference.matches ? 1 : Math.min(1, t * 8, (1 - t) * 7)
        bird.position.z = 0.099 + 0.216 * f
        bird.rotation.y = motionPreference.matches ? 0 : f * sin(16 * t) * 0.518
        sync(bird)
      })
      ao(0, 0.009, 0, 0.955, 0.92)
    })
  }
  birdhouse(-1.76, -31.72)
  for (let s of [-1, 1]) drift(-1.76 + 1.184 * s, -31.756, 0.767, 0.688, s > 0 ? 4 : 1, 12)
  for (let x of [-10.607, 3.892, 14.61]) {
    for (let i = 0; i < 6; i++) {
      const y = i < 3 ? 0.163 : i < 5 ? 0.551 : 0.94,
        z = -31.952 + (i < 3 ? i * 0.461 : i < 5 ? (i - 3) * 0.463 + 0.23 : 0.463)
      const l = 2.396 + jitter(0.142)
      tube(x, y, z, 0.234, l, bark).rotation.z = pi / 2
      for (let s of [-1, 1]) {
        tube(x + (s * l) / 2, y, z, 0.209, 0.017, oak).rotation.z = pi / 2
        for (let q = 1; q <= 3; q++) torus(x + s * (l / 2 + 0.011), y, z, 0.047 * q, 0.006, clay).rotation.y = pi / 2
      }
    }
  }
  for (let s of [-1, 1]) {
    const xx = 31.197 + s * 2.114
    for (let zz of [-5.47, -2.208]) {
      box(xx, 1.55, zz, 0.196, 3.26, 0.196, walnut)
      box(xx, 0.152, zz, 0.307, 0.464, 0.32, stone)
      bar([xx, 2.267, zz], [xx - 0.664 * s, 2.963, zz], 0.063, oak)
      for (let j = 0; j < 20; j++) {
        const a = j * 0.84
        const leaf = ball(xx + 0.147 * sin(a), 0.292 + 0.139 * j, zz + 0.147 * cos(a), 0.079, 0.166, 0.048, trees[j % 3])
        leaf.rotation.z = sin(a) * 0.874
      }
    }
    box(xx, 3.061, -3.817, 0.253, 0.199, 4.117, oak)
  }
  for (let j = 0; j < 10; j++) box(31.19, 3.217, -5.748 + j * 0.426, 5.079, 0.162, 0.137, walnut)
  for (let j = 0; j < 22; j++) box(31.19, -0.017, -5.97 + j * 0.206, 4.899, 0.116, 0.194, floorMats[j % 5], 0.009)

  const vine = shape()
  for (let i = 0; i < 18; i++) {
    const a = 2.4 * i,
      r = 0.109 * (1 - i / 19)
    vine.oval(
      r * sin(a),
      -0.029 * i,
      r * cos(a),
      0.089 - i * 0.002,
      0.092,
      0.084,
      [0x744395, 0x985eaa, 0xe39cdb][Math.floor(i / 6)],
    )
  }
  const raceme = vine.done()
  for (let i = 0; i < 28; i++) {
    let x = 28.99 + (i % 7) * 0.742,
      z = -5.635 + Math.floor(i / 7) * 1.198
    if (i % 7 > 0 && i % 7 < 6 && i > 6) continue
    crown(x, 3.341, z, 0.519, 1)
    for (let j = 0; j < 4; j++) {
      const g = group(x + jitter(0.32), 3.173, z + jitter(0.156))
      const petals = plot(raceme, 0, 0, 0, 0.846 + rand() * 0.797, rand() * TAU, g)
      swayPlant(petals, g, 14)
    }
  }
  at(0, 0.04, 0, () => sofa(31.19, -4.794, seats[0]))
  at(31.19, 0.042, -3.199, () => {
    table(0, 0, 2.62, 1.083, 0.521)
    journal(-0.591, 0.525, 0, green)
    cup(0.679, 0.525, 0, ivory)
  })
  for (let x of [29.537, 32.894]) lantern(x, -3.096, 0.041, 0.777)
  for (let x of [8.822, 12.113, 16.484, 20.953]) {
    const z = 23.612
    const width = x === 16.484 ? 2.883 : x < 20 ? 2.894 : 2.022
    box(x, 0.092, z, width, 0.337, 1.673, earth)
    for (let row = 0; row < 3; row++) ball(x, 0.251, z + (row - 1) * 0.52, width * 0.48, 0.044, 0.197, earth)
    for (let j = 0; j < 5; j++)
      for (let s of [-1, 1]) ball(x + width * (j - 2) * 0.211, 0.162, z + 0.911 * s, 0.02, 0.02, 0.01, brass)
    for (let s of [-1, 1]) {
      box(x, 0.125, z + s * 0.858, width + 0.111, 0.406, 0.097, walnut)
      box(x + (s * width) / 2, 0.125, z, 0.094, 0.406, 1.697, walnut)
      for (let t of [-1, 1]) box(x + (s * width) / 2, 0.191, z + t * 0.841, 0.127, 0.53, 0.127, oak)
    }
    for (let i = 0; i < 5; i++)
      for (let j = 0; j < 3; j++) {
        const xx = x + width * (i - 2) * 0.173,
          zz = z + (j - 1) * 0.52
        if (x < 10) {
          if (j === 0) {
            tube(xx, 0.816, zz, 0.024, 1.117, oak)
            for (let k = 0; k < 4; k++) {
              const a = 2.4 * k
              const leaf = ball(xx + 0.115 * sin(a), 0.53 + 0.192 * k, zz + 0.106 * cos(a), 0.157, 0.041, 0.085, green)
              leaf.rotation.y = a
              ball(xx + 0.083 * cos(a), 0.509 + 0.157 * k, zz + 0.112 * sin(a), 0.082, 0.086, 0.086, fruitRed)
            }
          } else frond(xx, zz, 0.479, 0.259)
        } else if (x < 14) {
          tube(xx, 0.278, zz, 0.063, 0.151, ginger, currentGroup(), 0.092)
          ball(xx, 0.34, zz, 0.09, 0.037, 0.09, ginger)
          frond(xx, zz, 0.459, 0.339)
        } else if (x < 18) {
          if (i % 2 && j % 2) continue
          for (let a = 0; a < 8; a++)
            ball(
              xx + 0.071 * sin((a * pi) / 4),
              0.462,
              zz + 0.071 * cos((a * pi) / 4),
              0.148,
              0.168,
              0.148,
              a % 2 ? honey : ginger,
            )
          tube(xx, 0.672, zz, 0.036, 0.127, green)
        } else bloom(xx, zz, 4, 0.816, 0.26)
      }
  }
  const can = group(14.194, ground, 23.631)
  tube(0, 0.272, 0, 0.311, 0.531, mint, can, 0.279)
  torus(0, 0.026, 0, 0.302, 0.026, green, can).rotation.x = pi / 2
  for (let j = 0; j < 20; j++) {
    const a = (j * TAU) / 20
    bar([0.304 * sin(a), 0.053, 0.304 * cos(a)], [0.279 * sin(a), 0.497, 0.279 * cos(a)], 0.011, mint, can)
  }
  torus(0, 0.537, 0, 0.283, 0.026, green, can).rotation.x = pi / 2
  tube(0, 0.541, 0, 0.243, 0.017, blue, can)
  torus(0.287, 0.317, 0, 0.219, 0.034, green, can)
  bar([-0.224, 0.21, 0], [-0.659, 0.669, 0], 0.06, mint, can)
  bar([-0.649, 0.661, 0], [-0.748, 0.718, 0], 0.113, green, can)
  ao(14.194, ground + 0.006, 23.631, 0.932, 0.933, 0.53)
  const rose = group(-0.748, 0.718, 0, can)
  rose.rotation.z = 1.048
  tube(0, 0.008, 0, 0.117, 0.022, brass, rose)
  for (let j = 0; j < 7; j++)
    ball(0.072 * cos((j * TAU) / 7), 0.018, 0.072 * sin((j * TAU) / 7), 0.013, 0.007, 0.013, bronze, rose)
  const drops = new T.InstancedMesh(smallSphere, flat(0x96def3), 65)
  drops.frustumCulled = false
  scene.add(drops)
  let waterStart = -10000,
    lastPour = 0
  action(can, labels.carrots, () => {
    waterStart = performance.now()
  })
  effects.push((now) => {
    const t = (now - waterStart) / 3781
    if (t > 1.3) {
      drops.visible = false
      return
    }
    const a = t >= 1 ? 0 : motionPreference.matches ? 1 : Math.min(1, t * 6, (1 - t) * 6)
    can.position.y = ground + 1.113 * a
    can.position.x = 14.194 - 0.538 * a
    can.rotation.z = 1.163 * a
    sync(can)
    if (Math.abs(a - lastPour) > 0.1 || (!a && lastPour)) {
      lastPour = a
      renderer.shadowMap.needsUpdate = true
    }
    drops.visible = a > 0.86
    if (!drops.visible) return
    const origin = new V(-0.769, 0.736, 0).applyMatrix4(can.matrixWorld)
    const m = new T.Object3D()
    for (let j = 0; j < 65; j++) {
      const f = (j * 0.618 + (motionPreference.matches ? 0 : t * 8)) % 1
      m.position.set(
        origin.x - (0.145 + 0.577 * (0.5 + 0.5 * cos(j))) * f,
        origin.y - 0.108 * f - (origin.y - 0.381) * f * f,
        origin.z + 0.433 * sin(j) * f,
      )
      m.scale.set(0.014, 0.036, 0.014)
      m.updateMatrix()
      drops.setMatrixAt(j, m.matrix)
    }
    drops.instanceMatrix.needsUpdate = true
  })
  const flock = [],
    wingsPaint = [honey, red, mat(0x769ce0), ivory]
  for (let j = 0; j < 13; j++) {
    const b = group(0, 0, 0, scene),
      w = []
    const c = wingsPaint[j % 4]
    ball(0, 0, 0, 0.018, 0.017, 0.089, dark, b)
    for (let s of [-1, 1]) {
      const wing = group(0, 0, 0, b)
      ball(0.073 * s, 0, 0.041, 0.078, 0.011, 0.078, c, wing)
      ball(0.056 * s, 0, -0.052, 0.055, 0.01, 0.049, c, wing)
      ball(0.108 * s, 0.011, 0.056, 0.017, 0.005, 0.021, navy, wing)
      w.push(wing)
    }
    const [x, z] = [
      [-14.64, 20.37],
      [-12.12, 21.417],
      [-17.18, 20.315],
      [-14.38, 22.214],
      [-1.137, 19.212],
      [3.884, 22.253],
      [20.891, 23.073],
      [30.753, -5.898],
      [-23.544, 9.221],
      [-0.932, -31.249],
      [-6.247, 22.083],
      [-16.11, 21.616],
      [-14.87, 18.691],
    ][j]
    flock.push({ b, w, x, z })
  }
  const specks = new T.InstancedMesh(smallSphere, flat(0xffdf84), 144)
  specks.frustumCulled = false
  scene.add(specks)
  const fireflies = Array.from({ length: 144 }, (_, i) => {
    const f = flock[i % flock.length]
    return [f.x + jitter(2.79), f.z + jitter(1.64), 0.33 + rand() * 1.14]
  })
  effects.push((now) => {
    const t = motionPreference.matches ? 0 : now / 1000
    for (const [j, { b, w, x, z }] of flock.entries()) {
      b.visible = !isNight()
      if (isNight()) continue
      const p = t * 0.829 + j * 1.892
      b.position.set(x + sin(p) * 0.897, 0.965 + sin(p * 3) * 0.197 + 0.133 * sin(t * 4.716 + j), z + 0.574 * cos(2 * p))
      b.rotation.y = Math.atan2(0.897 * cos(p), -1.148 * sin(2 * p))
      w[0].rotation.z = -0.66 - 0.574 * sin(27 * t + j)
      w[1].rotation.z = -w[0].rotation.z
    }
    specks.visible = isNight()
    if (!isNight()) return
    const m = new T.Object3D()
    fireflies.forEach(([x, z, y], i) => {
      m.position.set(x + 0.384 * sin(t + i), y + 0.236 * sin(t * 1.61 + i), z + 0.416 * cos(t + i * 0.633))
      m.scale.setScalar(0.021 + 0.015 * sin(t * 2.08 + i * 3.67))
      m.updateMatrix()
      specks.setMatrixAt(i, m.matrix)
    })
    specks.instanceMatrix.needsUpdate = true
  })
  for (const [x, z, room] of [
    [-13.091, 18.085, 15],
    [4.418, 14.392, 20],
    [-24.179, 9.759, 17],
    [24.222, -0.616, 19],
    [-5.756, -31.123, 18],
  ]) {
    const title = room === 17 ? "‹  " + labels.names[room] : labels.names[room] + "  ›"
    const board = at(x, ground, z, () => {
      box(0, 0.671, 0, 0.092, 1.342, 0.094, walnut)
      sign(0, 1.239, 0.068, title, 1.721, 0.292)
      for (const s of [-1, 1]) ball(s * 0.792, 1.237, 0.141, 0.024, 0.024, 0.012, brass)
      ao(0, 0.006, 0, 0.681, 0.628)
    })
    action(board, labels.visit + " " + title.replace(/[‹›]/g, "").trim(), () => visit(room))
  }
  // Each unused north wing is a garden clearing until a Puck activates the room.
  for (const [slot, id] of ["archive", "observatory", "workshop"].entries()) {
    if (active.includes(id)) continue
    const x = (slot - 1) * 16
    tree(x - 3.8, -23.9, 0.92, slot === 1 ? 2 : 1)
    tree(x + 0.3, -24.3, 0.76, slot === 2 ? 4 : 0)
    pine(x + 4, -23.2, 0.82)
    tree(x + 4.66, -18.96, 0.68, slot === 0 ? 2 : 1)
    drift(x - 3.31, -22.1, 2.1, 1.34, slot + 1, 36)
    drift(x + 3.99, -19.67, 1.57, 2.69, slot + 2, 43)
    for (let j = 0; j < 68; j++) grass(x + jitter(5.96), -21 + jitter(4.09), 0.5 + rand() * 0.45)
    lantern(x - 4.9, -17.85)
  }
  plantForest({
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
  })
  park.traverse((o) => {
    o.park = true
    if (o.isMesh && o.material === wild && o.geometry.attributes.position.count < 160) o.skipPick = true
  })
}
