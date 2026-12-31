import { Controller } from "@hotwired/stimulus"

// Fetch a newly authorized page instead of subscribing to the ordinary Chat broadcast.
export default class extends Controller {
  static targets = ["log", "directory", "offline", "expired", "write"]
  static values = { url: String, home: String, expires: Number }

  connect() {
    this.desktop = window.matchMedia("(min-width: 1024px)")
    this.layout = () => { this.directoryTarget.open = this.desktop.matches }
    this.layout()
    this.desktop.addEventListener("change", this.layout)
    this.logTarget.scrollTop = this.logTarget.scrollHeight
    this.guard()
    this.expiry = window.setTimeout(() => this.guard(), Math.max(0, this.expiresValue - Date.now()))
    this.timer = window.setInterval(() => this.refresh(), 15000)
  }

  disconnect() {
    this.desktop.removeEventListener("change", this.layout)
    window.clearTimeout(this.expiry)
    window.clearInterval(this.timer)
    this.pending?.abort()
  }

  guard(event) {
    if (Date.now() < this.expiresValue) return

    event?.preventDefault()
    this.expiredTarget.hidden = false
    this.writeTargets.forEach((button) => { button.disabled = true })
  }

  read(event) {
    event.preventDefault()
    this.pending?.abort()
    this.update(new FormData(event.currentTarget), true)
  }

  refresh() {
    this.guard()
    if (document.hidden || this.pending) return

    const { channel, query, before } = this.logTarget.querySelector("[data-chat-revision]").dataset
    this.update(new URLSearchParams({ channel, query, before, read: "1" }), false)
  }

  async update(body, interactive) {
    const request = new AbortController()
    this.pending = request
    body.set("refresh", "1")
    const csrf = document.querySelector("meta[name=csrf-token]")?.content
    const headers = { Accept: "text/html" }
    if (csrf) headers["X-CSRF-Token"] = csrf
    const timeout = window.setTimeout(() => request.abort(), 12000)
    try {
      const response = await fetch(this.urlValue, {
        method: "POST", headers, body, referrerPolicy: "no-referrer",
        signal: request.signal, cache: "no-store", mode: "same-origin", redirect: "manual",
      })
      if (!this.element.isConnected || request.signal.aborted) return
      if (response.status >= 500) throw new Error("Chat temporarily unavailable")
      if (!response.ok) return this.leave()

      const html = await response.text()
      if (!this.element.isConnected || request.signal.aborted) return
      const next = new DOMParser().parseFromString(html, "text/html").querySelector("[data-chat-revision]")
      const log = this.logTarget
      const current = log.querySelector("[data-chat-revision]")
      if (!next || next.dataset.chatRevision !== current?.dataset.chatRevision) return this.leave()

      this.offlineTarget.hidden = true
      if (next.isEqualNode(current) && !interactive) return

      const atEnd = log.scrollHeight - log.clientHeight - log.scrollTop < 48
      const restoreFocus = current.contains(document.activeElement)
      current.replaceWith(next)
      if (interactive || restoreFocus) log.focus({ preventScroll: true })
      if (interactive || atEnd) log.scrollTop = log.scrollHeight
    } catch {
      if (this.element.isConnected && this.pending === request) this.offlineTarget.hidden = false
    } finally {
      window.clearTimeout(timeout)
      if (this.pending === request) this.pending = null
    }
  }

  leave() {
    window.clearInterval(this.timer)
    document.body.replaceChildren()
    window.location.replace(this.homeValue)
  }
}
