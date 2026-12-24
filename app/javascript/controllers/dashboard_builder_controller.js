import { Controller } from "@hotwired/stimulus"

// R-06 — client-side enhancement of the dashboard builder (plan §13.1:
// reorder + resize). The builder works without JavaScript: every button is
// a normal form submit and the server derives the §13.2 layout from the
// widget rows. This controller adds dragging a row onto another to reorder
// (it renumbers the position inputs on drop) and dragging a row's resize
// handle sideways to change its width in grid columns. It submits nothing
// itself: the changes land in the same inputs the no-JavaScript path
// reads, and the normal save persists them — the server re-derives and
// re-validates the layout, so no client state can bypass the R-05 layout
// contract.
export default class extends Controller {
  static targets = [ "canvas", "row", "position", "width", "handle" ]

  dragStart(event) {
    event.dataTransfer.setData("text/plain", event.currentTarget.dataset.widgetId)
    event.dataTransfer.effectAllowed = "move"
  }

  dragOver(event) {
    if (event.dataTransfer.types.includes("text/plain")) event.preventDefault()
  }

  drop(event) {
    event.preventDefault()
    const draggedId = event.dataTransfer.getData("text/plain")
    const dragged = this.rowTargets.find((row) => row.dataset.widgetId === draggedId)
    const target = event.currentTarget
    if (!dragged || dragged === target) return

    if (this.rowTargets.indexOf(dragged) < this.rowTargets.indexOf(target)) {
      target.after(dragged)
    } else {
      target.before(dragged)
    }
    this.renumber()
  }

  // The resize handle converts horizontal pointer movement into grid
  // columns: one column is the builder canvas' width divided by its
  // declared column count (the canvas carries it as a data attribute).
  resizeStart(event) {
    event.preventDefault()
    const row = event.currentTarget.closest('[data-dashboard-builder-target~="row"]')
    const widthInput = row && row.querySelector('[data-dashboard-builder-target~="width"]')
    if (!widthInput) return

    const columns = Number(this.canvasTarget.dataset.columns || 12)
    const columnWidth = this.canvasTarget.getBoundingClientRect().width / columns
    const startWidth = Number(widthInput.value || 1)
    const startX = event.clientX

    const onMove = (moveEvent) => {
      const next = Math.round(startWidth + (moveEvent.clientX - startX) / columnWidth)
      widthInput.value = Math.min(columns, Math.max(1, next))
    }
    const onUp = () => {
      window.removeEventListener("pointermove", onMove)
      window.removeEventListener("pointerup", onUp)
    }
    window.addEventListener("pointermove", onMove)
    window.addEventListener("pointerup", onUp)
  }

  renumber() {
    this.positionTargets.forEach((input, index) => { input.value = index })
  }
}
