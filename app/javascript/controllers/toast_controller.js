import { Controller } from "@hotwired/stimulus"

// Transient feedback (application-ui-experience): toasts auto-dismiss after
// a short pause and can be closed manually; the live region keeps them
// announced to assistive technology.
export default class extends Controller {
  connect() {
    this.timeout = setTimeout(() => this.dismiss(), 6000)
  }

  dismiss() {
    clearTimeout(this.timeout)
    this.element.remove()
  }

  disconnect() {
    clearTimeout(this.timeout)
  }
}
