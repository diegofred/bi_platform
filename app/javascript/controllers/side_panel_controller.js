import { Controller } from "@hotwired/stimulus"

// Side panels (application-ui-experience): supplementary detail opens over
// the current page in a native <dialog> — keyboard focus is trapped and
// returned, Escape closes, and the explicit close control is provided.
export default class extends Controller {
  static targets = ["dialog"]

  open() {
    this.dialogTarget.showModal()
  }

  close() {
    this.dialogTarget.close()
  }
}
