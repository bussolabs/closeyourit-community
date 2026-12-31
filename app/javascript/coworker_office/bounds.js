// Project the view footprint onto both extremes of the terrain, including foreground hills.
export function viewBounds(eyeAxis, aspect, terrainLimit, terrainBounds, targetY, overview) {
  const horizontal = Math.hypot(eyeAxis.x, eyeAxis.z)
  const dx = Math.abs(eyeAxis.x) / horizontal,
    dz = Math.abs(eyeAxis.z) / horizontal
  const extentX = (aspect * dz + dx / eyeAxis.y) / 2
  const extentZ = (aspect * dx + dz / eyeAxis.y) / 2
  // The foreground ray meets a hill closer to the camera than it meets the valley floor.
  // Reserve the entire height range on both sides to keep the pivot stable on rotation.
  const rise = Math.max(terrainBounds.max.y - targetY, targetY - terrainBounds.min.y) + 0.5
  const widthX = terrainLimit - (rise * Math.abs(eyeAxis.x)) / eyeAxis.y
  const widthZ = terrainLimit - (rise * Math.abs(eyeAxis.z)) / eyeAxis.y
  const maxSpan = Math.min(overview * 1.14, widthX / extentX, widthZ / extentZ)

  return { widthX, widthZ, extentX, extentZ, maxSpan }
}
