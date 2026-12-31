import { Controller } from "@hotwired/stimulus"

// Session-scoped drafts stay in memory during Turbo navigation between conversations.
const drafts = new Map()
let owner

export default class extends Controller {
  static targets = ["text", "picker", "status", "list", "item", "results", "choice", "query", "dialog", "notice", "send", "edit", "destination", "info", "probe"]
  static values = {
    labels: Object, tickets: String, types: Object, owner: String, room: String,
    total: Number, count: Number, limit: Number
  }

  connect() {
    if (owner !== this.ownerValue) drafts.clear()
    owner = this.ownerValue
    this.draft = drafts.get(this.roomValue) || { text: this.textTarget.value, files: [], ticket: null }
    this.draft.view = this
    this.textTarget.value = this.draft.text
    if (this.draft.mention && this.destination) {
      this.destination.value = this.draft.mention
      this.destination.dispatchEvent(new Event("ui--select:refresh"))
    }
    this.renderDraft()
  }

  disconnect() {
    if (this.draft?.view === this) this.draft.view = null
    this.lookup?.abort()
    clearTimeout(this.debounce)
  }

  clear() {
    drafts.clear()
  }

  leaving(event) {
    const next = event.detail.newBody.querySelector("[data-coworker-uploads-owner-value]")
    if (next?.dataset.coworkerUploadsOwnerValue !== owner) this.clear()
  }

  remember() {
    if (this.draft.closed || this.draft.view !== this) return
    this.draft.text = this.textTarget.value
    if (this.hasProbeTarget) this.probeTarget.hidden = !this.canProbe
    if (this.destination && !this.draft.pending) {
      this.draft.mention = this.destination.value
      if (this.incompatible) this.statusTarget.textContent = this.labelsValue.incompatible
      else if (this.statusTarget.textContent === this.labelsValue.incompatible) this.statusTarget.textContent = ""
      this.infoTarget.hidden = this.destination.value === "inform" || this.requestText ||
        (!this.draft.text && !this.draft.files.length && !this.draft.ticket)
      this.sendTarget.disabled = this.incompatible || this.expired
    }
    const changed = this.destination && this.draft.mention !== this.destination.querySelector("option[selected]")?.value
    if (this.draft.text || this.draft.files.length || this.draft.ticket || this.draft.probe || changed) {
      drafts.set(this.roomValue, this.draft)
    } else {
      drafts.delete(this.roomValue)
    }
  }

  get destination() {
    return this.element.elements.mention_token
  }

  get canProbe() {
    return this.destination?.value && this.destination.value !== "inform" && !this.expired && !this.draft.pending &&
      !this.draft.closed && !this.draft.ticket && !this.draft.files.length && !this.textTarget.value
  }

  askStatus() {
    if (!this.canProbe || this.dialogTarget.open) return
    this.draft.probe = true
    this.textTarget.required = false
    this.element.requestSubmit()
  }

  get incompatible() {
    if (!this.destination || !this.draft.ticket || !this.requestText) return false
    return !this.draft.ticket.routing.includes(this.destination.value)
  }

