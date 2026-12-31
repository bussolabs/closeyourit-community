import { createWorld } from "coworker_office/world"
import { createGardenLife, createUmbrella } from "coworker_office/garden"
import { createAtmosphere } from "coworker_office/atmosphere"
import { createSpecialRooms } from "coworker_office/rooms"
import { createOfficeDetails } from "coworker_office/details"
import { plantPark } from "coworker_office/park"

export function buildCampus({ T, library, sync, motionPreference, labels, scene, active, toggleSky, renderer, isNight, visit }) {
  const V = T.Vector3,
    chairs = [],
    wingIds = ["archive", "observatory", "workshop"]
  const model = new T.Group(),
    cube = new T.BoxGeometry(),
    lamps = [],
    switches = new Map(),
    umbrellas = []
  let studio = model
  function at(x, y, z, fn, angle = 0, s = 1) {
    const parent = studio,
      g = (studio = group(x, y, z))
    g.rotation.y = angle
    g.scale.setScalar(s)
    fn()
    studio = parent
    return g
  }

  let seed = 632
  const rand = () => (seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0) / 4294967296,
    pi = Math.PI
  const mat = (color, opts = {}) => new T.MeshStandardMaterial({ color, ...opts }),
    flat = (color) => new T.MeshBasicMaterial({ color, toneMapped: false })
  function texture(w, h, draw) {
    const c = document.createElement("canvas")
    c.width = w
    c.height = h
    const g = c.getContext("2d")
    draw(g, w, h)
    const t = new T.CanvasTexture(c)
    t.colorSpace = T.SRGBColorSpace
    t.anisotropy = 8
    t.wrapS = t.wrapT = T.RepeatWrapping
    return t
  }
  const timber = texture(1024, 256, (g, w, h) => {
    g.fillStyle = "#edc294"
    g.fillRect(0, 0, w, h)
    for (let i = 0; i < 1600; i++) {
      let y = rand() * h
      g.beginPath()
      g.moveTo(0, y)
      g.bezierCurveTo(320, y + rand() * 12, 620, y - rand() * 12, w, y)
      g.lineWidth = 0.2 + rand() * 1.25
      g.strokeStyle = rand() < 0.4 ? "#fff9ea19" : "#80462013"
      g.stroke()
    }
  })
  const fuzz = texture(256, 256, (g, w, h) => {
    g.fillStyle = "#d5d5d5"
    g.fillRect(0, 0, w, h)
    for (let i = 0; i < 60000; i++) {
      g.fillStyle = rand() < 0.5 ? "#ffffff73" : "#6d6d6d56"
      g.fillRect(rand() * w, rand() * h, 1, 1)
    }
  })
  fuzz.repeat.set(3, 3)
  const fabric = (c) =>
    new T.MeshPhysicalMaterial({
      color: c,
      roughness: 0.96,
      sheen: 1,
      sheenColor: new T.Color(0xffefe6),
      sheenRoughness: 0.65,
      bumpMap: fuzz,
      bumpScale: 0.0018,
      map: fuzz,
    })
  const oak = mat(0xffe6c6, { map: timber }),
    walnut = mat(0xb77b5d, { map: timber }),
    dark = mat(0x302a35),
    brass = mat(0xd79c50, { metalness: 0.34, roughness: 0.3 }),
    ivory = mat(0xffedd2),
    green = mat(0x286b62),
    red = mat(0xce5940),
    clay = mat(0xc0714b),
    navy = mat(0x263e50),
    mint = mat(0x88af99),
    honey = mat(0xf0af45),
    paper = mat(0xfff1cf),
    wall = mat(0x95b6ab, { bumpMap: fuzz, bumpScale: 0.001 })
  const sphere = new T.SphereGeometry(1, 20, 14),
    cache = new Map()
  function mesh(geo, m, x, y, z, parent = studio) {
    const o = new T.Mesh(geo, m)
    o.position.set(x, y, z)
    o.castShadow = o.receiveShadow = true
    parent.add(o)
    return o
  }
  function group(x, y, z, parent = studio) {
    const g = new T.Group()
    g.position.set(x, y, z)
    parent.add(g)
    return g
  }
  function box(x, y, z, w, h, d, m, r = 0.018, parent = studio) {
    if (!r) {
      const o = mesh(cube, m, x, y, z, parent)
      o.scale.set(w, h, d)
      return o
    }
    r = Math.min(w / 2, h / 2, d / 2, r)
    const key = [w, h, d, r].join()
    if (!cache.has(key)) {
      const n = r > 0.04 ? 7 : r > 0.008 ? 4 : 1,
        geo = new T.BoxGeometry(w, h, d, n, n, n),
        p = geo.attributes.position,
        no = geo.attributes.normal
      if (r)
        for (let i = 0; i < p.count; i++) {
          let a = new V().fromBufferAttribute(p, i),
            b = a.clone()
          for (let k = 0; k < 3; k++) {
            let l = [w, h, d][k] / 2 - r
            b.setComponent(k, T.MathUtils.clamp(a.getComponent(k), -l, l))
          }
          let norm = a.sub(b).normalize()
          b.addScaledVector(norm, r)
          p.setXYZ(i, b.x, b.y, b.z)
          no.setXYZ(i, norm.x, norm.y, norm.z)
        }
      cache.set(key, geo)
    }
    return mesh(cache.get(key), m, x, y, z, parent)
  }
  function ball(x, y, z, w, h, d, m, parent = studio) {
    const o = mesh(sphere, m, x, y, z, parent)
    o.scale.set(w, h, d)
    return o
  }
  const plane = new T.PlaneGeometry(),
    shadows = new Map()
  function tube(x, y, z, r, h, m, parent = studio, top = r) {
    const key = "c" + top / r
    if (!cache.has(key)) cache.set(key, new T.CylinderGeometry(top / r, 1, 1, 24))
    const o = mesh(cache.get(key), m, x, y, z, parent)
    o.scale.set(r, h, r)
    return o
  }
  function torus(x, y, z, r, t, m, parent = studio) {
    const key = "t" + t / r
    if (!cache.has(key)) cache.set(key, new T.TorusGeometry(1, t / r, 8, 36))
    const o = mesh(cache.get(key), m, x, y, z, parent)
    o.scale.setScalar(r)
    return o
  }
  function ao(x, y, z, w, d, opacity = 0.55, parent = studio) {
    if (!shadows.has(opacity))
      shadows.set(opacity, new T.MeshBasicMaterial({ map: aoMap, transparent: true, opacity, depthWrite: false }))
    const o = mesh(plane, shadows.get(opacity), x, y, z, parent)
    o.rotation.x = -pi / 2
    o.scale.set(w, d, 1)
    o.castShadow = o.receiveShadow = false
    return o
  }

  function bar(a, b, r, m, parent = studio) {
    let v = new V(...a),
      d = new V(...b).sub(v),
      c = v.addScaledVector(d, 0.5)
    let o = tube(c.x, c.y, c.z, r, d.length(), m, parent)
    o.quaternion.setFromUnitVectors(new V(0, 1, 0), d.normalize())
    return o
  }
  const aoMap = texture(128, 128, (g) => {
    const a = g.createRadialGradient(64, 64, 0, 64, 64, 64)
    a.addColorStop(0, "#1d0d07ff")
    a.addColorStop(0.52, "#1d0d0766")
    a.addColorStop(1, "#1d0d0700")
    g.fillStyle = a
    g.fillRect(0, 0, 128, 128)
  })
  const floorMats = [0xf1c399, 0xecc699, 0xe7b590, 0xedc9ae, 0xeabd9a].map((c) => mat(c, { map: timber }))
  const rug = fabric(0xc35841),
    border = fabric(0xffc991)
  const trees = [0x4d9369, 0x99b455, 0x417e65].map((c) => mat(c))
  const palette = [red, navy, mint, honey, ivory, green, clay]
  const readingMeshes = new Map()
  let nextPage = 0
  function readable(root, kind) {
    const entry = library.length ? library[nextPage++ % library.length] : null
    const item = { root, kind, entry, position: root.position.clone(), rotation: root.rotation.clone(), amount: 0 }

    root.traverse((n) => {
      if (n.isMesh) readingMeshes.set(n, item)
    })
  }
  function books(x, y, z, n, s = 1) {
    for (let i = 0; i < n; i++) {
      let h = (0.3 + rand() * 0.23) * s,
        w = (0.08 + rand() * 0.058) * s
      x += w / 2
      const book = group(x, y, z)
      box(0, h / 2, 0, w, h, 0.29 * s, palette[(i + Math.floor(y * 4)) % 7], 0.012, book)
      for (let ty of [0.13, 0.19, 0.81])
        box(0, ty * h, 0.146 * s, w * 0.8, 0.012, 0.008, ty === 0.81 ? paper : brass, 0.002, book)
      readable(book, "book")
      x += w / 2 + 0.009
    }
  }
  function shelf() {
    for (const x of [-3.23, -1.94]) box(x, 1.5, -1.72, 0.1, 3, 0.53, walnut)
    box(-2.58, 1.5, -1.97, 1.32, 3, 0.08, walnut)
    for (let i = 0; i < 5; i++) {
      let y = 0.21 + i * 0.63
      box(-2.58, y, -1.71, 1.4, 0.083, 0.57, oak)
      books(-3.13, y + 0.045, -1.62, i % 2 ? 7 : 5)
    }
  }
  function board() {
    box(-1, 1.94, -1.99, 1.5, 1.08, 0.105, walnut)
    box(-1, 1.94, -1.923, 1.39, 0.97, 0.05, mat(0xb88053))
    for (let i = 0; i < 6; i++) {
      const hinge = group(-1.47 + (i % 3) * 0.455, 2.11 - Math.floor(i / 3) * 0.405, -1.874 + rand() * 0.026)
      hinge.rotation.z = (rand() - 0.5) * 0.36
      const offset = new V(0, 0.132, 0).applyQuaternion(hinge.quaternion)
      hinge.position.add(offset)
      const page = group(0, -0.132, 0, hinge)
      box(0, 0, 0, 0.346, 0.34, 0.01, i === 3 ? honey : paper, 0.003, page)
      if (i % 2 === 0) {
        box(0, 0.02, 0.009, 0.29, 0.237, 0.008, [mint, honey, green][i / 2], 0.001, page)
        ball(-0.05, 0.042, 0.016, 0.06, 0.06, 0.006, ivory, page)
      } else
        for (let j = 0; j < 4; j++) box(-0.016, 0.046 - j * 0.043, 0.008, 0.18 + rand() * 0.08, 0.009, 0.003, walnut, 0, page)
      ball(0, 0, 0.02, 0.022, 0.021, 0.022, red, hinge)
      readable(hinge, "note")
    }
  }
  const foliage = new Map()
  function plant(x, y, z, s) {
    const stems = []
    let p = group(x, y, z)
    p.scale.setScalar(s)
    ao(x, y + 0.002, z, 0.93 * s, 0.87 * s, 0.9)
    tube(0, 0.16, 0, 0.183, 0.32, clay, p, 0.23)
    tube(0, 0.31, 0, 0.248, 0.073, clay, p)
    tube(0, 0.349, 0, 0.222, 0.012, mat(0x522d20), p)
    for (let i = 0; i < 13; i++) {
      let a = i * 2.4,
        r = 0.14 + rand() * 0.28,
        h = 0.49 + rand() * 0.48,
        dx = Math.cos(a) * r,
        dz = Math.sin(a) * r
      const root = group(0, 0.31, 0, p)
      bar([0, 0, 0], [dx, h - 0.31, dz], 0.01, green, root)
      let leaf = ball(dx, h - 0.31, dz, 0.096, 0.212, 0.026, trees[i % 3], root)
      leaf.rotation.order = "YXZ"
      leaf.rotation.y = pi / 2 - a
      leaf.rotation.x = 0.58 + rand() * 0.78
      const stem = {
        leaf,
        root,
        plant: stems,
        velocity: new V(),
        bend: new V(),
        lastHit: -Infinity,
        frequency: 12 + 4 * (1 - h) + (i % 3),
      }
      stems.push(stem)
      foliage.set(leaf, stem)
    }
  }
  const screen = texture(768, 440, (g, w, h) => {
    g.fillStyle = "#132437"
    g.fillRect(0, 0, w, h)
    g.fillStyle = "#2c3c4e"
    g.fillRect(0, 0, w, 40)
    for (let i = 0; i < 3; i++) {
      g.fillStyle = ["#ed8465", "#ffc977", "#78cbb7"][i]
      g.beginPath()
      g.arc(23 + 24 * i, 20, 7, 0, pi * 2)
      g.fill()
    }
    for (let i = 0; i < 14; i++) {
      let x = 54 + (i % 5) * 23
      for (let j = 0; j < 4; j++) {
        let len = rand() * 86 + 28
        g.fillStyle = ["#faab7b", "#9dbdfd", "#80dbbd", "#f2dcab"][(j + i) % 4]
        g.fillRect(x, 76 + i * 24, len, 9)
        x += len + 14
      }
    }
  })
  const display = new T.MeshBasicMaterial({ map: screen, toneMapped: false })
  function taskLamp() {
    const lampGlow = flat(0xffedb5)
    const lampFixture = group(0, 0, 0)
    tube(-1.427, 0.976, -0.91, 0.191, 0.076, green, lampFixture)
    bar([-1.43, 1, -0.91], [-1.52, 1.69, -0.88], 0.028, brass, lampFixture)
    bar([-1.52, 1.69, -0.88], [-1.17, 1.84, -0.63], 0.028, brass, lampFixture)
    ball(-1.52, 1.69, -0.88, 0.059, 0.059, 0.059, brass, lampFixture)
    const shade = group(-1.17, 1.737, -0.63, lampFixture)
    shade.rotation.z = 0.41
    shade.rotation.x = -0.48
    tube(0, 0, 0, 0.219, 0.206, green, shade, 0.103)
    tube(0, -0.106, 0, 0.216, 0.013, lampGlow, shade)
    ball(0, -0.11, 0, 0.084, 0.057, 0.084, lampGlow, shade)
    torus(0, -0.107, 0, 0.219, 0.011, brass, shade).rotation.x = pi / 2
    registerLamp(lampFixture, lampGlow, -1.085, 1.521, -0.59, 0.956)
  }
  function station(i) {
    const rug = carpets[i % carpets.length]
    box(0.15, 0.021, 0.63, 4.12, 0.042, 2.38, rug, 0.02)
    for (const s of [-1, 1]) {
      for (const i of [0, 0.068]) box(0.15, 0.043, 0.63 + s * (1.09 - i), 3.94, 0.005, 0.024, border, 0)
      for (let j = 0; j < 48; j++) box(0.15 + s * 2.1, 0.022, -0.52 + j * 0.049, 0.12, 0.026, 0.016, border, 0)
      for (let j = 0; j < 16; j++)
        box(-1.67 + j * 0.24, 0.046, 0.63 + s * 0.926, 0.076, 0.005, 0.076, border, 0).rotation.y = pi / 4
    }
    box(0, 0.852, -0.76, 3.55, 0.156, 1.3, oak, 0.049)
    box(0, 0.762, -0.76, 3.43, 0.059, 1.22, walnut)
    for (let x of [-1.56, 1.56])
      for (let z of [-1.21, -0.31]) {
        tube(x, 0.406, z, 0.054, 0.75, walnut, studio, 0.092)
        tube(x, 0.087, z, 0.063, 0.087, brass)
        ao(x, 0.05, z, 0.46, 0.39)
      }
    box(-1.22, 0.47, -0.74, 0.71, 0.6, 1.04, walnut)
    for (let y of [0.34, 0.609]) {
      box(-1.22, y, -0.211, 0.665, 0.256, 0.052, oak)
      bar([-1.22, y, -0.187], [-1.22, y, -0.139], 0.027, brass)
      ball(-1.22, y, -0.13, 0.052, 0.052, 0.023, brass)
    }
    ao(-1, 0.049, -0.27, 2.52, 1.02)
    box(-0.1, 0.94, -0.66, 1.95, 0.016, 0.92, green)
    box(-0.23, 0.965, -0.956, 0.57, 0.031, 0.29, dark)
    box(-0.23, 1.147, -0.984, 0.1, 0.358, 0.072, navy)
    box(-0.23, 1.492, -0.99, 1.34, 0.803, 0.096, dark, 0.045)
    box(-0.23, 1.498, -0.936, 1.26, 0.714, 0.018, display, 0.006)
    box(-0.23, 1.073, -0.95, 1.47, 0.075, 0.36, oak)
    for (let x of [-0.8, 0.34]) box(x, 1.011, -0.95, 0.059, 0.11, 0.286, walnut)
    box(-0.18, 0.974, -0.424, 0.88, 0.056, 0.274, navy)
    for (let i = 0; i < 4; i++)
      for (let j = 0; j < 13; j++)
        box(
          -0.565 + j * 0.064,
          1.01,
          -0.515 + i * 0.06,
          0.055,
          0.022,
          0.051,
          i === 0 && j === 0 ? red : i === 3 ? mint : ivory,
          0.006,
        )
    ball(0.473, 0.981, -0.415, 0.076, 0.044, 0.113, ivory)
    taskLamp()
    tube(-1.302, 1.053, -0.377, 0.094, 0.239, ivory, studio, 0.108)
    tube(-1.302, 1.174, -0.377, 0.097, 0.004, mat(0x53271b))
    torus(-1.302, 1.174, -0.377, 0.104, 0.009, ivory).rotation.x = pi / 2
    torus(-1.412, 1.06, -0.377, 0.072, 0.018, ivory)
    for (let i = 0; i < 3; i++) {
      const book = group(1.34, 0.966 + i * 0.069, -0.8)
      box(0, 0, 0, 0.504, 0.067, 0.646, palette[i], 0.01, book).rotation.y = i * 0.065
      box(0, 0, 0.325, 0.462, 0.043, 0.015, paper, 0.004, book)
      readable(book, "stack")
    }
    plant(1.36, 1.14, -0.83, 0.56)
    tube(0.85, 1.055, -1.15, 0.095, 0.25, brass)
    for (let i = 0; i < 6; i++)
      bar([0.85, 1.05, -1.15], [0.78 + rand() * 0.16, 1.3 + rand() * 0.18, -1.2 + rand() * 0.1], 0.017, palette[i])
    if (!i) {
      for (let i = 0; i < 2; i++) {
        let x = -1.52 + i * 0.479
        box(x, 2.69, -1.824, 0.074, 0.234, 0.29, walnut)
      }
      box(-1, 2.837, -1.797, 1.69, 0.062, 0.39, oak)
      books(-1.7, 2.87, -1.76, 6, 0.83)
      plant(-0.52, 2.869, -1.82, 0.64)
    }
    ao(-1.302, 0.932, -0.377, 0.39, 0.39, 0.79)
    ao(-1.42, 0.932, -0.91, 0.73, 0.68, 0.74)
    ao(0.85, 0.932, -1.15, 0.42, 0.4, 0.87)
    ao(1.34, 0.932, -0.8, 0.93, 0.97, 0.85)
    ao(-0.23, 0.951, -0.94, 1.89, 0.63, 0.53)
    ao(-0.18, 0.951, -0.424, 1.22, 0.5, 0.75)
    ao(0.473, 0.951, -0.415, 0.28, 0.39, 0.86)
    ao(0.1, 0.049, 0.12, 4.4, 1.44, 0.45)
    const chair = group(0.19, 0, 0.614),
      velvet = seats[i % seats.length]
    chair.rotation.y = i ? pi + (rand() - 0.5) * 0.8 : 0.27
    ao(0.19, 0.052, 0.61, 2.35, 1.68, 0.78)
    tube(0, 0.357, 0, 0.075, 0.45, brass, chair)
    for (let i = 0; i < 5; i++) {
      let a = (i * 2 * pi) / 5,
        x = 0.516 * Math.sin(a),
        z = 0.516 * Math.cos(a)
      bar([0, 0.27, 0], [x, 0.164, z], 0.042, navy, chair)
      ball(x, 0.126, z, 0.076, 0.08, 0.063, dark, chair)
      ao(x, 0.053, z, 0.33, 0.32, 0.78, chair)
    }
    box(0, 0.494, 0, 1.06, 0.105, 0.798, walnut, 0.05, chair)
    box(0, 0.597, 0, 1.143, 0.21, 0.885, velvet, 0.105, chair)
    box(0, 1.049, -0.412, 1.204, 1.095, 0.23, velvet, 0.114, chair).rotation.x = -0.14
    for (let s of [-1, 1]) {
      box(0.616 * s, 0.732, -0.044, 0.104, 0.312, 0.777, velvet, 0.065, chair)
      box(0.616 * s, 0.893, -0.05, 0.121, 0.043, 0.72, walnut, 0.032, chair)
    }
    if (!i) {
      ao(0, 0.705, 0, 1.35, 0.96, 0.91, chair)
      for (let s of [-1, 1]) ao(0.218 * s, 0.706, 0.32, 0.5, 0.27, 0.87, chair)
    }
    chairs.push(chair)
  }
  function first() {
    shelf()
    board()
    station(0)
    plant(2.4, 0.01, -0.8, 1.85)
    plant(2.31, 1.1, -1.88, 0.8)
    plant(-2.02, 0.01, 0.68, 1.27)
  }
  const carpets = [rug, fabric(0x608688), fabric(0xb18846)],
    seats = [fabric(0x196364), fabric(0x284868), fabric(0x9c5035)],
    path = mat(0xe4c6a9),
    stone = mat(0xb2aba8),
    cream = mat(0xf0d6b1),
    terra = mat(0xdb9571),
    blue = mat(0x7d9bb2),
    sage = mat(0xbacad0),
    coffee = mat(0x431d16),
    led = flat(0x68ffdc)
  const glowMap = texture(128, 128, (g) => {
    const f = g.createRadialGradient(64, 64, 2, 64, 64, 64)
    f.addColorStop(0, "#ffb34cbc")
    f.addColorStop(1, "#ffaf2700")
    g.fillStyle = f
    g.fillRect(0, 0, 128, 128)
  })
  function registerLamp(root, bulb, x, y, z, floor) {
    const cone = new T.MeshBasicMaterial({
      map: glowMap,
      blending: T.AdditiveBlending,
      transparent: true,
      opacity: 0.43,
      depthWrite: false,
    })
    const halo = mesh(plane, cone, x, floor, z, studio)
    halo.rotation.x = -pi / 2
    halo.scale.setScalar(Math.min(2.5, (y - floor) * 2))
    halo.castShadow = false
    const lamp = { root, bulb, cone, source: group(x, y, z), on: true }
    lamps.push(lamp)
    root.traverse((o) => {
      if (o.isMesh) switches.set(o, lamp)
    })
  }
  function standing(x, z, y = 0.01) {
    at(x, y, z, () => {
      const globe = flat(0xffdf96),
        root = group(0, 0, 0)
      tube(0, 0.05, 0, 0.32, 0.1, walnut, root)
      tube(0, 0.96, 0, 0.035, 1.83, brass, root)
      tube(0, 1.9, 0, 0.41, 0.53, globe, root, 0.31)
      for (const [h, r] of [
        [1.63, 0.412],
        [2.17, 0.312],
      ])
        torus(0, h, 0, r, 0.017, brass, root).rotation.x = pi / 2
      bar([0.19, 1.7, 0], [0.19, 1.36, 0], 0.007, brass, root)
      ball(0.19, 1.35, 0, 0.035, 0.06, 0.035, brass, root)
      registerLamp(root, globe, 0, 1.54, 0, 0.015)
      ao(0, 0.01, 0, 1.3, 1.3)
    })
  }
  function print(x, y, z, width, height, colors = [navy, honey, red, green]) {
    box(x, y, z, width + 0.13, height + 0.13, 0.09, walnut)
    const map = texture(640, 420, (g, w, h) => {
      g.fillStyle = "#ffedcd"
      g.fillRect(0, 0, w, h)
      g.beginPath()
      g.arc(w * 0.63, h * 0.35, 82, 0, pi * 2)
      g.fillStyle = "#" + colors[1].color.getHexString()
      g.fill()
      for (let i = 0; i < 3; i++) {
        g.beginPath()
        g.moveTo(-50, 420)
        for (let j = -1; j < 12; j++) g.lineTo(j * 68, 216 + 54 * i + 64 * Math.sin(j * 0.72 + i * 2))
        g.lineTo(720, 440)
        g.closePath()
        g.fillStyle = "#" + colors[[2, 3, 0][i]].color.getHexString()
        g.fill()
      }
    })
    const o = mesh(plane, mat(0xffffff, { map }), x, y, z + 0.05)
    o.scale.set(width, height, 1)
  }
  function sign(x, y, z, text, w, h, bg = "#174944") {
    const map = texture(1024, 180, (g, a, b) => {
      g.fillStyle = bg
      g.fillRect(0, 0, a, b)
      g.fillStyle = "#fff0cc"
      g.textAlign = "center"
      g.font = "600 106px system-ui"
      g.fillText(text, a / 2, 126, 934)
    })
    box(x, y, z, w + 0.1, h + 0.1, 0.12, brass)
    const o = mesh(plane, mat(0xffffff, { map }), x, y, z + 0.065)
    o.scale.set(w, h, 1)
  }
  function room(l, b, r, f, color, finish = green, tile = false, open = false) {
    const x = (l + r) / 2,
      z = (b + f) / 2,
      w = r - l,
      d = f - b
    box(x, -0.1, z, w, 0.16, d, walnut, 0)
    const rows = Math.round(d / (tile ? 0.67 : 0.39)),
      cols = Math.round(w / (tile ? 0.67 : 2.55)),
      dz = d / rows,
      dx = w / cols
    for (let j = 0; j < rows; j++)
      for (let i = 0; i <= cols; i++) {
        const a = Math.max(0, i - (tile ? 0 : (j % 2) * 0.5)),
          c = Math.min(cols, i + 1 - (tile ? 0 : (j % 2) * 0.5))
        if (c > a)
          box(
            l + (a + c) * dx * 0.5,
            -0.01,
            b + (j + 0.5) * dz,
            (c - a) * dx - 0.009,
            0.02,
            dz - 0.009,
            tile ? ((i + j) % 2 ? ivory : color) : floorMats[Math.floor(rand() * 5)],
            0,
          )
      }
    if (!open) {
      box(x, 1.67, b, w, 3.34, 0.19, color, 0)
      for (let j = 0; j < w * 3 - 1; j++) box(l + 0.2 + j / 3, 0.49, b + 0.125, 0.322, 0.98, 0.12, finish, 0.009)
      for (let y of [0.08, 1.01, 3.33]) box(x, y, b + 0.07, w + 0.08, 0.105, 0.29, walnut)
    }
    for (let s of [-1, 1]) {
      const edge = x + (s * w) / 2
      box(edge, 0.34, z, 0.15, 0.68, d, color, 0)
      box(edge, 0.694, z, 0.2, 0.064, d, oak)
      const wing = w / 2 - 1.24
      for (const y of [0.18, 0.38])
        box(x + s * (1.24 + wing / 2), y, f, wing, y === 0.18 ? 0.36 : 0.055, y === 0.18 ? 0.16 : 0.21, y === 0.18 ? finish : oak)
    }
  }
  function windowBay(x, z, w = 2.8) {
    box(x, 2.14, z, w, 1.95, 0.13, navy)
    box(x, 2.14, z + 0.08, w - 0.12, 1.83, 0.08, blue)
    for (let s of [-1, 0, 1]) box(x + s * (w / 2 - 0.05), 2.14, z + 0.15, 0.085, 1.94, 0.13, ivory)
    for (let s of [-1, 0, 1]) box(x, 2.14 + s * 0.94, z + 0.15, w, 0.074, 0.13, ivory)
    box(x, 1.115, z + 0.21, w + 0.16, 0.12, 0.48, oak)
    plant(x + w * 0.28, 1.19, z + 0.27, 0.79)
  }
  function table(x, z, w, d, h = 0.88) {
    box(x, h - 0.07, z, w, 0.14, d, oak, 0.064)
    box(x, h - 0.165, z, w - 0.19, 0.06, d - 0.19, walnut)
    for (let s of [-1, 1])
      for (let t of [-1, 1])
        tube(x + s * (w / 2 - 0.21), (h - 0.19) / 2, z + t * (d / 2 - 0.2), 0.061, h - 0.18, walnut, studio, 0.095)
    ao(x, 0.011, z, w * 1.35, d * 1.6)
  }
  function dining(x, z, rot = pi, velvet = seats[0], y = 0.012) {
    at(
      x,
      y,
      z,
      () => {
        box(0, 0.491, 0, 0.853, 0.17, 0.758, velvet, 0.083)
        box(0, 0.417, 0, 0.78, 0.084, 0.701, walnut, 0.04)
        box(0, 0.898, -0.333, 0.884, 0.57, 0.158, velvet, 0.078).rotation.x = -0.14
        for (let s of [-1, 1])
          for (let t of [-1, 1])
            bar([s * 0.31, 0, t * 0.29], [s * 0.276, t === -1 ? 0.697 : 0.421, t === -1 ? -0.318 : 0.258], 0.041, walnut)
        ao(0, 0.005, 0, 1.42, 1.34, 0.75)
      },
      rot,
    )
  }
  function cup(x, y, z, c = ivory) {
    tube(x, y + 0.017, z, 0.166, 0.024, c)
    tube(x, y + 0.11, z, 0.067, 0.16, c, studio, 0.097)
    tube(x, y + 0.191, z, 0.084, 0.005, coffee)
    torus(x + 0.099, y + 0.117, z, 0.052, 0.013, c)
  }
  function journal(x, y, z, m = red, angle = 0.16) {
    const o = group(x, y + 0.034, z)
    o.rotation.y = angle
    box(0, 0, 0, 0.466, 0.068, 0.604, m, 0.014, o)
    box(0.01, 0, 0.3, 0.43, 0.04, 0.008, paper, 0, o)
    box(-0.176, 0.037, 0, 0.019, 0.005, 0.58, brass, 0, o)
    readable(o, "stack")
  }
  function sofa(x, z, c, angle = 0) {
    at(
      x,
      0,
      z,
      () => {
        for (let s of [-1, 1]) {
          box(1.54 * s, 0.53, 0, 0.31, 0.85, 1.29, c, 0.145)
          for (let a of [-1, 1]) tube(s * 1.39, 0.12, 0.42 * a, 0.076, 0.24, walnut)
        }
        box(0, 0.275, 0, 3.03, 0.3, 1.25, c, 0.13)
        for (let i = -1; i <= 1; i++) {
          box(i * 0.923, 0.53, 0.109, 0.92, 0.3, 1.03, c, 0.147)
          box(i * 0.923, 0.888, -0.48, 0.931, 0.91, 0.358, c, 0.168).rotation.x = -0.14
          for (let j of [-1, 1]) ball(i * 0.923 + 0.17 * j, 0.96, -0.291, 0.029, 0.029, 0.022, brass)
          if (i) {
            const o = box(i * 1.071, 0.921, -0.051, 0.586, 0.547, 0.276, i > 0 ? border : rug, 0.13)
            o.rotation.set(-0.37, 0.32 * i, -0.37 * i)
          }
        }
        ao(0, 0.012, 0, 5.1, 2.3, 0.86)
      },
      angle,
    )
  }
  function cabinet(x, z, w, h, d, m = green) {
    box(x, h / 2, z, w, h, d, m)
    const n = Math.ceil(w / 0.8)
    for (let i = 0; i < n; i++) {
      let xx = x - w / 2 + (w / n) * (i + 0.5)
      box(xx, h * 0.49, z + d / 2, w / n - 0.032, h * 0.89, 0.065, m, 0.027)
      box(xx, h * 0.77, z + d / 2 + 0.065, 0.224, 0.036, 0.085, brass)
    }
    box(x, h - 0.04, z, w + 0.109, 0.099, d + 0.1, oak)
  }
  function deskWall() {
    const z = -9.81
    for (let [x, w] of [
      [-8, 3],
      [-2.045, 3.37],
      [3.95, 3.1],
    ])
      box(x, 1.76, z, w, 3.54, 0.2, wall, 0)
    for (let x of [-5.11, 1]) {
      box(x, 0.54, z, 2.8, 1.08, 0.2, wall)
      box(x, 3.42, z, 2.8, 0.22, 0.2, wall)
      for (let a of [-1.38, 0, 1.38]) box(x + a, 2.2, z + 0.11, 0.092, 2.36, 0.19, ivory)
      for (let y of [1.08, 2.27, 3.3]) box(x, y, z + 0.11, 2.9, 0.09, 0.18, ivory)
      box(x, 1.04, z + 0.22, 3.04, 0.105, 0.48, oak)
    }
    for (let j = 0; j < 48; j++) box(-9.345 + j * 0.312, 0.47, z + 0.13, 0.306, 0.94, 0.085, green, 0.01)
    for (let y of [0.08, 0.95, 3.54]) box(-2, y, z + 0.1, 15.09, 0.1, 0.25, walnut)
  }
  room(-9.5, -10, 5.5, 0, wall, green, false, true)
  deskWall()
  at(-6.5, 0, -7.65, first)
  for (let i = 1; i < 6; i++) at(-6.5 + (i % 3) * 4.68, 0, i < 3 ? -7.65 : -2.45, () => station(i))
  at(6.97, 0, -7.65, shelf)
  at(4.5, 0, -7.65, board)
  print(-2, 2.17, -9.62, 2.37, 1.48)
  plant(4.92, 0, -4, 1.38)
  plant(-8.81, 0, -2.83, 1.67)
  standing(4.94, -1.03)
  room(-22.5, -10, -13, -4, cream, green)
  sign(-18, 2.25, -9.833, "CloseYourIt", 4.24, 0.791)
  for (let x of [-21.12, -14.53]) windowBay(x, -9.83, 2.19)
  cabinet(-18, -6.8, 5.3, 1.05, 1)
  for (let i = 0; i < 43; i++) box(-20.52 + i * 0.12, 0.537, -6.18, 0.075, 0.858, 0.074, walnut)
  box(-18, 0.493, -6.114, 5.2, 0.06, 0.062, brass)
  box(-17.45, 1.42, -6.8, 1.09, 0.629, 0.086, navy, 0.04)
  tube(-17.45, 1.16, -6.8, 0.048, 0.22, brass)
  plant(-15.89, 1.064, -6.7, 0.71)
  journal(-19.42, 1.063, -6.64, navy)
  at(-18.691, 0.122, -6.04, taskLamp, 0, 1)
  plant(-21.61, 0, -6.9, 1.74)
  standing(-13.81, -7)
  box(-18, 0.016, -5.122, 3.4, 0.03, 1.48, carpets[1])
  for (let i = -1; i <= 1; i++) box(-18 + i * 0.337, 0.034, -5.16, 0.172, 0.008, 0.172, border, 0).rotation.y = 0.785
  const custom = new Map(),
    effects = []
  function action(root, title, run) {
    const item = { title, run }
    root.traverse((n) => {
      if (n.isMesh) custom.set(n, item)
    })
  }
  function stream(x, y, z, h, m) {
    const o = tube(x, y, z, 0.014, h, m)
    o.scale.y = 0.00001
    o.position.y = y
    return (a) => {
      o.scale.y = Math.max(0.00001, h * a)
      o.position.y = y - (h * a) / 2
      sync(o)
    }
  }
  function espresso(x, y, z) {
    at(x, y, z, () => {
      const flows = [-1, 1].map((s) => stream(s * 0.27, 0.415, 0.298, 0.084, coffee))
      const indicator = flat(0xff9a62)
      ball(0.274, 0.703, 0.396, 0.036, 0.036, 0.019, indicator)
      actionCoffee()
      function actionCoffee() {
        let start = -5000
        const machine = studio
        effects.push((time) => {
          const t = (time - start) / 2600
          if (t > 1.3) return
          const active = t >= 0 && t < 1
          indicator.color.set(active ? 0x5dffc1 : 0xff9a62)
          const a = active ? (motionPreference.matches ? 1 : Math.min(t * 6, (1 - t) * 6, 1)) : 0
          flows.forEach((f) => f(a))
        })
        queueMicrotask(() =>
          action(machine, labels.coffee, () => {
            start = performance.now()
          }),
        )
      }
      box(0, 0.413, -0.111, 1.095, 0.821, 0.472, red, 0.084)
      box(0, 0.701, 0.083, 1.2, 0.283, 0.618, red, 0.083)
      box(0, 0.077, 0.139, 1.21, 0.123, 0.705, navy, 0.05)
      for (let s of [-1, 1]) {
        tube(0.269 * s, 0.501, 0.262, 0.074, 0.191, navy)
        bar([0.27 * s, 0.493, 0.261], [0.34 * s, 0.493, 0.59], 0.035, walnut)
        ball(0.428 * s, 0.7, 0.396, 0.036, 0.036, 0.016, s < 0 ? led : honey)
        cup(0.276 * s, 0.143, 0.308)
        tube(s * 0.34, 0.93, -0.068, 0.097, 0.171, ivory)
      }
      tube(0, 0.701, 0.39, 0.122, 0.043, brass).rotation.x = pi / 2
      tube(0, 0.701, 0.415, 0.101, 0.031, ivory).rotation.x = pi / 2
      box(0.021, 0.716, 0.433, 0.014, 0.1, 0.01, navy, 0).rotation.z = -0.66
    })
  }
  room(-22.5, -2, -13, 4.5, cream, green, true)
  cabinet(-18.28, -1.23, 7.36, 0.98, 1.09)
  for (let row = 0; row < 5; row++)
    for (let i = 0; i < 22; i++)
      box(-21.99 + i * 0.38, 1.16 + 0.31 * row, -1.84, 0.369, 0.298, 0.05, (row + i) % 3 ? mint : wall, 0.013)
  espresso(-20.324, 0.99, -1.21)
  for (let i = 0; i < 2; i++) {
    const width = i ? 3.43 : 4.45
    const y = 2.03 + 0.637 * i,
      back = i ? -1.905 : -1.815
    box(-19.585 + width / 2, y, (back - 1.177) / 2, width, 0.078, -1.177 - back, oak)
    for (const x of [-19.32, -19.85 + width]) {
      box(x, y - 0.141, back + 0.02, 0.046, 0.202, 0.04, brass, 0.005)
      bar([x, y - 0.222, back + 0.02], [x, y - 0.054, -1.389], 0.017, brass)
      box(x, y - 0.054, (back - 1.313) / 2, 0.047, 0.03, -1.313 - back, brass, 0.005)
    }
    for (let j = 0; j < 7; j++) {
      let x = -19.2 + j * 0.417,
        y = 2.069 + 0.637 * i
      tube(x, y + 0.155, -1.54, 0.137, 0.31, palette[(i + j) % 7])
      tube(x, y + 0.324, -1.54, 0.142, 0.054, walnut)
      box(x, y + 0.14, -1.406, 0.156, 0.095, 0.01, paper, 0)
    }
  }
  plant(-15.59, 2.069, -1.353, 0.623)
  plant(-21.56, 0.99, -1.2, 0.86)
  box(-13.94, 1.223, -1.19, 1.32, 2.44, 1.186, mint, 0.09)
  for (let y of [0.72, 1.926]) {
    box(-13.94, y, -0.583, 1.28, y < 1 ? 1.373 : 0.952, 0.143, mint, 0.064)
    box(-14.39, y, -0.478, 0.068, 0.51, 0.092, brass)
  }
  at(-20.199, 1.085, -0.303, board, 0, 0.757)
  table(-17.96, 1.75, 4.96, 1.47)
  for (let s of [-1, 1])
    for (let i = -1; i <= 1; i++) {
      dining(-17.96 + i * 1.35, 1.75 + s * 1.13, s === 1 ? pi : 0, seats[2])
      cup(-17.96 + i * 1.35, 0.88, 1.75 + s * 0.465)
    }
  tube(-17.96, 0.98, 1.75, 0.212, 0.158, ivory, studio, 0.325)
  for (let j = 0; j < 7; j++)
    ball(
      -17.96 + 0.183 * Math.cos(j),
      1.099 + (j === 6 ? 0.145 : 0),
      1.75 + 0.183 * Math.sin(j),
      0.105,
      0.097,
      0.101,
      [honey, red, mint][j % 3],
    )
  plant(-13.78, 0, 3.524, 1.7)
  standing(-21.65, 3.53)
  room(9, -10, 22.5, -4.5, blue, navy)
  box(15.75, 2.137, -9.781, 4.22, 2.189, 0.127, navy, 0.06)
  print(15.75, 2.137, -9.702, 4.012, 1.98, [green, honey, mint, blue])
  box(15.75, 0.029, -7.25, 8.52, 0.045, 4.57, carpets[1])
  table(15.75, -7.25, 6.892, 1.711)
  for (let i = 0; i < 4; i++)
    for (let s of [-1, 1]) {
      const x = 13.22 + 1.66 * i
      dining(x, -7.25 + 1.28 * s, s === 1 ? pi : 0, seats[1], 0.049)
      if (i !== 1 || s === -1) cup(x + 0.32, 0.88, -7.25 + 0.51 * s, ivory)
    }
  journal(17.4, 0.88, -7.55)
  journal(13.13, 0.88, -6.93, green, -0.28)
  tube(15.75, 0.919, -7.25, 0.285, 0.078, navy)
  torus(15.75, 0.961, -7.25, 0.16, 0.012, led).rotation.x = pi / 2
  at(12.54, -0.386, -7.29, board, 0, 1.23)
  windowBay(20.206, -9.83, 3.3)
  plant(9.86, 0, -8.76, 2.16)
  standing(21.54, -8.74)
  room(9, -4, 22.5, 0, terra, walnut)
  at(15.16, 0, -1.847, () => station(2))
  at(12.97, 0, -1.847, shelf)
  at(13.86, 0, -1.847, board)
  print(15.69, 2.259, -3.82, 2.54, 1.41)
  cabinet(19.598, -3.44, 3.91, 1.568, 0.849, walnut)
  plant(20.84, 1.58, -3.44, 1)
  books(17.91, 1.58, -3.37, 7)
  standing(21.79, -2.46)
  plant(11.62, 0, -1.25, 1.51)
  room(-9.5, 3.5, 5.5, 10, cream, clay)
  print(-5.3, 2.12, 3.68, 3.023, 1.683)
  box(-5.26, 0.025, 7.229, 6.62, 0.043, 4.719, carpets[2])
  for (let s of [-1, 1]) box(-5.26, 0.049, 7.229 + 2.138 * s, 6.32, 0.006, 0.05, border, 0)
  sofa(-5.25, 5.453, seats[0])
  sofa(-7.811, 7.263, seats[0], pi / 2)
  table(-5.25, 7.25, 2.52, 1.324, 0.544)
  journal(-4.539, 0.55, 7.168, green)
  cup(-6.035, 0.55, 7.11)
  standing(-8.66, 4.51)
  plant(-2.506, 0, 4.598, 1.83)
  at(6.56, 0, 5.664, shelf)
  windowBay(0.79, 3.66, 3.16)
  table(0.66, 6.93, 4.124, 2.45, 0.85)
  box(0.66, 0.87, 6.93, 3.941, 0.091, 2.304, green)
  for (let s of [-1, 1]) {
    box(0.66, 0.933, 6.93 + 1.163 * s, 4.21, 0.151, 0.172, walnut)
    box(0.66 + 2.02 * s, 0.933, 6.93, 0.171, 0.151, 2.32, walnut)
    for (let i = -1; i <= 1; i++) tube(0.66 + i * 1.944, 1.011, 6.93 + 1.114 * s, 0.099, 0.009, dark)
  }
  for (let j = 0; j < 4; j++)
    for (let i = 0; i <= j; i++)
      ball(1.127 + 0.14 * j, 0.989, 6.93 + 0.157 * (i - j / 2), 0.074, 0.074, 0.074, palette[(i + j) % 7])
  ball(-0.367, 0.989, 6.91, 0.074, 0.074, 0.074, ivory)
  bar([-0.873, 1.046, 8.06], [2.013, 1.046, 8.06], 0.028, oak)
  room(9, 3.5, 15.5, 10, sage, green, true)
  cabinet(11.316, 4.307, 3.869, 0.945, 1.166, mint)
  for (let x of [10.394, 12.232]) {
    box(x, 1.97, 3.66, 1.406, 1.691, 0.089, brass, 0.044)
    box(x, 1.97, 3.72, 1.311, 1.59, 0.05, blue)
    for (let i of [0, 0.16]) box(x - 0.19 + i, 2.199, 3.75, 0.06, 0.97, 0.019, sage).rotation.z = -0.514
    tube(x, 1.003, 4.421, 0.346, 0.119, ivory, studio, 0.454)
    tube(x, 1.067, 4.421, 0.381, 0.015, stone)
    const flow = stream(x, 1.348, 4.224, 0.282, blue)
    let on = false
    const faucet = at(x, 0, 3.973, () => {
      bar([0, 0.94, 0], [0, 1.35, 0], 0.036, brass)
      bar([0, 1.348, 0], [0, 1.348, 0.251], 0.034, brass)
      tube(0, 1.258, 0.249, 0.043, 0.147, brass)
      ball(0.087, 1.193, 0, 0.082, 0.036, 0.036, brass)
    })
    action(faucet, labels.water, () => {
      on = !on
      flow(on ? 1 : 0)
    })
    tube(x + 0.63, 1.08, 4.098, 0.088, 0.238, mint)
    tube(x + 0.63, 1.241, 4.098, 0.027, 0.087, brass)
    box(x + 0.572, 1.284, 4.098, 0.147, 0.027, 0.042, brass)
  }
  box(14.339, 1.189, 8.275, 2.142, 2.382, 0.102, green)
  for (let z of [5.067, 7.204]) {
    box(14.339, 1.189, z - 1.071, 2.142, 2.382, 0.102, green)
    box(13.264, 1.172, z, 0.101, 2.18, 2.016, mint)
    ball(13.179, 1.104, z + 0.614, 0.064, 0.071, 0.061, brass)
    box(14.894, 0.563, z, 0.328, 1.108, 0.684, ivory, 0.07)
    ball(14.408, 0.399, z, 0.57, 0.238, 0.369, ivory)
  }
  plant(9.841, 0, 8.97, 1.511)
  standing(9.46, 6.793)
  room(16, 3.5, 22.5, 10, blue, navy, true)
  for (let i = 0; i < 4; i++) {
    let x = 16.95 + 1.37 * i
    box(x, 1.419, 4.311, 1.256, 2.822, 1.197, navy, 0.055)
    for (let j = 0; j < 11; j++) {
      box(x, 0.242 + 0.225 * j, 4.913, 1.16, 0.193, 0.111, dark)
      for (let k = 0; k < 8; k++) box(x - 0.472 + 0.078 * k, 0.242 + 0.225 * j, 4.981, 0.035, 0.109, 0.024, navy, 0)
      for (let k = 0; k < 3; k++)
        ball(x + 0.269 + k * 0.094, 0.24 + 0.225 * j, 4.974, 0.021, 0.022, 0.022, (k + j + i) % 3 ? led : honey)
    }
    for (let a = 0; a < 3; a++)
      for (let k = 0; k < 8; k++) {
        let t = (pi * k) / 8
        bar(
          [x + 0.224 * Math.cos(t), 2.712 + 0.41 * Math.sin(t), 4.134 + a * 0.139],
          [x + 0.224 * Math.cos(t + pi / 8), 2.712 + 0.41 * Math.sin(t + pi / 8), 4.134 + a * 0.139],
          0.019,
          [red, honey, mint][a],
        )
      }
  }
  at(18.496, 0, 8.098, () => station(1), 0, 0.821)
  standing(20.85, 9.193)
  plant(16.617, 0, 6.22, 1.216)

  const world = createWorld(T, { landscaped: true }),
    garden = createGardenLife(T),
    air = createAtmosphere(T),
    details = createOfficeDetails(T)
  world.update(0, 0)
  scene.add(world.group, garden.group, details.group, air.water, ...air.ripples)
  const wings = createSpecialRooms(T, active, { wall: cream, wood: oak, path })
  model.add(wings.group)
  function drawers(x, z, w, d, h, finish) {
    const base = 0.096,
      cap = 0.066,
      pitch = (h - base - cap) / 3
    at(x, 0.1, z, () => {
      ao(0, 0.002, 0, 1.61 * w, 1.65 * d, 0.79)
      box(0, base / 2, 0, w - 0.08, base, d - 0.075, walnut, 0.009)
      box(0, base + 1.5 * pitch, -0.025, w, 3 * pitch, d - 0.05, finish, 0.016)
      box(0, h - cap / 2, 0, w + 0.022, cap, d + 0.024, oak, 0.016)
      box(0, base + 1.5 * pitch, d / 2 - 0.049, w - 0.045, 3 * pitch - 0.009, 0.008, dark, 0)
      for (let i = 0; i < 3; i++) {
        const y = base + (i + 0.5) * pitch
        box(0, y, d / 2 - 0.022, w - 0.05, pitch - 0.017, 0.047, finish, 0.011)
        for (const side of [-1, 1]) bar([side * 0.107, y, d / 2], [side * 0.107, y, d / 2 + 0.055], 0.013, brass)
        box(0, y, d / 2 + 0.054, 0.286, 0.033, 0.031, brass, 0.012)
      }
    })
  }
  for (const x of [-16, 0, 16]) {
    if (!active.includes(wingIds[x / 16 + 1])) continue
    drawers(x - 4.213, -18.48, 0.864, 0.774, 0.923, oak)
    plant(x - 5.371, 0.1, -17.916, 1.317)
    plant(x + 5.293, 0.1, -17.784, 1.362)
    if (x === -16) standing(x + 4.177, -18.298, 0.1)
    else standing(x + 3.102, -18.405, 0.1)
  }
  if (active.includes("workshop")) {
    drawers(20.847, -19.381, 1.12, 1, 1.253, blue)
  }
  if (active.includes("archive")) {
    for (let i = -3; i <= 3; i++) at(-16 + i * 1.536 + 2.58, 0.1, -23.211, shelf)
    for (let s of [-1, 1]) {
      const x = -16 + 2.187 * s
      table(x, -20.603, 3.54, 1.38, 1.012)
      dining(x, -19.369, pi, seats[0], 0.143)
      at(x, 0.082, -19.843, taskLamp)
      journal(x, -0.001 + 1.02, -20.37, red)
      books(x + 0.434, 1.02, -20.823, 6)
      plant(x + 1.358, 1.03, -20.915, 0.617)
    }
  }
  if (active.includes("observatory")) {
    for (let x of [-3.6, 0, 3.6]) {
      cup(x + 0.77, 0.849, -23.134)
      journal(x + 0.55, 0.87, -22.659, navy)
    }
    at(-3.321, 0.552, -23.357, board)
  }
  if (active.includes("workshop")) {
    at(19.142, 0.693, -23.057, board)
    for (let x of [13.4, 18.6]) at(x + 0.424, 0.185, -20.48, taskLamp, 0, 0.699)
  }
  for (let [x, z, w, d] of [
    [-11.25, -1.15, 2.52, 25.9],
    [7.25, -1, 2.52, 26],
    [-0.5, 1.75, 45, 2.47],
    [-0.5, 11.44, 45, 2.27],
    [-7.61, 16.56, 20.86, 1.98],
    [-11.25, 14.93, 2.5, 6.52],
    [7.25, 16.35, 2.35, 9.23],
    [4.119, 16.55, 5, 1.869],
  ]) {
    box(x, -0.058, z, w, 0.098, d, path, 0)
  }
  for (let x of [-11.25, 7.25]) for (let i = 0; i < 20; i++) box(x, -0.005, -10.42 + i * 1.095, 2.32, 0.014, 0.026, stone, 0)
  for (let x of [-20, -15, -7, 0, 12, 19]) {
    plant(x, -0.055, -11.43, 2.17)
    plant(x + 1, -0.055, -11.68, 1.353)
  }
  for (let x of [-14.14, -4.41]) {
    at(x, -0.053, 14.31, () => {
      for (let i = 0; i < 4; i++) {
        box(0, 0.532, -0.321 + 0.204 * i, 3.71, 0.075, 0.174, oak)
        box(0, 0.76 + 0.18 * i, -0.467, 3.711, 0.152, 0.073, oak)
      }
      for (let s of [-1, 1]) {
        box(1.47 * s, 0.243, 0, 0.138, 0.54, 0.79, green)
        box(1.47 * s, 0.682, -0.54, 0.106, 1.335, 0.109, green)
      }
      ao(0, -0.024, 0, 5.47, 2, 0.75)
    })
  }
  box(15, -0.095, 17.5, 15, 0.141, 9, walnut)
  for (let j = 0; j < 32; j++) box(15, -0.016, 13.14 + j * 0.281, 14.98, 0.039, 0.266, floorMats[j % 5], 0)
  box(19.45, 1.43, 13.29, 5.86, 2.86, 0.194, green)
  sign(19.45, 2.214, 13.453, labels.cafe, 3.65, 0.659, "#933D28")
  for (let s of [-1, 1]) box(19.45 + s * 2.846, 1.388, 14.39, 0.14, 2.79, 2.23, walnut)
  for (let i = 0; i < 17; i++) {
    let x = 16.48 + i * 0.371
    box(x, 2.9, 14.689, 0.379, 0.114, 3.511, i % 2 ? ivory : red).rotation.x = 0.128
    box(x, 2.569, 16.418, 0.374, 0.301, 0.099, i % 2 ? ivory : red, 0.047)
  }
  cabinet(19.45, 15.478, 5.711, 1.063, 1.046, green)
  espresso(20.37, 1.079, 15.36)
  plant(21.725, 1.08, 15.466, 0.76)
  for (let j = 0; j < 3; j++) {
    cup(19.013 + 0.282 * j, 1.079, 15.671)
    torus(16.97 + 0.299 * j, 1.135, 15.734, 0.112, 0.048, honey).rotation.x = pi / 2
  }
  at(19.099, 0.15, 16.129, taskLamp)
  at(13.45, 0, 15.14, board)
  for (let x of [11.77, 13.12]) box(x, 0.989, 13.125, 0.074, 2.02, 0.108, walnut)
  for (const [x, z, m] of [
    [10.14, 15.94, green],
    [14.169, 18.494, red],
    [19.433, 19.609, honey],
    [9.787, 20.248, green],
  ]) {
    tube(x, 0.859, z, 0.971, 0.099, oak)
    tube(x, 1.342, z, 0.052, 2.713, walnut)
    tube(x, 0.09, z, 0.39, 0.166, navy)
    const u = createUmbrella(T, { x, z, shade: m, metal: brass, alwaysOpen: umbrellas.length === 0 })
    umbrellas.push(u)
    scene.add(u.group)
    for (let s of [-1, 1]) {
      dining(x + s * 1.362, z, (-pi / 2) * s, seats[2])
      cup(x + s * 0.581, 0.911, z + 0.122)
    }
  }
  for (let x of [8.102, 15.439, 22.083]) {
    plant(x, 0.017, 13.65, 1.45)
    standing(x, 21.451)
  }
  const bulbs = flat(0xffde95)
  for (let i = 0; i <= 24; i++) {
    const h = 3.713 - 0.805 * Math.sin((pi * i) / 24)
    const x = 8 + i * 0.601
    if (!i || i === 24) tube(x, h / 2, 17.06, 0.061, h, walnut)
    if (i) bar([x - 0.601, 3.713 - 0.805 * Math.sin((pi * (i - 1)) / 24), 17.06], [x, h, 17.06], 0.014, navy)
    ball(x, h - 0.087, 17.06, 0.075, 0.106, 0.075, bulbs)
  }
  if (active.includes("archive")) {
    // Reading room inlay and movable library steps.
    for (let s of [-1, 1]) {
      for (let dz of [2.021, 2.139]) box(-16, 0.138, -20 + s * dz, 7.21, 0.009, 0.038, border, 0)
      box(-16 + s * 3.539, 0.139, -20, 0.037, 0.009, 4.217, border, 0)
    }
    for (let z of [-19.308, -19.129]) bar([-21.782, 0.149, z], [-20.331, 1.462, z], 0.05, walnut)
    for (let i = 0; i < 5; i++) box(-21.75 + i * 0.3, 0.19 + i * 0.27, -19.218, 0.29, 0.085, 0.746, oak)
    const orbitMetal = mat(0xe4b668, { metalness: 0.4, roughness: 0.36 })
    torus(-11.2, 1.05, -21, 0.477, 0.026, orbitMetal).rotation.y = 0.34
    tube(-11.2, 0.15, -21, 0.266, 0.12, walnut)
  }
  if (active.includes("observatory")) {
    // Brass telescope, eyepiece, tripod and planetary model.
    for (let i = 0; i < 3; i++) {
      const a = (i * 2 * pi) / 3
      bar([-3.8, 1.26, -19.4], [-3.8 + 0.695 * Math.cos(a), 0.106, -19.4 + 0.695 * Math.sin(a)], 0.047, walnut)
    }
    const scope = at(-3.8, 1.267, -19.4, () => {
      const arm = group(0, 0, 0)
      arm.rotation.z = -0.42
      arm.rotation.x = 0.963
      tube(0, 0.348, 0, 0.187, 1.726, navy, arm, 0.285)
      for (let y of [-0.49, -0.26, 0.04, 1.064, 1.221]) tube(0, y, 0, 0.246 + y * 0.056, 0.071, brass, arm)
      tube(0, 1.263, 0, 0.253, 0.023, blue, arm)
      tube(0, 1.287, 0, 0.184, 0.023, navy, arm)
      tube(0, -0.712, 0, 0.084, 0.331, walnut, arm)
      tube(0, -0.89, 0, 0.101, 0.08, brass, arm)
    })
    action(scope, labels.sky, () => {
      toggleSky()
    })
    tube(2.4, 0.61, -19.9, 0.199, 0.952, walnut)
    tube(2.4, 0.151, -19.9, 0.558, 0.107, brass)
    tube(2.4, 1.38, -19.9, 0.056, 0.617, brass)
    ball(2.4, 1.707, -19.9, 0.235, 0.235, 0.235, bulbs)
    for (let j = 0; j < 4; j++) {
      const r = 0.378 + j * 0.218,
        a = j * 2.39
      torus(2.4, 1.56, -19.9, r, 0.012, brass).rotation.x = pi / 2
      ball(
        2.4 + Math.cos(a) * r,
        1.56,
        -19.9 + Math.sin(a) * r,
        0.071 + j * 0.018,
        0.071 + j * 0.018,
        0.071 + j * 0.018,
        [blue, red, green, honey][j],
      )
    }
    for (const x of [-3.6, 0, 3.6]) {
      dining(x, -21.818, pi, seats[1], 0.109)
      box(x, 1.246, -23.104, 1.269, 0.644, 0.023, display)
      box(x, 0.871, -22.614, 0.776, 0.045, 0.243, navy)
      for (let i = 0; i < 8; i++) box(x - 0.307 + 0.09 * i, 0.899, -22.62, 0.067, 0.017, 0.19, mint, 0)
    }
  }
  if (active.includes("workshop")) {
    for (let x of [13.4, 18.6]) {
      dining(x, -19.932, pi, seats[2], 0.109)
      for (let i = 0; i < 3; i++) {
        const xx = x - 0.972 + i * 0.157
        tube(xx, 0.976, -21.392, 0.069, 0.235, [red, navy, mint][i])
        for (let y of [0.868, 1.089]) tube(xx, y, -21.392, 0.074, 0.02, walnut)
      }
      for (let i = 0; i < 3; i++) box(x + 1.013, 0.301 + i * 0.209, -21, 0.264, 0.198, 0.942, green, 0.029)
    }
    for (let i = 0; i < 13; i++) {
      const x = 11.8 + 0.7 * i
      tube(x, 1.233, -25.118, 0.073, 0.278, palette[i % 7])
      if (i % 2) box(x, 1.827, -25.114, 0.35, 0.122, 0.103, navy)
      else torus(x, 1.823, -25.069, 0.101, 0.031, brass)
    }
    for (let i = 0; i < 5; i++) {
      const x = 13.156 + i * 0.672
      torus(x, 2.523, -25.107, 0.203, 0.045, palette[i])
      ball(x, 2.714, -25.047, 0.048, 0.048, 0.03, brass)
    }
    for (let i = 0; i < 3; i++) {
      tube(11.286 + i * 0.217, 1.975, -23.734, 0.157, 0.186, [red, mint, honey][i]).rotation.z = pi / 2
    }
    const nozzle = group(11.5, 1.48, -23.7)
    box(0, 0, 0, 0.174, 0.26, 0.17, red, 0.02, nozzle)
    tube(0, -0.17, 0, 0.019, 0.082, brass, nozzle, 0.066)
    const part = group(11.5, 1.03, -23.7)
    tube(0, 0.14, 0, 0.163, 0.28, blue, part, 0.123)
    let buildAt = -10000
    const printAction = {
      title: labels.printer,
      run() {
        buildAt = performance.now()
      },
    }
    model.updateMatrixWorld(true)
    model.traverse((o) => {
      if (!o.isMesh) return
      const v = o.getWorldPosition(new V())
      if (Math.abs(v.x - 11.5) < 0.97 && Math.abs(v.z + 23.7) < 0.61 && v.y > 0.79) custom.set(o, printAction)
    })
    effects.push((now) => {
      const t = (now - buildAt) / 4800
      if (t > 1.3) return
      const f = motionPreference.matches ? (t < 1 ? 0.5 : 1) : Math.min(1, t)
      nozzle.position.x = 11.5 + Math.sin(24 * pi * f) * 0.108
      nozzle.position.y = 1.255 + 0.282 * f
      part.scale.y = Math.max(0.001, f)
      sync(nozzle)
      sync(part)
    })
  }
  let feedUntil = 0
  const feedAt = new V(-4.76, 0.17, 21)

  const feed = (until) => (feedUntil = until),
    currentGroup = () => studio
  seed = 73317
  const park = (studio = group(0, 0, 0))
  plantPark({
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
  })
  studio = model
  return {
    lamps,
    switches,
    umbrellas,
    model,
    chairs,
    foliage,
    readingMeshes,
    custom,
    effects,
    world,
    garden,
    air,
    details,
    feedAt,
    feeding: (now) => now < feedUntil,
    ball,
    mesh,
    group,
    mat,
    flat,
    fabric,
    rand,
  }
}
