import { Application } from "@hotwired/stimulus"

const application = Application.start()

// Configure Stimulus development experience
application.debug = false
window.Stimulus   = application

// application-ui-experience: destructive actions confirm through a styled
// native <dialog> (layouts/_confirm_dialog.html.erb) instead of the browser
// default. Turbo calls this method with the data-turbo-confirm message; the
// promise resolves when the dialog closes, true only for an explicit
// confirm. Keyboard operable and dismissible (Escape) by the dialog itself.
Turbo.config.forms.confirm = (message) => {
  const dialog = document.getElementById("turbo-confirm")
  if (!dialog) return Promise.resolve(window.confirm(message))

  dialog.querySelector("[data-confirm-message]").textContent = message
  dialog.showModal()
  return new Promise((resolve) => {
    dialog.addEventListener("close", () => {
      resolve(dialog.returnValue === "confirm")
    }, { once: true })
  })
}

export { application }
