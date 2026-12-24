import { Controller } from "@hotwired/stimulus"

// R-02 — client-side enhancement of the visual report builder. The
// server-rendered round trips (Show fields / Add filter / Add sort /
// Preview / Remove) keep working without JavaScript; with it, changing the
// dataset swaps the offered fields instantly (only the selected dataset's
// dimensions and metrics are ever offered), filter and sort rows are added
// and removed in place, and the preview runs live through the Q-06 query
// endpoint (`POST /datasets/:id/queries`), falling back to the
// server-rendered preview round trip if the fetch fails.
//
// This controller only shapes the request: the definition it assembles is
// re-validated by the Q-01 validator and re-authorized by the Q-04 executor
// on both the preview and the save path, so no client state can bypass the
// engine's security invariants.
export default class extends Controller {
  static targets = [ "datasetSelect", "fieldMetadata", "fieldPicker", "filterRows", "sortRows", "previewPanel", "visualizationSelect" ]

  connect() {
    this.metadata = JSON.parse(this.fieldMetadataTarget.textContent)
    this.filterIndex = Number(this.filterRowsTarget.dataset.filterCount || 0)
    this.sortIndex = Number(this.sortRowsTarget.dataset.sortCount || 0)
    this.currentDatasetId = this.datasetSelectTarget.value
    // R-04 — show only the visualization option rows the selected type
    // accepts, and disable their inputs so a hidden row is never submitted.
    this.optionRows = Array.from(this.element.querySelectorAll("[data-option-types]"))
    this.syncOptionRows(this.visualizationSelectTarget.value)
  }

  visualizationChanged(event) {
    this.syncOptionRows(event.target.value)
  }

  syncOptionRows(visualizationType) {
    for (const row of this.optionRows) {
      const applies = row.dataset.optionTypes.split(" ").includes(visualizationType)
      row.hidden = !applies
      for (const input of row.querySelectorAll("input")) input.disabled = !applies
    }
  }

  applyDataset(event) {
    event.preventDefault()
    this.renderFields()
    this.clearRows()
    this.clearPreview()
  }

  datasetChanged(event) {
    if (event.target.value === this.currentDatasetId) return

    this.currentDatasetId = event.target.value
    this.renderFields()
    this.clearRows()
    this.clearPreview()
  }

  addFilter(event) {
    event.preventDefault()
    const row = document.createElement("div")
    row.className = "builder-row"
    row.dataset.builderRow = ""
    row.innerHTML = this.filterRowHtml(this.filterIndex++)
    this.filterRowsTarget.appendChild(row)
    this.clearPreview()
  }

  addSort(event) {
    event.preventDefault()
    const row = document.createElement("div")
    row.className = "builder-row"
    row.dataset.builderRow = ""
    row.innerHTML = this.sortRowHtml(this.sortIndex++)
    this.sortRowsTarget.appendChild(row)
    this.clearPreview()
  }

  removeRow(event) {
    event.preventDefault()
    event.target.closest("[data-builder-row]")?.remove()
    this.clearPreview()
  }

  async preview(event) {
    event.preventDefault()
    const dataset = this.selectedDataset()
    if (!dataset) {
      this.renderPreviewMessages([ "Select a dataset to preview." ])
      return
    }

    try {
      const response = await fetch(`/datasets/${dataset.id}/queries`, {
        method: "POST",
        headers: { "Content-Type": "application/json", "X-CSRF-Token": this.csrfToken },
        body: JSON.stringify({ query: this.buildDefinition(dataset) })
      })
      const body = await response.json()
      if (response.ok) {
        this.renderPreviewResult(body)
      } else {
        this.renderPreviewMessages(this.errorMessages(body))
      }
    } catch {
      // The live preview is unavailable (network, session expiry): fall
      // back to the server-rendered preview round trip.
      this.element.submit()
    }
  }

  selectedDataset() {
    return this.metadata.datasets.find((dataset) => String(dataset.id) === this.datasetSelectTarget.value)
  }

  renderFields() {
    const dataset = this.selectedDataset()
    if (!dataset) {
      this.fieldPickerTarget.innerHTML =
        '<p class="builder-empty-fields">Select a dataset to pick its dimensions and metrics.</p>'
      return
    }

    const dimensions = dataset.dimensions
      .map((field) => this.checkboxHtml("report[builder_dimensions][]", field.name)).join("")
    const metrics = dataset.metrics
      .map((field) => this.checkboxHtml("report[builder_metrics][]", field.name)).join("")
    this.fieldPickerTarget.innerHTML =
      `<div class="builder-dimensions"><h3>Dimensions</h3>${dimensions}</div>` +
      `<div class="builder-metrics"><h3>Metrics</h3>${metrics}</div>`
  }

  checkboxHtml(name, value) {
    const id = `builder_${name}_${value}`.replace(/[^a-zA-Z0-9_-]/g, "-")
    return `<div><input type="checkbox" id="${this.escapeHtml(id)}" name="${name}" ` +
           `value="${this.escapeHtml(value)}">` +
           `<label for="${this.escapeHtml(id)}">${this.escapeHtml(value)}</label></div>`
  }

  filterRowHtml(index) {
    const fieldSelect = this.selectHtml(`report[builder_filters][${index}][field]`, "Field", this.fieldOptions())
    const operatorSelect = this.selectHtml(`report[builder_filters][${index}][operator]`, null, this.metadata.operators, "equals")
    return `<div>${fieldSelect}${operatorSelect}` +
           `<input name="report[builder_filters][${index}][value]" placeholder="Value">` +
           `<button type="button" data-action="report-builder#removeRow">Remove</button></div>`
  }

