// CYRA-1508 — the office's own menu, in place of the browser's <select>. It copies the look and the
// keys of the site's menu (controllers/ui/select_controller.js) without Stimulus, because the native app
// loads only the coworker_office modules. Every key pressed inside it stays inside it: arrows, Escape
// and the + and − zoom keys never reach the scene or the page shortcuts.
let count = 0

export function officeMenu(parent, id, label, labels) {
  const uid = `office-menu-${++count}`
  const el = document.createElement("div")
  el.className = "office-menu"
  el.dataset.officeMenu = id
  const trigger = document.createElement("button")
  trigger.type = "button"
  trigger.className = "office-menu-trigger"
  trigger.setAttribute("aria-haspopup", "listbox")
  trigger.setAttribute("aria-expanded", "false")
  trigger.setAttribute("aria-controls", `${uid}-list`)
  trigger.title = label
  const shown = document.createElement("span")
  shown.className = "office-menu-value"
  trigger.append(shown)
  const panel = document.createElement("div")
  panel.className = "office-menu-panel"
  panel.hidden = true
  const search = document.createElement("input")
  search.placeholder = labels.search
  search.autocomplete = "off"
  search.setAttribute("role", "combobox")
  search.setAttribute("aria-label", label)
  search.setAttribute("aria-autocomplete", "list")
  search.setAttribute("aria-expanded", "false")
  search.setAttribute("aria-controls", `${uid}-list`)
  const empty = document.createElement("div")
  empty.setAttribute("role", "status")
  empty.textContent = labels.no_results
  const list = document.createElement("div")
  list.className = "office-menu-list"
  list.id = `${uid}-list`
  list.setAttribute("role", "listbox")
  list.setAttribute("aria-label", label)
  panel.append(search, list, empty)
  el.append(trigger, panel)
  parent.append(el)

  const options = []
  let current = ""
  let active = -1

  const menu = {
    el,
    trigger,
    onchange: null,
    add(text, value) {
      const row = document.createElement("div")
      row.id = `${uid}-option-${options.length}`
      row.className = "office-menu-option"
      row.setAttribute("role", "option")
      row.dataset.value = String(value)
      const name = document.createElement("span")
      name.textContent = text
      const check = document.createElement("span")
      check.className = "office-menu-check"
      check.setAttribute("aria-hidden", "true")
      check.textContent = "✓"
      row.append(name, check)
      const index = options.length
      row.addEventListener("pointermove", (e) => {
        if (e.pointerType === "mouse" && active !== index) highlight(index)
      })
      row.addEventListener("click", () => choose(index))
      list.append(row)
      options.push({ row, text, value: String(value) })
      if (options.length === 1) menu.value = value
      else row.setAttribute("aria-selected", "false")
    },
    get value() {
      return current
    },
    // Writing the value only shows it: the scene calls this when it changes place or Puck by itself.
    set value(value) {
      current = String(value)
      paint()
    },
    close,
  }

  function paint() {
    const chosen = options.find((option) => option.value === current) || options[0]
    shown.textContent = chosen ? chosen.text : ""
    trigger.setAttribute("aria-label", chosen ? `${label}: ${chosen.text}` : label)
    el.dataset.value = current
    for (const option of options) option.row.setAttribute("aria-selected", String(option === chosen))
  }

  function highlight(index) {
    active = index
    options.forEach((option, i) => option.row.classList.toggle("office-menu-active", i === index))
    const row = options[index]?.row
    search.setAttribute("aria-activedescendant", row ? row.id : "")
    if (!row) return
    // Scrolls the list only: scrollIntoView would also move the page.
    const box = row.getBoundingClientRect(),
      frame = list.getBoundingClientRect()
    if (box.top < frame.top) list.scrollTop -= frame.top - box.top
    else if (box.bottom > frame.bottom) list.scrollTop += box.bottom - frame.bottom
  }

  function position() {
    const stage = parent.parentElement.getBoundingClientRect()
    const rect = trigger.getBoundingClientRect()
    const viewport = window.visualViewport
    const top = viewport?.offsetTop ?? 0
    const bottom = top + (viewport?.height ?? window.innerHeight)
    const above = rect.top - Math.max(stage.top, top) - 8
    const below = Math.min(stage.bottom, bottom) - rect.bottom - 8
    panel.classList.toggle("office-menu-above", below < 240 && above > below)
    panel.style.maxHeight = Math.max(0, above, below) + "px"
    panel.style.left = Math.min(0, stage.right - rect.left - panel.offsetWidth - 4) + "px"
  }

  function filter() {
    const query = search.value.toLowerCase()
    for (const { row, text } of options) row.hidden = !text.toLowerCase().includes(query)
    const first = options.findIndex(({ row }) => !row.hidden)
    empty.hidden = first !== -1
    highlight(first)
  }

  function open() {
    if (!panel.hidden) return
    panel.hidden = false
    search.value = ""
    search.setAttribute("aria-expanded", "true")
    trigger.setAttribute("aria-expanded", "true")
    el.classList.add("office-menu-open")
    position()
    filter()
    const selected = options.findIndex((option) => option.value === current)
    highlight(selected < 0 ? 0 : selected)
    search.focus({ preventScroll: true })
    window.addEventListener("resize", position)
    window.visualViewport?.addEventListener("resize", position)
    window.visualViewport?.addEventListener("scroll", position)
    document.addEventListener("pointerdown", outside, true)
  }

  function close(refocus = false) {
    document.removeEventListener("pointerdown", outside, true)
    window.removeEventListener("resize", position)
    window.visualViewport?.removeEventListener("resize", position)
    window.visualViewport?.removeEventListener("scroll", position)
    if (panel.hidden) return
    panel.hidden = true
    search.setAttribute("aria-expanded", "false")
    trigger.setAttribute("aria-expanded", "false")
    el.classList.remove("office-menu-open")
    if (refocus) trigger.focus({ preventScroll: true })
  }

  function outside(e) {
    if (!el.contains(e.target)) close()
  }

  function choose(index) {
    const option = options[index]
    if (!option) return
    close(true)
    const changed = option.value !== current
    menu.value = option.value
    if (changed) menu.onchange?.(option.value)
  }

  function move(step) {
    if (active < 0) return
    let next = active
    do next = (next + step + options.length) % options.length
    while (options[next].row.hidden)
    highlight(next)
  }

  trigger.addEventListener("click", () => (panel.hidden ? open() : close(true)))
  trigger.addEventListener("keydown", (e) => {
    e.stopPropagation()
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      e.preventDefault()
      open()
    }
  })
  search.addEventListener("input", filter)
  search.addEventListener("keydown", (e) => {
    e.stopPropagation()
    if (e.isComposing) return
    switch (e.key) {
      case "ArrowDown":
        e.preventDefault()
        move(1)
        break
      case "ArrowUp":
        e.preventDefault()
        move(-1)
        break
      case "Home":
        e.preventDefault()
        highlight(options.findIndex(({ row }) => !row.hidden))
        break
      case "End":
        e.preventDefault()
        highlight(options.findLastIndex(({ row }) => !row.hidden))
        break
      case "Enter":
        e.preventDefault()
        choose(active)
        break
      case "Escape":
        e.preventDefault()
        close(true)
        break
      case "Tab":
        close(true)
        break
    }
  })
  panel.addEventListener("mousedown", (e) => {
    if (e.target !== search) e.preventDefault()
  })
  el.addEventListener("focusout", (e) => {
    if (e.relatedTarget && !el.contains(e.relatedTarget)) close()
  })
  return menu
}
