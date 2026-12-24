import { Controller } from "@hotwired/stimulus"

// R-07 — auto-submits the dashboard's global filter form when an input
// changes (progressive enhancement: the Apply button is the
// no-JavaScript path). It submits the same form the server reads, so no
// filter value can bypass the server-side type coercion and the Q-01
// validation of the merged definition.
export default class extends Controller {
  submit() {
    this.element.requestSubmit()
  }
}