  sortRowHtml(index) {
    const fieldSelect = this.selectHtml(`report[builder_sorts][${index}][field]`, "Field", this.fieldOptions())
    const directionSelect = this.selectHtml(`report[builder_sorts][${index}][direction]`, null, [ "asc", "desc" ], "asc")
    return `<div>${fieldSelect}${directionSelect}` +
           `<button type="button" data-action="report-builder#removeRow">Remove</button></div>`
  }

  selectHtml(name, blankLabel, options, selected) {
    const blank = blankLabel ? `<option value="">${this.escapeHtml(blankLabel)}</option>` : ""
    const choices = options
      .map((option) => `<option value="${this.escapeHtml(option)}"${option === selected ? " selected" : ""}>` +
                       `${this.escapeHtml(option)}</option>`)
      .join("")
    return `<select name="${name}">${blank}${choices}</select>`
  }

  fieldOptions() {
    const dataset = this.selectedDataset()
    if (!dataset) return []

    return dataset.dimensions.map((field) => field.name)
      .concat(dataset.metrics.map((field) => field.name)).sort()
  }

  clearRows() {
    this.filterRowsTarget.innerHTML = ""
    this.sortRowsTarget.innerHTML = ""
    this.filterIndex = 0
    this.sortIndex = 0
  }

  clearPreview() {
    this.previewPanelTarget.innerHTML =
      '<h2>Preview</h2><p class="not-previewed">Run a preview to see the results of the current definition.</p>'
  }

  buildDefinition(dataset) {
    const definition = {
      dataset: dataset.slug,
      dimensions: this.checkedValues("report[builder_dimensions][]"),
      metrics: this.checkedValues("report[builder_metrics][]"),
      filters: this.collectRows(this.filterRowsTarget, "filter"),
      sort: this.collectRows(this.sortRowsTarget, "sort")
    }
    const limit = this.element.querySelector('input[name="report[builder_limit]"]')
    if (limit && limit.value) definition.limit = Number(limit.value)

    return definition
  }

  checkedValues(name) {
    return Array.from(this.element.querySelectorAll(`input[type="checkbox"][name="${name}"]:checked`))
      .map((input) => input.value)
  }

  collectRows(container, kind) {
    return Array.from(container.querySelectorAll("[data-builder-row]")).map((row) => {
      const field = row.querySelector('select[name$="[field]"]').value
      if (!field) return null

      const entry = { field: field }
      if (kind === "filter") {
        const operator = row.querySelector('select[name$="[operator]"]').value
        entry.operator = operator
        if (![ "is_null", "is_not_null" ].includes(operator)) {
          const raw = row.querySelector('input[name$="[value]"]').value
          entry.value = this.coerceValue(raw, operator, this.numericFields())
        }
      } else {
        entry.direction = row.querySelector('select[name$="[direction]"]').value
      }
      return entry
    }).filter(Boolean)
  }

  // Mirror of the server-side value shaping: form values are strings, the
  // engine expects typed values (numbers for metrics and number dimensions,
  // arrays for list operators). The validator re-checks the result.
  coerceValue(raw, operator, numericFields) {
    const list = [ "in", "not_in", "between" ].includes(operator)
    const values = list ? raw.split(",").map((value) => value.trim()) : [ raw ]
    const coerced = values.map((value) => {
      if (!numericFields) return value
      return (/^-?\d+$/.test(value) || /^-?\d*\.\d+$/.test(value)) ? Number(value) : value
    })
    return list ? coerced : coerced[0]
  }

  numericFields() {
    const dataset = this.selectedDataset()
    if (!dataset) return null

    return dataset.dimensions.filter((field) => field.data_type === "number").map((field) => field.name)
      .concat(dataset.metrics.map((field) => field.name))
  }

  errorMessages(body) {
    const error = body.error || {}
    const details = (error.details || []).map((detail) => detail.message)
    return [ error.message || "The preview failed." ].concat(details)
  }

  renderPreviewMessages(messages) {
    const items = messages.map((message) => `<li>${this.escapeHtml(message)}</li>`).join("")
    this.previewPanelTarget.innerHTML =
      `<h2>Preview</h2><ul class="builder-preview-errors">${items}</ul>`
  }

  renderPreviewResult(body) {
    const summary = `${body.row_count} rows (${body.duration_ms} ms${body.truncated ? ", truncated" : ""})`
    const table = body.row_count === 0
      ? '<p class="empty-results">The query returned no rows.</p>'
      : `<table class="report-results"><thead><tr>` +
        body.columns.map((column) => `<th>${this.escapeHtml(column.name)}</th>`).join("") +
        `</tr></thead><tbody>` +
        body.rows.map((row) => `<tr>${row.map((value) => `<td>${this.escapeHtml(value)}</td>`).join("")}</tr>`).join("") +
        `</tbody></table>`
    this.previewPanelTarget.innerHTML = `<h2>Preview</h2><p>${this.escapeHtml(summary)}</p>${table}`
  }

  escapeHtml(value) {
    const element = document.createElement("div")
    element.textContent = String(value)
    return element.innerHTML
  }

  get csrfToken() {
    return document.querySelector('meta[name="csrf-token"]')?.content
  }
}
