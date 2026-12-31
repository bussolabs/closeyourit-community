import { Controller } from "@hotwired/stimulus"

// Coworkers office (CYRA-1283): loads the 3D scene only on this page and shows the card of the Puck
// picked in the scene.
export default class extends Controller {
  static targets = ["stage", "fallback", "hint", "panel", "follow", "discoveryStatus"]
  static values = { puckies: Array, library: Array, labels: Object, places: Object, rooms: Array, discoveries: Object }

  async connect() {
    const request = this.request = {}
    try {
      const { createOffice } = await import("coworker_office/scene")
      if (request !== this.request || !this.element.isConnected) return
      this.fallbackTarget.hidden = true
      this.office = createOffice({
        stage: this.stageTarget, puckies: this.puckiesValue, rooms: this.roomsValue,
        labels: this.labelsValue, library: this.libraryValue,
        onRead: id => window.open(`/member/knowledge/pages/${encodeURIComponent(id)}`, "_blank", "noopener,noreferrer"),
        onSelect: id => this.#select(id),
        onClear: () => this.#clear(),
        onDiscover: id => this.#discovered(id),
        onFollowChange: active => this.followTarget.setAttribute("aria-pressed", String(active))
      })
    } catch (error) {
      if (request !== this.request) return
      console.error(error)
      this.stageTarget.querySelector(".office-scene")?.remove()
      this.fallbackTarget.hidden = false
    }
  }

  disconnect() {
    this.request = null
    this.office?.dispose()
    this.office = null
  }

  #clear() {
    this.followTarget.disabled = true
    this.hintTarget.hidden = false
    this.discoveryStatusTarget.hidden = true
    this.panelTargets.forEach(panel => { panel.hidden = true })
  }

  clear() { this.office?.clear() }

  reset() {
    this.office?.reset()
  }

  follow() { this.office?.follow() }

  view(event) { this.office?.view(event.currentTarget.dataset.view) }

  atmosphere(event) {
    this.office?.atmosphere(event.currentTarget.value)
  }

  discover(event) { this.office?.discover(event.currentTarget.dataset.discovery) }

  #discovered(id) {
    this.discoveryStatusTarget.hidden = false
    this.discoveryStatusTarget.textContent = this.discoveriesValue[id] || ""
  }

  choose(event) {
    this.office?.select(event.currentTarget.dataset.puckId)
  }

  #select(id) {
    const key = String(id)
    this.followTarget.disabled = false
    this.hintTarget.hidden = true
    this.panelTargets.forEach((panel) => { panel.hidden = panel.dataset.puckId !== key })
  }
}
