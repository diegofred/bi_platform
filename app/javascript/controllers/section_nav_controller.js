import { Controller } from "@hotwired/stimulus"

// Dataset section navigation (application-ui-experience): when a section
// link drives its Turbo Frame in place, the server-rendered active state is
// not re-rendered — this controller keeps the tab highlight and aria-current
// in sync and brings the activated section into view.
export default class extends Controller {
  static targets = ["link"]

  select(event) {
    this.linkTargets.forEach((link) => {
      const active = link === event.currentTarget
      link.classList.toggle("border-surface-border", active)
      link.classList.toggle("border-b-surface", active)
      link.classList.toggle("bg-surface", active)
      link.classList.toggle("font-medium", active)
      link.classList.toggle("text-content", active)
      link.classList.toggle("text-content-secondary", !active)
      if (active) {
        link.setAttribute("aria-current", "section")
      } else {
        link.removeAttribute("aria-current")
      }
    })

    const frame = document.getElementById(`dataset-${event.currentTarget.dataset.section}`)
    if (frame) frame.scrollIntoView({ behavior: "smooth", block: "start" })
  }
}