  get requestText() {
    return !/^[\p{White_Space}\p{Cf}]*(?:[>«“"'‘]|~~~|```|$)/u.test(this.textTarget.value)
  }

  browse() {
    this.pickerTarget.click()
  }

  pick() {
    this.add([...this.pickerTarget.files])
    this.pickerTarget.value = ""
  }

  drag(event) {
    if (event.dataTransfer.types.includes("Files")) event.preventDefault()
  }

  drop(event) {
    event.preventDefault()
    this.add([...event.dataTransfer.files])
  }

  paste(event) {
    if (!event.clipboardData?.files.length) return
    event.preventDefault()
    this.add([...event.clipboardData.files])
  }

  type(file) {
    const extension = file.name.split(".").pop().toLowerCase()
    return Object.keys(this.typesValue).find((type) => this.typesValue[type].includes(extension))
  }

  add(files) {
    if (this.draft.pending || !files.length) return
    const next = this.draft.files.concat(files)
    const valid = files.every((file) => {
      const type = this.type(file)
      const limit = type?.startsWith("video/") ? this.totalValue : this.limitValue
      return type && file.size > 0 && file.size <= limit
    })
    if (!valid || next.length > this.countValue || next.reduce((sum, file) => sum + file.size, 0) > this.totalValue) {
      this.statusTarget.textContent = this.labelsValue.upload_invalid
      return
    }
    this.draft.files = next
    this.renderDraft()
  }

  renderDraft() {
    this.statusTarget.textContent = this.draft.sending ? this.labelsValue.uploading : this.draft.pending ? this.labelsValue.retry : ""
    this.sendTarget.disabled = !!this.draft.sending || !!this.draft.closed || this.expired
    this.listTarget.replaceChildren()
    const { ticket, files, pending } = this.draft
    if (ticket) this.addRow(ticket.label, () => { this.draft.ticket = null })
    files.forEach((file, index) => {
      const row = this.addRow(file.name, () => { this.draft.files.splice(index, 1) })
      if (this.type(file)?.startsWith("image/")) this.preview(file, row)
    })
    this.noticeTarget.hidden = files.length === 0
    this.textTarget.required = !ticket && files.length === 0 && !this.draft.probe
    this.textTarget.readOnly = !!pending
    this.editTargets.forEach((button) => { button.disabled = !!pending })
    if (this.hasDestinationTarget) this.destinationTarget.inert = !!pending
    this.remember()
  }

  addRow(label, remove) {
    const row = this.itemTarget.content.firstElementChild.cloneNode(true)
    row.querySelector("span").textContent = label
    const button = row.querySelector("button")
    button.setAttribute("aria-label", button.getAttribute("aria-label") + " · " + label)
    button.addEventListener("click", () => {
      if (this.draft.pending) return
      remove()
      this.renderDraft()
      this.textTarget.focus()
    })
    this.listTarget.append(row)
    return row
  }

  // Decode only recognized raster formats. No object URL, document viewer or HTML from a file.
  async preview(file, row) {
    const bytes = new Uint8Array(await file.slice(0, 12).arrayBuffer())
    const matches = (offset, ...signature) => signature.every((n, i) => bytes[offset + i] === n)
    const raster = matches(0, 137, 80, 78, 71, 13, 10, 26, 10) || matches(0, 255, 216, 255) ||
      matches(0, 71, 73, 70, 56) || (matches(0, 82, 73, 70, 70) && matches(8, 87, 69, 66, 80))
    if (!raster || !row.isConnected) return

    let image
    try {
      image = await createImageBitmap(new Blob([file], { type: this.type(file) }), { resizeWidth: 96 })
      if (!row.isConnected) return
      const canvas = document.createElement("canvas")
      canvas.width = canvas.height = 96
      canvas.setAttribute("aria-hidden", "true")
      canvas.className = "size-10 rounded-md"
      const ratio = Math.min(96 / image.width, 96 / image.height)
      const w = image.width * ratio
      const h = image.height * ratio
      canvas.getContext("2d").drawImage(image, (96 - w) / 2, (96 - h) / 2, w, h)
      row.prepend(canvas)
    } catch {
      // The server validates the original bytes independently of thumbnail support.
    } finally {
      image?.close()
    }
  }

  enter(event) {
    event.preventDefault()
    this.search()
  }

  search() {
    clearTimeout(this.debounce)
    this.lookup?.abort()
    this.resultsTarget.textContent = this.labelsValue.loading
    this.debounce = setTimeout(() => this.findTickets(), 200)
  }

  async findTickets() {
    const request = new AbortController()
    this.lookup = request
    const data = new FormData()
    data.set("query", this.queryTarget.value)
    data.set("channel", this.element.elements.channel.value)
    data.set("token", this.element.elements.token.value)
    try {
      const response = await this.post(this.ticketsValue, data, request.signal)
      if (!response.ok) throw new Error("Ticket list unavailable")
      const { tickets } = await response.json()
      if (request.signal.aborted || !this.element.isConnected) return
      this.resultsTarget.textContent = tickets.length ? "" : this.labelsValue.no_tickets
      tickets.forEach(({ code, title, token, routing }) => {
        const button = this.choiceTarget.content.firstElementChild.cloneNode(true)
        const label = code + " · " + title
        button.textContent = label
        button.addEventListener("click", () => {
          if (this.draft.pending) return
          this.draft.ticket = { token, label, routing }
          this.dialogTarget.close()
          this.renderDraft()
        })
        this.resultsTarget.append(button)
      })
    } catch {
      if (!request.signal.aborted) this.resultsTarget.textContent = this.labelsValue.expired_access
    }
  }

  post(url, body, signal) {
    const headers = { Accept: "application/json" }
    const csrf = document.querySelector("meta[name=csrf-token]")?.content
    if (csrf) headers["X-CSRF-Token"] = csrf
    return fetch(url, { method: "POST", headers, body, signal, mode: "same-origin", cache: "no-store",
                        redirect: "manual", referrerPolicy: "no-referrer" })
  }

  get expired() {
    const room = this.element.closest("[data-coworker-chat-expires-value]")
    return !room || Date.now() >= Number(room.dataset.coworkerChatExpiresValue)
  }

  async send(event) {
    if (event.defaultPrevented) return
    event.preventDefault()
    if (this.draft.sending || this.draft.closed || this.dialogTarget.open || this.expired || this.incompatible) return

    this.remember()
    const draft = this.draft
    const key = this.roomValue
    const body = new FormData(this.element)
    body.delete(this.pickerTarget.name)
    body.delete("query")
    draft.pending ||= body.get("token")
    body.set("token", draft.pending)
    if (draft.mention) body.set("mention_token", draft.mention)
    if (draft.probe) body.set("probe", "status_v1")
    body.set("input_count", draft.files.length.toString())
    if (draft.ticket) body.set("ticket_token", draft.ticket.token)
    draft.files.forEach((file) => body.append("input_files[]", file, file.name))
    draft.sending = true
    this.renderDraft()

    let outcome = "retry"
    try {
      const response = await this.post(this.element.action, body, AbortSignal.timeout(60000))
      if (response.status === 422) outcome = "upload_invalid"
      else if ([401, 403, 404].includes(response.status) || response.type === "opaqueredirect") outcome = "expired_access"
      else if (response.ok && (await response.json()).posted) outcome = "posted"
    } catch {
      // A broken connection says nothing about commit. Retain the immutable submission nonce.
    }

    // Turbo may have replaced this controller, the session, or the entire conversation meanwhile.
    if (drafts.get(key) !== draft) return
    draft.sending = false
    if (outcome === "upload_invalid") {
      draft.pending = null
      draft.probe = false
    }
    if (outcome === "posted" || outcome === "expired_access") {
      draft.closed = true
      drafts.delete(key)
    }
    const current = draft.view
    if (current?.element.isConnected && current.draft === draft) current.finish(outcome)
  }

  finish(outcome) {
    if (!this.draft.closed) {
      this.renderDraft()
      this.statusTarget.textContent = this.labelsValue[outcome]
      return
    }

    this.sendTarget.disabled = true
    if (outcome === "expired_access") {
      this.listTarget.replaceChildren()
      this.statusTarget.textContent = this.labelsValue.expired_access
      return
    }
    this.textTarget.value = ""
    this.listTarget.replaceChildren()
    this.draft.files = []
    this.draft.ticket = null
    this.draft.text = ""
    const url = new URL(this.element.action)
    url.searchParams.set("channel", this.element.elements.channel.value)
    if (window.Turbo) window.Turbo.visit(url.toString(), { action: "replace" })
    else window.location.replace(url)
  }
}
