import { Controller } from "@hotwired/stimulus"
import "echarts"

// R-03 — renders a report visualization from the option JSON that
// Visualization::ChartDataBuilder produced server-side. The controller
// never sees query results or SQL: the server has already translated them
// into the option payload (R-03 AC 3), and this controller only draws from
// it. The server-rendered markup inside the mount target is the
// no-JavaScript fallback rendered from the same option JSON; when the
// client renders, it replaces the fallback.
//
// Table and KPI render as DOM here. The R-04 chart types (bar, line, pie,
// donut, area) carry a ready-made ECharts option object in the payload
// ("echarts" key, built server-side by ChartDataBuilder) and are drawn by
// handing that object to echarts.setOption — no result-to-chart logic ever
// lives in JavaScript. A payload without an "echarts" key (no plottable
// numeric column, or empty results) keeps the server-rendered fallback.
export default class extends Controller {
  static targets = [ "mount" ]
  static values = { options: Object }

  connect() {
    const options = this.optionsValue
    if (!options || typeof options !== "object" || !options.type) return
    if (options.empty) return // keep the server-rendered empty state

    if (options.type === "table") this.renderTable(options)
    else if (options.type === "kpi") this.renderKpi(options)
    else if (options.echarts) this.renderEcharts(options)
  }

  renderTable(options) {
    const table = document.createElement("table")
    table.className = "report-results"

    const head = table.createTHead().insertRow()
    for (const column of options.columns || []) {
      const cell = document.createElement("th")
      cell.textContent = column.name
      head.appendChild(cell)
    }

    const body = table.createTBody()
    for (const row of options.rows || []) {
      const rowElement = body.insertRow()
      for (const value of row) {
        rowElement.insertCell().textContent = value === null ? "" : String(value)
      }
    }

    this.swap(table, options.title)
  }

  renderKpi(options) {
    const kpi = document.createElement("div")
    kpi.className = "kpi"
    if (options.title) {
      const title = document.createElement("div")
      title.className = "kpi-title"
      title.textContent = options.title
      kpi.appendChild(title)
    }
    const value = document.createElement("div")
    value.className = "kpi-value"
    value.textContent = options.formatted_value === null || options.formatted_value === undefined
      ? "" : String(options.formatted_value)
    kpi.appendChild(value)

    this.swap(kpi, null)
  }

  // R-04 — draws the server-built ECharts option object as-is. The canvas
  // div is attached to the DOM before echarts.init reads its size (an
  // init on a detached element measures zero width and draws nothing);
  // the swap replaces the server-rendered table fallback with the canvas.
  renderEcharts(options) {
    const canvas = document.createElement("div")
    canvas.className = "echarts-canvas"
    canvas.style.height = "360px"

    this.mountTarget.replaceChildren()
    if (options.title) {
      const titleElement = document.createElement("div")
      titleElement.className = "chart-title"
      titleElement.textContent = options.title
      this.mountTarget.appendChild(titleElement)
    }
    this.mountTarget.appendChild(canvas)

    window.echarts.init(canvas).setOption(options.echarts)
  }

  // Replaces the no-JavaScript fallback with the client-rendered
  // visualization; the title is rendered once, above the mount.
  swap(element, title) {
    this.mountTarget.replaceChildren()
    if (title) {
      const titleElement = document.createElement("div")
      titleElement.className = "chart-title"
      titleElement.textContent = title
      this.mountTarget.appendChild(titleElement)
    }
    this.mountTarget.appendChild(element)
  }
}
