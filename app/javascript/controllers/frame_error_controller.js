import { Controller } from "@hotwired/stimulus"

// Frame error handling (application-ui-experience): when a lazy Turbo Frame
// fails to load, the skeleton is replaced by readable error text with a
// retry action; a successful load (turbo:frame-load) removes the skeleton.
export default class extends Controller {
  connect() {
    this.loaded = () => {
      // The frame content replaces the skeleton on load, so the target may
      // already be gone when the event fires.
      if (this.hasSkeletonTarget) this.skeletonTarget.remove()
    }
    this.failed = () => {
      if (this.hasSkeletonTarget) this.skeletonTarget.classList.add("hidden")
      if (this.hasErrorTarget) this.errorTarget.hidden = false
    }
    this.element.addEventListener("turbo:frame-load", this.loaded)
    this.element.addEventListener("error", this.failed)
  }

  disconnect() {
    this.element.removeEventListener("turbo:frame-load", this.loaded)
    this.element.removeEventListener("error", this.failed)
  }
}
