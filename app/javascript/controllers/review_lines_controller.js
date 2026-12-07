import { Controller } from "@hotwired/stimulus"

// CYRA-1135 — picks one line or a group of lines of a delivered file and opens the note box on them.
// Press on a line and drag over the others; Shift extends the last pick; Enter on a number picks it.
export default class extends Controller {
  static targets = ["line", "form", "start", "end", "range", "body"]
  static values = { one: String, many: String }

  start(event) {
    if (event.button !== 0) return
    event.preventDefault()
    const line = this.numberOf(event)
    this.anchor = event.shiftKey && this.anchor ? this.anchor : line
    this.dragging = true
    this.select(this.anchor, line)
  }

  extend(event) {
    if (!this.dragging) return
    this.select(this.anchor, this.numberOf(event))
  }

  finish() {
    if (!this.dragging) return
    this.dragging = false
    this.open()
  }

  pick(event) {
    event.preventDefault()
    const line = this.numberOf(event)
    this.anchor = event.shiftKey && this.anchor ? this.anchor : line
    this.select(this.anchor, line)
    this.open()
  }

  cancel() {
    this.formTarget.hidden = true
    this.anchor = null
    this.lineTargets.forEach((row) => delete row.dataset.selected)
  }

  numberOf(event) {
    return Number(event.currentTarget.closest("[data-line]").dataset.line)
  }

  select(from, to) {
    const low = Math.min(from, to)
    const high = Math.max(from, to)
    this.lineTargets.forEach((row) => {
      const line = Number(row.dataset.line)
      if (line >= low && line <= high) row.dataset.selected = "true"
      else delete row.dataset.selected
    })
    this.startTarget.value = low
    this.endTarget.value = high
    this.rangeTarget.textContent = low === high
      ? this.oneValue.replace("__FROM__", low)
      : this.manyValue.replace("__FROM__", low).replace("__TO__", high)
  }

  open() {
    this.formTarget.hidden = false
    this.formTarget.scrollIntoView({ block: "nearest" })
    this.bodyTarget.focus({ preventScroll: true })
  }
}
