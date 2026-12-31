import { createMascot, mascotChoice, animateMascot } from "coworker_office/mascots"
const HUBS = { west: [-2, 1.75], east: [7.25, 1.75] }
const SEATS = [
  {
    at: [-7, -7],
    out: [
      [-4.75, -7],
      [-4.75, -0.6],
      [-2, -0.6],
    ],
    hub: "west",
  },
  {
    at: [-2.5, -5],
    out: [
      [-4.75, -5],
      [-4.75, -0.6],
      [-2, -0.6],
    ],
    hub: "west",
  },
  {
    at: [2, -7],
    out: [
      [-0.25, -7],
      [-0.25, -0.6],
      [-2, -0.6],
    ],
    hub: "west",
  },
  {
    at: [-7, -2],
    out: [
      [-7, -0.6],
      [-2, -0.6],
    ],
    hub: "west",
  },
  {
    at: [-2.5, -2],
    out: [
      [-2.5, -0.6],
      [-2, -0.6],
    ],
    hub: "west",
  },
  {
    at: [2, -2],
    out: [
      [2, -0.6],
      [-2, -0.6],
    ],
    hub: "west",
  },
  { at: [15.5, -1.75], out: [[7.25, -1.75]], hub: "east" },
  {
    at: [19.5, 7.5],
    out: [
      [19.25, 4.4],
      [19.25, 1.75],
    ],
    hub: "east",
  },
  ...[12, 13.4, 14.8, 16.2, 17.6, 19].map((x) => ({
    at: [x, -5],
    out: [
      [10.2, -5],
      [10.2, -7.25],
      [7.25, -7.25],
    ],
    hub: "east",
  })),
  ...[-8, -6.7, -5.4, -4.1, 0.2, 1.5, 2.8, 4.1].map((x) => ({ at: [x, 4.6], out: [[-2, 4.6]], hub: "west" })),
]
const BREAKS = [
  {
    west: [
      [-11.25, 1.75],
      [-11.25, 17.5],
    ],
    east: [
      [7.25, 11.4],
      [-11.25, 11.4],
      [-11.25, 17.5],
    ],
    row: 17.5,
    spots: [-14, -4.5, -9, -6.5],
  },
  {
    west: [
      [7.25, 1.75],
      [7.25, 11.4],
      [12, 11.4],
      [12, 16.4],
    ],
    east: [
      [7.25, 11.4],
      [12, 11.4],
      [12, 16.4],
    ],
    row: 16.4,
    spots: [17, 15.5, 18.5, 14],
  },
]
const SPEED = 2.4,
  REST_HOME = 10,
  REST_AWAY = 9
