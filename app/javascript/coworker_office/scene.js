import * as T from "three"
import { OrbitControls } from "three/examples/jsm/controls/OrbitControls.js"
import { buildCampus } from "coworker_office/campus"
import { officeControls } from "coworker_office/controls"
import { populate } from "coworker_office/figures"
import { daylightAt } from "coworker_office/daylight"
import { viewBounds } from "coworker_office/bounds"

export function createOffice({
  stage,
  puckies,
  rooms: active = [],
  library = [],
  labels,
  onSelect = () => {},
  onDiscover = () => {},
  onFollowChange = () => {},
  onChat,
  onRead,
  onClear = () => {},
}) {
  const existing = stage.querySelector(".office-scene")
  existing?.remove()
  const native = !!onChat
  const { root, $ } = officeControls(stage, labels, puckies, native, library, onRead)
  const lifetime = new AbortController()
  const { signal } = lifetime
  const pi = Math.PI
  const canvas = $("view"),
    renderer = new T.WebGLRenderer({ canvas, antialias: true }),
    camera = new T.OrthographicCamera(-3, 3, 2, -2, 0.1, 520),
    ctrl = new OrbitControls(camera, canvas),
    scene = new T.Scene(),
    V = T.Vector3
  renderer.shadowMap.enabled = true
  renderer.shadowMap.type = T.PCFSoftShadowMap
  renderer.shadowMap.autoUpdate = false
  renderer.toneMapping = T.ACESFilmicToneMapping
  renderer.setPixelRatio(Math.min(native ? 1.35 : 2, window.devicePixelRatio * 1.35))
  ctrl.maxPolarAngle = 1.38
  ctrl.minPolarAngle = 0.045
  ctrl.maxZoom = 3.4
  ctrl.screenSpacePanning = false
  ctrl.zoomToCursor = true

  const motionPreference = matchMedia("(prefers-reduced-motion: reduce)")
  const campus = buildCampus({
    T,
    library,
    sync,
    motionPreference,
    labels,
    scene,
    active,
    renderer,
    visit,
    isNight: () => night,
    toggleSky: () => atmosphere(night ? "day" : "night"),
  })
  const { model, world, garden, air, details, lamps, umbrellas, foliage, switches, readingMeshes, custom, effects } = campus
  const ambient = new T.HemisphereLight(0xfff5ec, 0xf2bc9e, 1.53),
    sun = new T.DirectionalLight(0xffdfae, 3.8),
    fill = new T.DirectionalLight(0xdce9ff, 1.26)
  fill.position.set(-4, 4, 4)
  model.updateMatrixWorld(true)
  const batches = new Map(),
    pickable = [],
    faces = new Map(),
    moving = new Set()
  model.traverse((o) => {
    if (!o.isMesh) return
    const v = o.getWorldPosition(new V())
    const zone = o.park
      ? 0
      : v.y < 0.012
        ? 0
        : v.z > 12 && v.x > 7
          ? 11
          : v.z > 3.32 && v.z < 10.36
            ? 7
            : v.x < -12 && v.z > -2.19 && v.z < 4.7
              ? 4
              : v.x > 8 && v.z > -4.16 && v.z < 0.3
                ? 6
                : v.x > -9.51 && v.x < 5.7 && v.z > -4.74 && v.z < 0.31
                  ? 20
                  : 0
    const sector = o.woodland
      ? Math.floor(v.x / 24) + ":" + Math.floor(v.z / 24)
      : o.park && o.material.vertexColors
        ? Math.floor(v.x / 15) + "," + Math.floor(v.z / 15)
        : ""
    const k = sector + "/" + zone + "/" + o.geometry.id + "-" + o.material.id
    o.zone = zone
    if (!batches.has(k)) batches.set(k, [])
    batches.get(k).push(o)
    if (!o.woodland && !o.material.transparent && !o.skipPick) pickable.push(o)
  })
  for (const nodes of batches.values()) {
    const first = nodes[0],
      batch = new T.InstancedMesh(first.geometry, first.material, nodes.length)
    if (first.woodland) {
      batch.woodyPicks = nodes.filter((o) => !o.skipPick)
      batch.fine = first.geometry
      batch.simple = first.geometry.simple
      batch.small = first.groundCover
    }
    batch.zone = first.zone
    batch.castShadow = batch.receiveShadow = !first.material.transparent && !first.material.isMeshBasicMaterial
    nodes.forEach((o, i) => {
      batch.setMatrixAt(i, o.matrixWorld)
      o.batch = batch
      o.idx = i
    })
    batch.computeBoundingSphere()
    batch.boundingSphere.radius += first.woodland ? 1.6 : 0.7
    scene.add(batch)
  }
  function sync(root) {
    root.updateWorldMatrix(true, true)
    root.traverse((o) => {
      if (o.batch) {
        o.batch.setMatrixAt(o.idx, o.matrixWorld)
        o.batch.instanceMatrix.needsUpdate = true
      }
    })
  }
  for (const lamp of lamps) lamp.pos = lamp.source.getWorldPosition(new V())
  for (const item of details.discoveries)
    item.group.traverse((o) => {
      if (o.isMesh) faces.set(o, item)
    })

  const people = populate(T, campus, scene, puckies, faces, signal)
  let selected = null,
    following = false,
    frame,
    second = -1
  scene.add(sun, sun.target, ambient, fill)
  sun.castShadow = true
  sun.shadow.mapSize.set(native ? 1024 : 2048, native ? 1024 : 2048)
  sun.shadow.normalBias = 0.007
  sun.shadow.bias = -0.00015
  const lights = Array.from({ length: 5 }, () => {
    const l = new T.PointLight(0xffbb60, 1, 3.8, 2)
    scene.add(l)
    return l
  })
  const bounce = new T.PointLight(0xffe6ca, 1.4, 4, 2),
    rim = new T.PointLight(0xffdfa6, 2.1, 5, 2)
  bounce.position.set(-5.08, 2.1, -5)
  rim.position.set(-5.12, 2.25, -9.35)
  scene.add(bounce, rim)
  // Presets store name, center (x,z), width, height, azimuth, elevation, pivot height and optional picking bounds.
  const rooms = [
    [labels.names[0], -6.49, -7.59, 4.09, 3.83, 0.396, 0.361, 1.296],
    [labels.names[1], 0, -2.61, 65.7, 51.7, 0.074, 0.827, 1.08],
    [labels.names[2], -2, -5, 17.74, 11.46, 0.133, 0.634, 1.24, -9.5, -10, 5.5, 0],
    [labels.names[3], -17.75, -7, 11.215, 7.011, 0.168, 0.582, 1.195, -22.5, -10, -13, -4],
    [labels.names[4], -17.75, 1, 11.818, 7.425, 0.178, 0.57, 1.19, -22.5, -2, -13, 4.5],
    [labels.names[5], 15.75, -7.25, 14.81, 7.165, -0.095, 0.61, 1.212, 9, -10, 22.5, -4.5],
    [labels.names[6], 15.75, -2, 14.4, 5.4, 0.109, 0.46, 1.2, 9, -4, 22.5, 0],
    [labels.names[7], -2, 6.75, 17.6, 8.11, 0.149, 0.589, 1.1, -9.5, 3.5, 5.5, 10],
    [labels.names[8], 12.22, 6.75, 8.87, 8.169, -0.194, 0.671, 1.19, 9, 3.5, 15.5, 10],
    [labels.names[9], 19.25, 6.75, 8.9, 8.29, 0.176, 0.612, 1.26, 16, 3.5, 22.5, 10],
    [labels.names[10], -9.49, 18.69, 28.91, 13.43, 0.123, 0.593, 1.05, -24, 12, 5, 26],
    [labels.names[11], 15, 17.585, 17.455, 9.887, -0.17, 0.54, 1.25, 7.5, 13, 22.5, 22],
    [labels.names[12], -16, -21, 14.882, 11.21, 0.178, 0.625, 1, -22.25, -25.5, -9.75, -16.5],
    [labels.names[13], 0, -21, 14.88, 11.21, -0.18, 0.625, 1, -6.25, -25.5, 6.25, -16.5],
    [labels.names[14], 16, -21, 14.88, 11.21, 0.18, 0.625, 1, 9.75, -25.5, 22.25, -16.5],
    [labels.names[15], -3.98, 21, 10.44, 6.52, 0.23, 0.626, 0.505, -8.94, 17.64, 0.6, 24.52],
    [labels.names[16], -17.76, 7.77, 11.38, 6.52, 0.252, 0.562, 0.504, -23, 4.52, -12.58, 11.18],
    [labels.names[17], -30.06, -4.36, 17.83, 10.69, 1.27, 0.758, 1.19, -36, -26, -22.67, 23],
    [labels.names[18], -1.6, -31.18, 21.32, 11.68, 0.112, 0.873, 1.15, -34, -37, 34, -25.66],
    [labels.names[19], 30.35, -3.76, 14.61, 9.12, -0.933, 0.511, 1.36, 22.64, -25.61, 36, 23],
    [labels.names[20], 14.646, 23.91, 17.1, 7.32, 0.15, 0.54, 0.833, 6.6, 22.1, 23.8, 28.67],
    [labels.names[21], -38.47, 6.27, 24, 12.58, -0.949, 0.455, 1.42, -60, -27, -36, 25],
  ]
  const closeups = [
    [-6.31, -7.01, 2.13, 2.24, 0.29, 0.166, 1.294],
    [-6.49, -7.59, 4.09, 3.83, 0.396, 0.361, 1.296],
    [-7.527, -9.41, 2.106, 1.93, 0.096, 0.358, 2.066],
    [-18.65, -6.7, 2.14, 1.823, 0.097, 0.264, 1.421],
    [-20.603, -1.28, 3.34, 2.868, 0.142, 0.239, 1.889],
    [14.3, -7, 3.356, 2.09, 0.137, 0.513, 1.074],
    [19.6, -3.65, 2.56, 1.876, -0.198, 0.417, 1.641],
    [3.5, 9.2, 1.886, 2.19, 0.205, 0.294, 0.762],
    [11.182, 4.309, 4.88, 3.37, 0.052, 0.435, 1.583],
    [21.54, 6.53, 2.267, 1.984, 0.248, 0.367, 0.536],
    [-16.8, 19.5, 2.264, 1.862, 0.571, 0.403, 0.266],
    [18.43, 15.55, 3.09, 2.13, -0.496, 0.224, 1.47],
    [-16, -24.78, 4.611, 3.772, 0.226, 0.389, 1.61],
    [-3.68, -19.18, 4.023, 3.557, -0.387, 0.478, 1.289],
    [11.58, -23.73, 3.13, 2.786, 0.32, 0.298, 1.27],
    [-4.6, 21.2, 5.21, 3.83, -0.162, 0.568, 0.349],
    [-17.96, 7.97, 4.06, 2.89, 0.088, 0.647, 0.291],
    [-30.7, -3.12, 5.37, 4.42, 0.619, 0.599, 0.926],
    [-1.76, -31.72, 3.481, 2.928, 0.172, 0.507, 1.837],
    [30.74, -3.78, 6.33, 4.47, -0.08, 0.529, 1.46],
    [13.71, 23.68, 5.126, 3.459, 0.234, 0.457, 0.568],
    [-36.86, 4.4, 9.74, 6.259, -1.573, 0.392, 1.16],
  ]
  let detail = false
  let index = 0,
    flight = null,
    night = false,
    lastTime = 0,
    changed = true,
    nearest,
    hovered = null,
    aspect = 1
  const select = $("where")

  const available = rooms
    .map((_, i) => i)
    .filter((i) => i < 12 || i > 14 || active.includes(["archive", "observatory", "workshop"][i - 12]))
  for (const i of available) select.add(rooms[i][0], i)
  function adjacent(offset) {
    visit(available[(available.indexOf(index) + offset + available.length) % available.length])
  }
  const span = () => 4 / camera.zoom
  const terrainBounds = new T.Box3().setFromObject(world.group)
  const terrainLimit = Math.min(-terrainBounds.min.x, terrainBounds.max.x, -terrainBounds.min.z, terrainBounds.max.z) - 4
  const orbitDistance = 256
  const eyeAxis = new V()
  const overviewHeight = () => Math.max(rooms[1][4], (aspect < 1 ? 75 : rooms[1][3]) / aspect)
  function constrainView() {
    eyeAxis.set(0, 0, 1).applyQuaternion(camera.quaternion)

    const { widthX, widthZ, extentX, extentZ, maxSpan } = viewBounds(
      eyeAxis,
      aspect,
      terrainLimit,
      terrainBounds,
      ctrl.target.y,
      overviewHeight(),
    )
    ctrl.minZoom = 4 / maxSpan
    camera.zoom = T.MathUtils.clamp(camera.zoom, ctrl.minZoom, ctrl.maxZoom)
    const roomX = Math.max(0, widthX - span() * extentX)
    const roomZ = Math.max(0, widthZ - span() * extentZ)
    ctrl.target.x = T.MathUtils.clamp(ctrl.target.x, -roomX, roomX)
    ctrl.target.z = T.MathUtils.clamp(ctrl.target.z, -roomZ, roomZ)
    camera.position.copy(ctrl.target).addScaledVector(eyeAxis, orbitDistance)
    camera.updateProjectionMatrix()
    camera.updateMatrixWorld()
    $("minus").disabled = camera.zoom <= ctrl.minZoom + 1e-8
    changed = true
  }
  function resize() {
    const w = canvas.clientWidth,
      h = canvas.clientHeight
    if (!w || !h) return
    aspect = w / h
    renderer.setSize(w, h, false)
    camera.left = -2 * aspect
    camera.right = 2 * aspect
    camera.updateProjectionMatrix()
    changed = true
  }
  function view(target, angle, elevation, size) {
    // A preset can change the tilt and the zoom in the same frame.
    ctrl.minZoom = 0
    camera.zoom = 4 / size
    camera.updateProjectionMatrix()
    ctrl.target.copy(target)
    camera.position.setFromSphericalCoords(orbitDistance, pi / 2 - elevation, angle).add(target)
    ctrl.update()
    constrainView()
  }

  function follow(value) {
    following = !!(value && selected)
    onFollowChange(following)
    $("follow")?.setAttribute("aria-pressed", String(following))
  }
  function clear() {
    follow(false)
    selected = null
    $("people").value = ""
    $("turn").hidden = true
    if (native) {
      $("chat").hidden = true
      $("follow").hidden = true
    }
    onClear()
  }
  function fly(end, ang, el, height, instant = false) {
    const from = ctrl.target.clone(),
      a = ctrl.getAzimuthalAngle(),
      diff = Math.atan2(Math.sin(ang - a), Math.cos(ang - a))
    highlight(null)
    if (instant || motionPreference.matches) {
      flight = null
      view(end, ang, el, height)
      return
    }
    flight = { from, end, height, h: span(), a, diff, el, e: pi / 2 - ctrl.getPolarAngle(), start: performance.now() }
  }
  function focusFigure(instant = false) {
    const target = selected.group.position.clone()
    target.y += 0.57
    fly(target, 0.35, 0.37, Math.max(3.55, 3.8 / aspect), instant)
  }
  function choose(id) {
    const figure = people.figures.get(id)
    if (!figure) return
    follow(false)
    selected = figure
    $("people").value = id
    $("turn").hidden = !figure.sitting
    if (native) {
      $("chat").hidden = false
      $("follow").hidden = false
    }
    focusFigure()
    onSelect(id)
  }
  function visit(i, instant = false, tight = false) {
    if (!available.includes(i)) return
    clear()
    index = i
    select.value = i
    detail = tight
    $("detail").hidden = i === 1
    $("detail").textContent = detail ? labels.back : labels.near
    $("detail").setAttribute("aria-label", $("detail").textContent)
    const [x, z, w, h, ang, el, y] = detail ? closeups[i] : rooms[i].slice(1)
    const end = new V(x, y, z),
      height = i === 1 ? overviewHeight() : Math.max(w / aspect, h)
    if (aspect < 0.91 && i === 1) end.z -= 1.4
    fly(end, ang, el, height, instant)
  }
  function contains(room, x, z) {
    return x > room[8] && z > room[9] && x < room[10] && z < room[11]
  }
  function cutaway() {
    const t = ctrl.target
    const focus = rooms.findIndex((r) => contains(r, t.x, t.z))
    const front = camera.position.z > t.z && span() < 18
    const hide = front ? { 2: 7, 3: 4, 5: 6, 6: 7, 8: 11, 9: 11 }[focus] || -1 : -1
    const nearDesk = front && focus === 2 && t.z < -5.6 && span() * Math.min(aspect, 1) < 6.6
    for (const o of scene.children) if (o.zone) o.visible = o.zone !== hide && !(nearDesk && o.zone === 20)
    for (const u of umbrellas) u.group.visible = hide !== 11 && !(focus === 11 && t.z < 16.2 && span() * Math.min(1, aspect) < 5)
    for (const d of details.discoveries)
      d.group.visible = !(
        (hide === 6 && d.id === "secret_book") ||
        (hide === 11 && d.id === "cookie_tin") ||
        (hide === 7 && ["tiny_arcade", "server_robot"].includes(d.id))
      )
  }
  const forestBatches = scene.children.filter((o) => o.fine)
  function lightScene() {
    const size = span()
    for (const batch of forestBatches) {
      batch.geometry = size > 34 && batch.simple ? batch.simple : batch.fine
      batch.castShadow = !batch.small || size < 24
    }
    cutaway()
    const t = ctrl.target,
      range = Math.min(48, Math.max(4, span() * Math.max(1, aspect) * 0.66))
    sun.position.copy(t).add(new V(3.55, 5, -4.7).multiplyScalar(8))
    sun.target.position.copy(t)
    sun.target.updateMatrixWorld()
    Object.assign(sun.shadow.camera, { left: -range, right: range, top: range, bottom: -range, near: 0.1, far: 132 })
    sun.shadow.camera.updateProjectionMatrix()
    sun.shadow.normalBias = Math.max(0.007, range * 0.0015)
    const close = [...lamps].sort((a, b) => a.pos.distanceToSquared(t) - b.pos.distanceToSquared(t))
    nearest = close[0]
    $("lamp").setAttribute("aria-pressed", String(nearest.on))

    $("lamp").title = nearest.on ? labels.lamp_off : labels.lamp_on
    for (let i = 0; i < lights.length; i++) {
      const l = close[i]
      lights[i].position.copy(l.pos)
      lights[i].intensity = l.on ? (night ? 4.7 : 1.55) : 0
    }
    renderer.shadowMap.needsUpdate = true
    changed = false
  }

  function atmosphere(mode) {
    $("light").value = mode
    theme()
  }
  function theme() {
    const mode = $("light").value
    const { daylight, warmth } = mode === "auto" ? daylightAt() : { daylight: mode === "day" ? 1 : 0, warmth: 0 }
    night = daylight < 0.45
    const blend = (a, b) => a + (b - a) * daylight
    ambient.color.set(0x9caaff).lerp(new T.Color(0xfff5ec), daylight)
    ambient.groundColor.set(0x83709c).lerp(new T.Color(0xf2bc9e), daylight)
    ambient.intensity = blend(0.745, 1.53)
    sun.color.set(0x9ebdff).lerp(new T.Color(0xffdfae), daylight).lerp(new T.Color(0xffa767), warmth)
    sun.intensity = blend(1.011, 3.8)
    fill.intensity = blend(0.53, 1.26)
    bounce.intensity = blend(0.25, 1.4)
    rim.intensity = blend(0.549, 2.1)
    scene.background = new T.Color(night ? 0x1d2645 : 0xfde5c3)
    for (const lamp of lamps) if (lamp.root.children.length > 9 && lamp.on) lamp.cone.opacity = night ? 0.95 : 0.32
    air.theme(night)
    changed = true
  }
  function toggle(lamp) {
    lamp.on = !lamp.on
    lamp.bulb.color.set(lamp.on ? 0xffe0a1 : 0x857a65)
    lamp.cone.opacity = lamp.on ? (lamp.root.children.length > 9 && night ? 0.95 : 0.43) : 0
    changed = true
  }

  function sway(time) {
    const elapsed = Math.min(0.06, Math.max(0, (time - lastTime) / 1000))
    lastTime = time
    const steps = Math.max(1, Math.ceil(elapsed * 120)),
      dt = elapsed / steps
    for (const stem of moving) {
      const { root, bend, velocity, frequency } = stem
      for (let i = 0; i < steps; i++) {
        velocity.addScaledVector(bend, -frequency * frequency * dt).multiplyScalar(Math.exp(-9 * dt))
        bend.addScaledVector(velocity, dt).clampLength(0, 0.35)
      }
      if (bend.lengthSq() < 0.000004 && velocity.lengthSq() < 0.0004) {
        root.quaternion.identity()
        bend.set(0, 0, 0)
        velocity.set(0, 0, 0)
        moving.delete(stem)
      } else root.rotation.set(bend.x, 0, bend.z)

      sync(root)
    }
  }
  const ray = new T.Raycaster(),
    ndc = new T.Vector2(),
    tip = $("tip"),
    tween = new Set()

  const secrets = labels.secrets
  function aim(e) {
    const r = canvas.getBoundingClientRect()
    ndc.set(((e.clientX - r.left) / r.width) * 2 - 1, 1 - ((e.clientY - r.top) / r.height) * 2)
    ray.setFromCamera(ndc, camera)
    const targets = pickable.filter((n) => n.batch.visible)
    for (const batch of forestBatches) {
      if (batch.woodyPicks.length && ray.ray.intersectsSphere(batch.boundingSphere)) targets.push(...batch.woodyPicks)
    }
    const hit = ray.intersectObjects(targets, false)[0]
    const ground = hit?.point || ray.ray.intersectPlane(new T.Plane(new V(0, 1, 0), 0.08), new V())
    if (!ground) return null
    const { x, z } = ground
    const extra = ray.intersectObjects(
      [...faces.keys()].filter((n) => faces.get(n)?.group?.visible !== false),
      false,
    )[0]
    if (extra && (!hit || extra.distance < hit.distance)) return faces.get(extra.object)
    if (span() * Math.min(aspect, 1) > (index === 1 ? 18 : 32)) {
      for (let i = rooms.length - 1; i > 1; i--) if (available.includes(i) && contains(rooms[i], x, z)) return i
    }
    if (!hit) return null
    const n = hit.object
    return custom.get(n) || readingMeshes.get(n) || switches.get(n) || foliage.get(n) || null
  }
  function highlight(item, e) {
    if (item !== hovered) {
      if (hovered?.kind) tween.add(hovered)
      if (item?.kind) tween.add(item)
      hovered = item
    }
    tip.hidden = !item || !!item.leaf
    canvas.style.cursor = item ? (item.leaf ? "default" : "pointer") : ""
    if (tip.hidden) return

    tip.textContent =
      typeof item === "number"
        ? rooms[item][0]
        : item.title ||
          item.puck?.name ||
          (item.kind
            ? item.entry
              ? item.entry.title + " ↗"
              : labels.no_pages
            : item.bulb
              ? item.on
                ? labels.lamp_off
                : labels.lamp_on
              : secrets[item.id])
    const rect = canvas.getBoundingClientRect()
    tip.style.left = Math.max(6, Math.min(rect.width - tip.offsetWidth - 9, e.clientX - rect.left + 13)) + "px"
    tip.style.top = Math.max(4, e.clientY - rect.top - tip.offsetHeight - 12) + "px"
  }
  function push(stem, e) {
    if (motionPreference.matches) return
    const dir = new V().setFromMatrixColumn(camera.matrixWorld, 0).multiplyScalar(e.movementX < 0 ? -1 : 1)
    for (const other of stem.plant) {
      const now = performance.now()
      if (now - other.lastHit < 107) continue
      const d = other.leaf.position.distanceTo(stem.leaf.position)
      const gain = other === stem ? 5.6 : Math.max(0, 1 - d / 0.71) * 4.19
      if (!gain) continue
      other.lastHit = now
      other.velocity.addScaledVector(new V(dir.z, 0, -dir.x), gain).clampLength(0, 6.8)
      moving.add(other)
    }
  }
  let down = null,
    pending,
    turn = null

  function flip() {
    if (!selected?.sitting) return
    const chair = selected.chair
    turn = { chair, start: performance.now(), from: chair.rotation.y, to: chair.rotation.y > 1.5 ? 0.27 : pi }
  }
  canvas.addEventListener("pointermove", (e) => {
    if (e.buttons || down) {
      pending = null
      highlight(null)
      return
    }
    if (e.pointerType !== "touch") pending = e
  })
  canvas.addEventListener("pointerdown", (e) => {
    pending = null
    flight = null
    down = e.isPrimary && e.button === 0 ? { x: e.clientX, y: e.clientY, item: aim(e) } : null
    if (down?.item?.leaf) push(down.item, e)
  })
  canvas.addEventListener("pointerup", (e) => {
    const d = down
    down = null
    if (!d || Math.hypot(d.x - e.clientX, d.y - e.clientY) > 6) return
    const item = d.item
    if (!item) {
      clear()
      highlight(null)
      return
    }
    if (typeof item === "number") visit(item)
    else if (item.puck) choose(item.puck.id)
    else if (item.entry) onRead(item.entry.id)
    else if (item.bulb) {
      toggle(item)
      highlight(item, e)
    } else if (item.run) item.run()
    else if (item.id) {
      details.activate(item.id)
      onDiscover(item.id)
      highlight(null)
    }

    if (e.pointerType === "touch") highlight(null)
  })
  for (const type of ["pointercancel", "pointerleave"])
    canvas.addEventListener(type, () => {
      down = null
      pending = null
      highlight(null)
    })
  ctrl.addEventListener("start", () => {
    flight = null
    follow(false)
    highlight(null)
  })
  ctrl.addEventListener("change", constrainView)
  $("detail").onclick = () => visit(index, false, !detail)

  $("turn").onclick = flip
  $("lamp").onclick = () => toggle(nearest)
  $("light").onchange = (value) => atmosphere(value)
  $("people").onchange = (value) => (value ? choose(value) : clear())
  $("next").onclick = () => adjacent(1)
  $("prev").onclick = () => adjacent(-1)
  select.onchange = (value) => visit(+value)
  if (native) {
    $("reset").onclick = () => visit(1)
    $("chat").onclick = () => onChat(selected.puck.id)
    $("follow").onclick = () => follow(!following)
  }
  function zoom(by) {
    flight = null
    camera.zoom *= by
    constrainView()
  }
  $("plus").onclick = () => zoom(1.37)
  $("minus").onclick = () => zoom(1 / 1.37)

  canvas.addEventListener("keydown", (e) => {
    if (e.key === "ArrowRight") adjacent(1)
    if (e.key === "ArrowLeft") adjacent(-1)
    if (e.key === "Escape") visit(1)
    if (e.key === "+") zoom(1.37)
    if (e.key === "-") zoom(1 / 1.37)
  })
  let previousFrame = 0
  function loop(now) {
    const quiet = motionPreference.matches
    if (!changed && !flight && !turn && !pending && !tween.size && !moving.size && now - previousFrame < (quiet ? 129 : 47)) {
      frame = requestAnimationFrame(loop)
      return
    }
    const dt = Math.min(0.1, (now - previousFrame) / 1000)
    previousFrame = now
    if (flight) {
      const { start, from, end, a, diff, e, el, h, height } = flight
      const t = quiet ? 1 : Math.min(1, (now - start) / 713),
        f = t * t * (3 - 2 * t)
      view(
        from.clone().lerp(end, f),
        a + diff * f,
        e + (el - e) * f,
        h + (height - h) * f + Math.sin(pi * f) * from.distanceTo(end) * 0.364,
      )
      if (t >= 1) flight = null
    }
    if (turn) {
      const t = quiet ? 1 : Math.min(1, (now - turn.start) / 736)

      const { chair } = turn
      chair.rotation.y = turn.from + (turn.to - turn.from) * t * t * (3 - 2 * t)
      sync(chair)
      changed = true
      if (t >= 1) turn = null
    }
    if (pending && !flight) {
      const item = aim(pending)
      highlight(item, pending)
      if (item?.leaf) push(item, pending)
      pending = null
    }
    if (moving.size) sway(now)
    else lastTime = now
    for (const item of tween) {
      const goal = hovered === item && !quiet ? 1 : 0
      item.amount += (goal - item.amount) * (1 - Math.exp(-dt * 17))
      if (Math.abs(goal - item.amount) < 0.006) {
        item.amount = goal
        tween.delete(item)
      }
      item.root.rotation.copy(item.rotation)
      item.root.position.copy(item.position)
      if (item.kind === "note") item.root.rotation.x -= 0.55 * item.amount
      else item.root.position.z += (item.kind === "book" ? 0.137 : 0.091) * item.amount
      sync(item.root)
    }
    const time = now / 1000

    if (second !== Math.floor(time)) {
      second = Math.floor(time)
      if ($("light").value === "auto") theme()
    }
    const positions = people.update(time, dt, quiet, selected, following)
    if (selected) $("turn").hidden = !selected.sitting
    if (following && !quiet && !flight) {
      const t = selected.group.position.clone()
      t.y += 0.57
      ctrl.target.copy(t)
      constrainView()
    }
    garden.update(time, quiet, campus.feeding(now) ? [campus.feedAt, ...positions] : positions)
    air.update(time, quiet)
    details.update(time, quiet)
    for (const umbrella of umbrellas) umbrella.update(positions, dt, quiet, time)
    for (const effect of effects) effect(now)
    if (changed) lightScene()
    renderer.render(scene, camera)
    frame = requestAnimationFrame(loop)
  }
  const observer = new ResizeObserver(() => {
    const portrait = aspect < 1
    resize()
    if (portrait !== (aspect < 1)) {
      if (selected) focusFigure(true)
      else visit(index, true, detail)
    } else constrainView()
  })
  resize()
  theme()
  visit(aspect < 1 ? 2 : 1, true)
  observer.observe(root)
  loop(performance.now())
  return {
    clear,
    reset: () => visit(1),
    follow: () => follow(!following),
    select: choose,
    view: (key) => visit({ office: 2, park: 10, cafe: 11, archive: 12, observatory: 13, workshop: 14 }[key] ?? 1),
    atmosphere,
    discover(id) {
      details.activate(id)
      onDiscover(id)
    },
    dispose() {
      for (const id of ["where", "people", "light"]) $(id).close()
      cancelAnimationFrame(frame)
      lifetime.abort()
      observer.disconnect()
      ctrl.dispose()
      renderer.setAnimationLoop(null)
      const resources = new Set()
      world.dispose()
      scene.remove(world.group)
      scene.traverse((node) => {
        if (node.isInstancedMesh) resources.add(node)
        if (node.geometry) resources.add(node.geometry)
        if (node.simple) resources.add(node.simple)
        if (node.fine) resources.add(node.fine)
        if (node.material) {
          resources.add(node.material)
          for (const value of Object.values(node.material)) if (value?.isTexture) resources.add(value)
        }
      })
      for (const resource of resources) resource.dispose()
      sun.shadow.dispose()
      air.dispose()
      renderer.dispose()
      root.remove()
    },
  }
}
