import { officeMenu } from "coworker_office/menu"

// Shared by the member page and the native app. Keep all user content in text nodes.
export function officeControls(stage, labels, puckies, native, library, onRead) {
  function add(parent, tag, className = "") {
    const node = document.createElement(tag)
    node.className = className
    parent.append(node)
    return node
  }
  const root = add(stage, "div", "office-scene")
  root.setAttribute("data-turbo-temporary", "")
  const nodes = { view: add(root, "canvas") }
  nodes.view.setAttribute("aria-label", labels.stage)
  nodes.view.tabIndex = 0
  const bar = add(root, "div", "office-tools")
  const rail = add(root, "div", "office-zoom")
  const action = add(root, "div", "office-actions")
  function button(parent, id, label, icon) {
    const node = (nodes[id] = add(parent, "button"))
    node.type = "button"
    node.textContent = icon || label
    node.title = label
    node.setAttribute("aria-label", label)
  }
  // CYRA-1508 — the office's own menu instead of the browser's <select>.
  function select(id, label) {
    return (nodes[id] = officeMenu(bar, id, label, labels))
  }
  button(bar, "prev", labels.previous, "‹")
  select("where", labels.select)
  button(bar, "next", labels.next, "›")
  button(bar, "detail", labels.near)
  const people = select("people", labels.characters)
  people.add(labels.characters, "")
  for (const puck of puckies) people.add(puck.name, puck.id)
  const light = select("light", labels.light)
  for (const time of ["auto", "day", "night"]) light.add(labels[time], time)
  button(bar, "lamp", labels.lamp)
  if (library.length) {
    button(rail, "books", "Knowledge", "☷")
    const dialog = add(root, "dialog", "office-library")
    button(dialog, "close", labels.close, "×")
    add(dialog, "h2").textContent = "Knowledge"
    for (const entry of library) {
      const book = add(dialog, "button")
      book.type = "button"
      book.textContent = entry.title
      book.onclick = () => {
        dialog.close()
        onRead(entry.id)
      }
    }
    nodes.books.onclick = () => dialog.showModal()
    nodes.close.onclick = () => dialog.close()
  }
  button(rail, "plus", labels.zoom_in, "+")
  button(rail, "minus", labels.zoom_out, "−")
  button(action, "turn", labels.turn)
  if (native) {
    button(rail, "reset", labels.reset, "⟲")
    button(action, "follow", labels.follow)
    button(action, "chat", labels.chat)
  }
  nodes.tip = add(root, "span", "office-tip")
  for (const key of ["tip", "chat", "follow", "turn"]) if (nodes[key]) nodes[key].hidden = true
  return { root, $: (id) => nodes[id] }
}
