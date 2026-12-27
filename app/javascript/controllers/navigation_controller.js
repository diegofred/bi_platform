import { Controller } from "@hotwired/stimulus"

// Application shell navigation (application-ui-experience): mobile drawer
// toggle with focus management, escape-to-close and a minimal focus trap.
// The desktop sidebar works without JavaScript; the drawer is the only hard
// JavaScript dependency on narrow viewports.
export default class extends Controller {
  static targets = ["drawer", "toggle"]

  connect() {
    this.keydown = (event) => {
      if (event.key === "Escape") this.close()
      if (event.key === "Tab") this.trapFocus(event)
    }
  }

  toggle() {
    this.drawerTarget.hidden ? this.open() : this.close()
  }

  open() {
    this.drawerTarget.hidden = false
    this.toggleTarget.setAttribute("aria-expanded", "true")
    document.addEventListener("keydown", this.keydown)
    const focusable = this.drawerTarget.querySelector("a, button")
    if (focusable) focusable.focus()
  }

  close() {
    this.drawerTarget.hidden = true
    this.toggleTarget.setAttribute("aria-expanded", "false")
    document.removeEventListener("keydown", this.keydown)
    this.toggleTarget.focus()
  }

  trapFocus(event) {
    if (this.drawerTarget.hidden) return
    const focusable = [...this.drawerTarget.querySelectorAll("a, button")]
    if (focusable.length === 0) return
    const first = focusable[0]
    const last = focusable[focusable.length - 1]
    if (event.shiftKey && document.activeElement === first) {
      event.preventDefault()
      last.focus()
    } else if (!event.shiftKey && document.activeElement === last) {
      event.preventDefault()
      first.focus()
    }
  }

  disconnect() {
    document.removeEventListener("keydown", this.keydown)
  }
}
