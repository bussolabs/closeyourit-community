import { Controller } from "@hotwired/stimulus"

// Opens a wide drawing on its middle, where the root of the tree is, instead of on its left edge.
export default class extends Controller {
  connect() {
    this.element.scrollLeft = (this.element.scrollWidth - this.element.clientWidth) / 2
  }
}
