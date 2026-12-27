import { Controller } from "@hotwired/stimulus"

// Sync status surface (application-ui-experience): reloads the enclosing
// Turbo Frame on an interval only while an in-progress operation exists
// (active value set server-side), so a running sync updates the status in
// place without a manual reload and finished pages generate no polling.
export default class extends Controller {
  connect() {
    if (!this.activeValue) return
    this.timer = setInterval(() => this.element.reload(), this.intervalValue)
  }

  disconnect() {
    clearInterval(this.timer)
  }
}