export function populate(T, campus, scene, puckies, faces, signal) {
  const { chairs, fabric, ball, mat, flat, rand, mesh } = campus,
    V = T.Vector3
  // All plush figures share the same fiber geometry but keep separate joint transforms.
  function createPlush() {
    const character = new T.Group()
    const plush = fabric(0x6bbaff)
    plush.sheenColor.set(0xabcfff)
    plush.bumpScale = 0.0012
    plush.map = null
    const cloud = new T.SphereGeometry(1, 72, 48),
      p = cloud.attributes.position
    const lobes = [
      [0, -0.086, 0, 0.478, 0.478, 0.386],
      [0, 0.265, 0, 0.339, 0.349, 0.32],
      [-0.356, 0.022, 0, 0.267, 0.29, 0.281],
      [0.356, 0.022, 0, 0.267, 0.29, 0.281],
    ]
    function field(x, y, z) {
      let d = 99
      for (const [a, b, c, u, v, w] of lobes) {
        const q = (Math.hypot((x - a) / u, (y - b) / v, (z - c) / w) - 1) * 0.35
        const k = Math.max(0.098 - Math.abs(q - d), 0)
        d = Math.min(q, d) - (k * k) / 0.392
      }
      return d
    }
    for (let i = 0; i < p.count; i++) {
      let v = new V().fromBufferAttribute(p, i),
        lo = 0,
        hi = 1
      for (let j = 0; j < 14; j++) {
        let m = (lo + hi) / 2
        if (field(v.x * m, v.y * m, v.z * m) > 0) hi = m
        else lo = m
      }
      p.setXYZ(i, v.x * lo, v.y * lo, v.z * lo)
    }
    cloud.computeVertexNormals()
    const body = mesh(cloud, plush, 0, 0.567, 0, character)
    const fiber = [],
      arms = [],
      feet = [],
      eyes = []
    for (let j = 0; j < 18000; j++) {
      const i = Math.floor(rand() * p.count),
        v = new V().fromBufferAttribute(p, i),
        n = new V().fromBufferAttribute(cloud.attributes.normal, i)
      v.addScaledVector(new V(rand() - 0.5, rand() - 0.5, rand() - 0.5), 0.016)
      fiber.push(...v.toArray(), ...v.addScaledVector(n, 0.005 + rand() * 0.013).toArray())
    }
    const fg = new T.BufferGeometry()
    fg.setAttribute("position", new T.Float32BufferAttribute(fiber, 3))
    body.add(
      new T.LineSegments(fg, new T.LineBasicMaterial({ color: 0xb5e7ff, transparent: true, opacity: 0.17, depthWrite: false })),
    )
    const eyeMat = mat(0x2d1a26, { roughness: 0.2 }),
      shine = flat(0xffffff),
      yellow = fabric(0xffc443)
    for (let s of [-1, 1]) {
      const arm = ball(0.457 * s, 0.339, 0.216, 0.108, 0.136, 0.115, plush, character)
      const foot = ball(0.218 * s, 0.102, 0.299, 0.147, 0.106, 0.157, plush, character)
      const x = 0.186 * s
      const eye = ball(x, 0.614, 0.359, 0.067, 0.087, 0.051, eyeMat, character)
      arms.push(arm)
      feet.push(foot)
      eyes.push(eye)
      ball(x - 0.014, 0.647, 0.407, 0.016, 0.02, 0.009, shine, character)
      ball(x + 0.017, 0.596, 0.408, 0.007, 0.008, 0.006, shine, character)
      ball(0.105 * s, 0.348, 0.389, 0.104, 0.102, 0.056, yellow, character).rotation.z = -0.42 * s
    }
    ball(0, 0.344, 0.432, 0.054, 0.058, 0.045, yellow, character)
    const smile = new T.QuadraticBezierCurve3(new V(-0.055, 0.563, 0.39), new V(0, 0.487, 0.403), new V(0.055, 0.563, 0.39))
    mesh(new T.TubeGeometry(smile, 20, 0.014, 10, false), eyeMat, 0, 0, 0, character)
    for (let s of [-1, 1]) ball(0.055 * s, 0.563, 0.39, 0.014, 0.014, 0.014, eyeMat, character)

    return { group: character, arms, feet, eyes, body }
  }

  const figures = new Map()
  let free = 0,
    plushTemplate
  function identity(choice) {
    if (choice !== "01") return createMascot(T, choice)
    if (!plushTemplate) plushTemplate = createPlush()
    const group = plushTemplate.group.clone()
    const copy = (member) => group.children[plushTemplate.group.children.indexOf(member)]
    return {
      group,
      body: copy(plushTemplate.body),
      arms: plushTemplate.arms.map(copy),
      feet: plushTemplate.feet.map(copy),
      eyes: plushTemplate.eyes.map(copy),
    }
  }
  function register(figure, choice) {
    figure.choice = choice
    figure.mascot = identity(choice)
    figure.group.add(figure.mascot.group)
    figure.mascot.group.traverse((o) => {
      if (o.isMesh) faces.set(o, figure)
    })
  }
  function preference(key, assigned) {
    if (assigned) return mascotChoice(assigned)
    try {
      return mascotChoice(key && localStorage.getItem(key))
    } catch {
      return "01"
    }
  }
  function refresh(event) {
    for (const figure of figures.values()) {
      const key = event.detail?.key || event.key
      if (!figure.mascotKey || (key && key !== figure.mascotKey)) continue
      const choice = mascotChoice(event.detail?.value ?? preference(figure.mascotKey))
      if (figure.choice === choice) continue
      figure.mascot.group.traverse((o) => faces.delete(o))
      figure.group.remove(figure.mascot.group)
      if (figure.choice !== "01") disposeMascot(figure.mascot)
      register(figure, choice)
    }
  }
  window.addEventListener("coworker-mascot:change", refresh, { signal })
  window.addEventListener("storage", refresh, { signal })
  puckies.forEach((puck, index) => {
    const chair = chairs[index]
    const seat = { ...SEATS[index % SEATS.length] }
    if (chair) {
      const pos = chair.getWorldPosition(new V())
      seat.at = [pos.x, pos.z]
    } else if (index >= SEATS.length) {
      seat.at = [-20 + (index % 19) * 2.15, 11.4 + Math.floor((index - SEATS.length) / 19) * 0.9]
      seat.out = []
    }
    const group = new T.Group()
    group.position.set(seat.at[0], 0.05, seat.at[1])
    group.userData.id = puck.id
    const ring = new T.Mesh(new T.TorusGeometry(0.61, 0.029, 8, 40), flat(0x6366f1))
    ring.rotation.x = Math.PI / 2
    ring.position.y = 0.056
    ring.visible = false
    const cup = new T.Mesh(new T.CylinderGeometry(0.095, 0.076, 0.157, 16), mat(0xffedc9))
    cup.visible = false
    group.add(ring, cup)
    scene.add(group)
    const figure = {
      group,
      chair,
      ring,
      cup,
      seat,
      puck,
      mascotKey: puck.mascotKey,
      sitting: !!chair,
      working: puck.busy,
      elapsed: 0,
      phase: index * 1.3,
    }
    register(figure, preference(puck.mascotKey, puck.mascot))
    if (!puck.busy) figure.walk = route(seat, free++)
    figures.set(puck.id, figure)
  })
  function route(seat, turn) {
    const place = BREAKS[turn % BREAKS.length]
    const spot = place.spots[Math.floor(turn / BREAKS.length) % place.spots.length]
    const points = [seat.at, ...seat.out, HUBS[seat.hub], ...place[seat.hub], [spot, place.row]].filter(
      (point, i, all) => i === 0 || point[0] !== all[i - 1][0] || point[1] !== all[i - 1][1],
    )
    const bench = turn % BREAKS.length === 0 && spot === -14
    if (bench) points.push([-14.14, 14.31])
    const lengths = [0]
    for (let i = 1; i < points.length; i++)
      lengths.push(lengths[i - 1] + Math.hypot(points[i][0] - points[i - 1][0], points[i][1] - points[i - 1][1]))
    return {
      points,
      lengths,
      total: lengths[lengths.length - 1],
      delay: turn * 7,
      bench,
      destination: turn % BREAKS.length === 1 ? "cafe" : "park",
    }
  }
  function pointAlong(walk, distance) {
    for (let i = 1; i < walk.points.length; i++) {
      if (distance > walk.lengths[i]) continue
      const from = walk.points[i - 1],
        to = walk.points[i]
      const part = (distance - walk.lengths[i - 1]) / (walk.lengths[i] - walk.lengths[i - 1])
      return [from[0] + (to[0] - from[0]) * part, from[1] + (to[1] - from[1]) * part, to[0] - from[0], to[1] - from[1]]
    }
    const last = walk.points[walk.points.length - 1]
    return [last[0], last[1], 0, 0]
  }
  function step(figure, time, delta) {
    const walk = figure.walk,
      walkTime = walk.total / SPEED
    const clock = (figure.elapsed + walk.delay) % (REST_HOME + REST_AWAY + walkTime * 2)
    const away = clock - REST_HOME,
      back = away - walkTime - REST_AWAY
    const spot = pointAlong(walk, away < 0 ? 0 : back > 0 ? walk.total - back * SPEED : Math.min(away * SPEED, walk.total))
    figure.walking = away > 0 && (away < walkTime || back > 0)
    const segmentLength = Math.hypot(spot[2], spot[3])
    const distance = away < 0 ? 0 : back > 0 ? walk.total - back * SPEED : Math.min(away * SPEED, walk.total)
    const lane = figure.walking ? Math.min(0.46, distance * 0.4, (walk.total - distance) * 0.4) * (back > 0 ? -1 : 1) : 0
    if (segmentLength) {
      spot[0] += (spot[3] / segmentLength) * lane
      spot[1] -= (spot[2] / segmentLength) * lane
    }
    const candidate = new T.Vector3(spot[0], figure.group.position.y, spot[1])
    const blocked = [...figures.values()].some(
      (other) =>
        other !== figure &&
        other.group.position.distanceTo(candidate) < 0.85 &&
        other.group.position.distanceTo(candidate) < other.group.position.distanceTo(figure.group.position),
    )
    if (blocked && figure.walking) {
      figure.walking = false
      return
    }
    figure.elapsed += Math.min(delta, 0.1)
    figure.sitting = away <= 0 && !!figure.chair
    figure.onBench = !figure.walking && away > 0 && walk.bench
    figure.drinking = !figure.walking && away > 0 && walk.destination === "cafe"
    figure.group.position.x = spot[0]
    figure.group.position.z = spot[1]
    const sign = back > 0 ? -1 : 1
    const watchingPond = !figure.walking && spot[1] > 17 && spot[0] > -7
    const heading =
      figure.walking && (spot[2] || spot[3])
        ? Math.atan2(sign * spot[2], sign * spot[3])
        : figure.sitting
          ? Math.PI
          : watchingPond
            ? Math.atan2(-3.5 - spot[0], 21 - spot[1])
            : 0
    const turn = Math.atan2(Math.sin(heading - figure.group.rotation.y), Math.cos(heading - figure.group.rotation.y))
    figure.group.rotation.y += turn * Math.min(1, delta * 7)
  }

  function disposeMascot(mascot) {
    const geometries = new Set(),
      materials = new Set()
    mascot.group.traverse((node) => {
      if (node.geometry) geometries.add(node.geometry)
      if (node.material) materials.add(node.material)
    })
    geometries.forEach((geometry) => geometry.dispose())
    materials.forEach((material) => material.dispose())
  }

  function update(time, delta, reducedMotion, selected, following) {
    const positions = []
    for (const figure of figures.values()) {
      const { group, chair, mascot, phase } = figure
      if (figure.walk && !reducedMotion && (figure !== selected || following)) step(figure, time, delta)
      const walking = figure.walking && !reducedMotion && (figure !== selected || following)
      if (figure.sitting) {
        group.position.copy(new V(0, 0.694, 0.033).applyMatrix4(chair.matrixWorld))
        group.rotation.y = chair.rotation.y
        group.scale.setScalar(chair.getWorldScale(new V()).x)
      } else {
        group.scale.setScalar(1)
        group.position.y = figure.onBench ? 0.532 : walking ? 0.03 + Math.abs(Math.sin(time * 8 + phase)) * 0.095 : 0.024
      }
      figure.ring.visible = figure === selected
      figure.ring.position.y = figure.sitting ? -0.63 : 0.048
      figure.ring.scale.setScalar(reducedMotion ? 1 : 1 + 0.05 * Math.sin(time * 3))
      figure.cup.visible = !!figure.drinking
      figure.cup.position.set(0.34, 0.55 + (reducedMotion ? 0 : Math.max(0, Math.sin(time * 1.5 + phase)) * 0.23), 0.43)
      const sitting = figure.sitting || figure.onBench
      const greeting =
        !figure.working &&
        (time + phase) % 12 < 2 &&
        [...figures.values()].some(
          (other) => other !== figure && !other.working && other.group.position.distanceTo(group.position) < 2.4,
        )
      if (mascot.body) {
        mascot.body.scale.y = reducedMotion ? 1 : 1 + 0.009 * Math.sin(time * 2.7 + phase)
        mascot.feet.forEach((foot, i) => {
          foot.position.z = sitting ? 0.299 : 0.07
          foot.position.y = 0.102 + (walking ? 0.09 * Math.max(0, Math.sin(time * 8 + i * Math.PI)) : 0)
        })
        mascot.arms.forEach((arm, i) => {
          arm.rotation.z = (i ? 1 : -1) * 0.48 + (greeting && !reducedMotion && i ? 1.6 + 0.2 * Math.sin(time * 8) : 0)
          arm.position.z = figure.working ? 0.31 + (reducedMotion ? 0 : 0.036 * Math.sin(time * 5 + i)) : 0.216
        })
      } else
        animateMascot(mascot, {
          time,
          phase,
          walking,
          working: figure.working || figure.drinking,
          greeting,
          reducedMotion,
          sitting,
        })
      positions.push(group.position)
    }
    return positions
  }
  return { figures, update }
}
